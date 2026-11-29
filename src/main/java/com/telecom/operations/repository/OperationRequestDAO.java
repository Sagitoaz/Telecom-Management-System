package com.telecom.operations.repository;

import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.OperationClaimData;
import com.telecom.operations.model.OperationRecoveryData;
import com.telecom.operations.model.OperationStatus;
import com.telecom.operations.model.RequestKey;
import com.telecom.operations.service.CanonicalPayload;
import org.springframework.stereotype.Repository;
import org.springframework.stereotype.Service;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.sql.*;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

@Repository
public class OperationRequestDAO {

    private static final int MAX_RECOVERY_ATTEMPTS = 8;

    private final ObjectMapper mapper;

    public OperationRequestDAO(ObjectMapper mapper) {
        this.mapper = mapper;
    }

    public OperationClaimData findByKey(
            Connection connection,
            RequestKey key
    )  throws SQLException {
        String sql = """
                SELECT * FROM operation_request
                WHERE caller_id = ?
                    AND operation = ?
                    AND request_id = ?
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, key.callerId());
            ps.setString(2, key.operation().name());
            ps.setString(3, key.requestId());

            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }

                String responseJson = rs.getString("response_payload");
                JsonNode responsePayload = responseJson == null ? null : mapper.readTree(responseJson);

                OperationClaimData op = new OperationClaimData(
                        UUID.fromString(rs.getString("id")),
                        rs.getString("fingerprint"),
                        OperationStatus.valueOf(rs.getString("status")),
                        responsePayload
                );

                return op;
            }
        }
    }

    public int insertProcessing(
            Connection connection,
            OperationRequest op
    ) throws SQLException {
        String sql = """
            INSERT INTO operation_request (
                id,
                caller_id,
                request_id,
                operation,
                fingerprint,
                canonical_payload,
                status,
                received_at,
                retry_at,
                fence,
                attempt_count
            ) VALUES (?,?,?,?,?,CAST(? AS JSON),?,?,UTC_TIMESTAMP(6),0,0)
            """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, op.getId().toString());
            ps.setString(2, op.getCallerId());
            ps.setString(3, op.getRequestId());
            ps.setString(4, op.getOperation());
            ps.setString(5, op.getFingerprint());
            ps.setString(6, CanonicalPayload.canonicalize(op.getCanonicalPayload()));
            ps.setString(7, op.getStatus());
            ps.setTimestamp(8, Timestamp.valueOf(op.getReceivedAt()));

            return ps.executeUpdate();

        }
    }

    public OperationStatus findStatusByIdForUpdate(
            Connection connection,
            UUID operationId
    ) throws SQLException {
        String sql = """
                SELECT status FROM operation_request
                WHERE id = ?
                FOR UPDATE
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, operationId.toString());

            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }

                return OperationStatus.valueOf(rs.getString("status"));
            }
        }
    }

    public OperationResult findCompletedResult(
            Connection connection,
            UUID operationId
    ) throws SQLException {
        String sql = """
                SELECT response_payload FROM operation_request
                WHERE id = ?
                AND status IN ("SUCCEEDED", "FAILED")
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, operationId.toString());

            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    throw new IllegalStateException("Complete operation not found");
                }

                String json = rs.getString("response_payload");

                if (json == null || json.isBlank()) {
                    throw new IllegalStateException("Operation has no response payload");
                }

                return mapper.readValue(json, OperationResult.class);
            }
        }
    }

    public int completeOperation(
            Connection connection,
            UUID operationId,
            OperationResult result
    ) throws SQLException {
        String sql = """
                UPDATE operation_request
                SET status = ?,
                    response_payload = CAST(? AS JSON),
                    result_code = ?,
                    completed_at = UTC_TIMESTAMP(6),
                    retry_at = null,
                    lease_owner = null,
                    lease_until = null
                WHERE id = ?
                AND status = 'PROCESSING'
                """;

        OperationStatus status = result.status();

        if (status != OperationStatus.SUCCEEDED && status != OperationStatus.FAILED) {
            throw new IllegalArgumentException("Operation must have a final status");
        }

        String responseJson = mapper.writeValueAsString(result);

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, status.name());
            ps.setString(2, responseJson);
            ps.setString(3, result.code());
            ps.setString(4, operationId.toString());

            return ps.executeUpdate();
        }
    }

    public List<UUID> findRecoverableCredits(
            Connection connection,
            int limit
    ) throws SQLException {
        String sql = """
                SELECT id FROM operation_request
                WHERE status = "PROCESSING"
                    AND operation = "CREDIT"
                    AND retry_at <= UTC_TIMESTAMP(6)
                    AND attempt_count < ?
                    AND (
                        lease_until IS NULL
                        OR lease_until <= UTC_TIMESTAMP(6)
                    )
                ORDER BY retry_at, id
                LIMIT ?
                """;

        List<UUID> operationIds = new ArrayList<>();

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setInt(1, MAX_RECOVERY_ATTEMPTS);
            ps.setInt(2, limit);

            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    operationIds.add(UUID.fromString(rs.getString("id")));
                }
            }

            return operationIds;
        }
    }

    public Long tryAcquireRecoveyLease(
            Connection connection,
            UUID operationId,
            String workerId
    ) throws SQLException {
        String sql = """
                UPDATE operation_request
                SET lease_owner = ?,
                    lease_until = DATE_ADD(UTC_TIMESTAMP(6), INTERVAL 60 SECOND),
                    retry_at = TIMESTAMPADD(
                        SECOND,
                        CASE
                            WHEN attempt_count = 0 THEN 60
                            WHEN attempt_count = 1 THEN 120
                            WHEN attempt_count = 2 THEN 240
                            WHEN attempt_count = 3 THEN 480
                            ELSE 900 END,
                            UTC_TIMESTAMP(6)
                        ),
                    attempt_count = attempt_count + 1,
                    fence = fence + 1
                WHERE id = ?
                AND operation = "CREDIT"
                AND status = "PROCESSING"
                AND retry_at <= UTC_TIMESTAMP(6)
                AND attempt_count < ?
                AND (
                    lease_until IS NULL
                    OR lease_until <= UTC_TIMESTAMP(6)
                )
               """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, workerId);
            ps.setString(2, operationId.toString());
            ps.setInt(3, MAX_RECOVERY_ATTEMPTS);

            if (ps.executeUpdate() != 1) {
                return null;
            }

            String fenceSql = """
                    SELECT fence
                    FROM operation_request
                    WHERE id = ?
                    """;

            try (PreparedStatement pst = connection.prepareStatement(fenceSql)) {

                pst.setString(1, operationId.toString());

                try (ResultSet rs = pst.executeQuery()) {
                    if (!rs.next()) {
                        throw new IllegalStateException("Operation not found after acquiring lease");
                    }

                    return rs.getLong("fence");
                }
            }

        }
    }

    public OperationRecoveryData findCreditRecoveryData(
            Connection connection,
            UUID operationId
    ) throws SQLException {
        String sql = """
                SELECT id, request_id, canonical_payload
                FROM operation_request
                WHERE id = ?
                    AND operation = "CREDIT"
                    AND status = "PROCESSING"
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, operationId.toString());

            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }

                return new OperationRecoveryData(
                        operationId,
                        rs.getString("request_id"),
                        rs.getString("canonical_payload")
                );
            }
        }
    }

    public boolean hasExecutionRight(
            Connection connection,
            UUID operationId,
            String workerId,
            long fence
    ) throws SQLException {
        String sql = """
                SELECT 1 FROM operation_request
                WHERE id = ?
                AND operation = 'CREDIT'
                AND status = 'PROCESSING'
                AND fence = ?
                AND lease_owner <=> ?
                AND (
                    lease_owner IS NULL
                    OR lease_until > UTC_TIMESTAMP(6)
                )
                FOR UPDATE
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, operationId.toString());
            ps.setLong(2, fence);
            ps.setString(3, workerId);

            try (ResultSet rs = ps.executeQuery()) {
                return rs.next();
            }
        }
    }

    public int markExhaustedCredits(
            Connection connection,
            int limit
    ) throws SQLException {

        String sql = """
            UPDATE operation_request
            SET result_code = 'RECOVERY_EXHAUSTED',
                retry_at = NULL,
                lease_owner = NULL,
                lease_until = NULL,
                fence = fence + 1
            WHERE status = 'PROCESSING'
                AND operation = 'CREDIT'
                AND attempt_count >= ?
                AND retry_at <= UTC_TIMESTAMP(6)
                AND (
                    lease_until IS NULL
                    OR lease_until <= UTC_TIMESTAMP(6)
                )
            ORDER BY retry_at, id
            LIMIT ?
            """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setInt(1, MAX_RECOVERY_ATTEMPTS);
            ps.setInt(2, limit);

            return ps.executeUpdate();
        }
    }


    public boolean isCreditBacklogFull(
            Connection connection,
            int limit
    ) throws SQLException {

        String sql = """
                SELECT COUNT(*)
                FROM (
                    SELECT id
                    FROM operation_request
                    WHERE operation = 'CREDIT'
                      AND status = 'PROCESSING'
                      AND retry_at IS NOT NULL
                    LIMIT ?
                ) AS pending
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setInt(1, limit);

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    throw new SQLException("Cannot check credit backlog");
                }

                return rs.getLong(1) >= limit;
            }
        }
    }


}
