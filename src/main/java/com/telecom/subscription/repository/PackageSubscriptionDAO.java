package com.telecom.subscription.repository;

import com.telecom.subscription.entity.PackageSubscription;
import org.springframework.stereotype.Repository;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.UUID;

@Repository
public class PackageSubscriptionDAO {

    public PackageSubscription findByIdForUpdate(
            Connection connection,
            UUID subscriptionId
    ) throws SQLException {

        String sql = """
                SELECT *
                FROM package_subscription
                WHERE id = ?
                FOR UPDATE
                """;

        try (PreparedStatement ps = connection.prepareStatement(sql)) {

            ps.setString(1, subscriptionId.toString());

            try (ResultSet rs = ps.executeQuery()) {

                if (!rs.next()) {
                    return null;
                }

                return new PackageSubscription(
                        UUID.fromString(rs.getString("id")),
                        UUID.fromString(rs.getString("subscriber_id")),
                        UUID.fromString(rs.getString("package_id")),
                        rs.getLong("version"),
                        rs.getString("state"),
                        rs.getObject("coverage_end", LocalDateTime.class),
                        rs.getBoolean("auto_renew"),
                        rs.getObject("cancel_effective_at", LocalDateTime.class),
                        rs.getObject("cancel_accepted_at", LocalDateTime.class),
                        rs.getObject("created_at", LocalDateTime.class),
                        rs.getObject("updated_at", LocalDateTime.class)
                );
            }
        }
    }
}