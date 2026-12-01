package com.telecom.operations.repository;

import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.OperationStatus;
import com.telecom.operations.service.CanonicalPayload;
import org.springframework.stereotype.Repository;
import tools.jackson.databind.ObjectMapper;

import java.sql.*;
import java.util.UUID;

@Repository
public class OperationRequestDAO {

    private final ObjectMapper mapper;

    public OperationRequestDAO(ObjectMapper mapper) {
        this.mapper = mapper;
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

    public int insertProcessingSync(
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
                ) VALUES (
                    ?,?,?,?,?,CAST(? AS JSON),?,?,NULL,0,0
                )
                """;
        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, op.getId().toString());
            ps.setString(2, op.getCallerId());
            ps.setString(3, op.getRequestId());
            ps.setString(4, op.getOperation());
            ps.setString(5, op.getFingerprint());
            ps.setString(6, CanonicalPayload.canonicalize(op.getCanonicalPayload()));
            ps.setString(7, op.getStatus());
            ps.setObject(8, op.getReceivedAt());

            return ps.executeUpdate();
        }
    }
}
