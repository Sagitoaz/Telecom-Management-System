package com.telecom.subscription.repository;

import com.telecom.subscription.entity.SubscriptionCycle;
import org.springframework.stereotype.Repository;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.UUID;

@Repository
public class SubscriptionCycleDAO {

    public SubscriptionCycle findActiveCycleForUpdate(
            Connection connection,
            UUID subscriptionId,
            LocalDateTime eligibilityCheckedAt
    ) throws SQLException {

        String sql = """
                SELECT *
                FROM subscription_cycle
                WHERE subscription_id = ?
                  AND starts_at <= ?
                  AND ends_at > ?
                FOR UPDATE
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, subscriptionId.toString());
            ps.setObject(2, eligibilityCheckedAt);
            ps.setObject(3, eligibilityCheckedAt);

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    return null;
                }

                SubscriptionCycle cycle = new SubscriptionCycle(
                        UUID.fromString(rs.getString("id")),
                        UUID.fromString(rs.getString("subscription_id")),
                        rs.getString("cycle_key"),
                        rs.getObject("starts_at", LocalDateTime.class),
                        rs.getObject("ends_at", LocalDateTime.class),
                        rs.getLong("price_vnd"),
                        rs.getInt("duration_days"),
                        rs.getLong("catalog_version"),
                        rs.getString("fee_transaction_id"),
                        rs.getObject("created_at", LocalDateTime.class)
                );

                if (rs.next()) {
                    throw new IllegalStateException("Overlapping subscription cycles");
                }

                return cycle;
            }
        }
    }
}