package com.telecom.account.integration;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;

public class TestDataHelper {

    public record AccountSnapshot(
            long balance,
            long version,
            long ledgerCount
    ) {}

    public record OperationSnapshot(
            UUID operationId,
            String status,
            String resultCode
    ) {}

    public record LedgerSnapshot(
            UUID transactionId,
            UUID accountId,
            UUID subscriberId,
            String subscriptionId,
            String cycleId,
            String sourceType,
            String direction,
            long amount,
            long balanceBefore,
            long balanceAfter
    ) {}

    private final DataSource dataSource;

    public TestDataHelper(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    public UUID accountId(int fixture) {
        return fixtureId("a7000005", fixture);
    }

    public UUID subscriberId(int fixture) {
        return fixtureId("a7000004", fixture);
    }

    public UUID subscriptionId(int fixture) {
        return fixtureId("a7000007", fixture);
    }

    public UUID cycleId(int fixture) {
        return fixtureId("a7000009", fixture);
    }

    private UUID fixtureId(String prefix, int fixture) {

        if (fixture < 1 || fixture > 12) {
            throw new IllegalArgumentException(
                    "Invalid fixture number"
            );
        }

        return UUID.fromString(
                "%s-0000-4000-8000-%012d"
                        .formatted(prefix, fixture)
        );
    }

    public AccountSnapshot getAccountSnapshot(
            UUID accountId
    ) throws SQLException {

        String sql = """
            SELECT a.balance_vnd,
                   a.version,
                   (
                       SELECT COUNT(*)
                       FROM financial_transaction f
                       WHERE f.account_id = a.id
                   ) AS ledger_count
            FROM service_account a
            WHERE a.id = ?
            """;

        try (Connection connection = dataSource.getConnection();
             PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, accountId.toString());

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    throw new IllegalStateException(
                            "Test account not found"
                    );
                }

                return new AccountSnapshot(
                        rs.getLong("balance_vnd"),
                        rs.getLong("version"),
                        rs.getLong("ledger_count")
                );
            }
        }
    }

    public OperationSnapshot findOperation(
            String callerId,
            String operation,
            String requestId
    ) throws SQLException {

        String sql = """
            SELECT id, status, result_code
            FROM operation_request
            WHERE caller_id = ?
              AND operation = ?
              AND request_id = ?
            """;

        try (Connection connection = dataSource.getConnection();
             PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, callerId);
            ps.setString(2, operation);
            ps.setString(3, requestId);

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    return null;
                }

                return new OperationSnapshot(
                        UUID.fromString(rs.getString("id")),
                        rs.getString("status"),
                        rs.getString("result_code")
                );
            }
        }
    }

    public LedgerSnapshot findLedger(
            UUID operationId
    ) throws SQLException {

        String sql = """
            SELECT id,
                   account_id,
                   subscriber_id,
                   subscription_id,
                   subscription_cycle_id,
                   source_type,
                   direction,
                   amount_vnd,
                   balance_before,
                   balance_after
            FROM financial_transaction
            WHERE operation_request_id = ?
            """;

        try (Connection connection = dataSource.getConnection();
             PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, operationId.toString());

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    return null;
                }

                return new LedgerSnapshot(
                        UUID.fromString(rs.getString("id")),
                        UUID.fromString(rs.getString("account_id")),
                        UUID.fromString(rs.getString("subscriber_id")),
                        rs.getString("subscription_id"),
                        rs.getString("subscription_cycle_id"),
                        rs.getString("source_type"),
                        rs.getString("direction"),
                        rs.getLong("amount_vnd"),
                        rs.getLong("balance_before"),
                        rs.getLong("balance_after")
                );
            }
        }
    }

    public long countOperationsByRequestId(
            String requestId
    ) throws SQLException {

        String sql = """
            SELECT COUNT(*)
            FROM operation_request
            WHERE request_id = ?
            """;

        try (Connection connection = dataSource.getConnection();
             PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, requestId);

            try (ResultSet rs = ps.executeQuery()) {

                rs.next();

                return rs.getLong(1);
            }
        }
    }
}