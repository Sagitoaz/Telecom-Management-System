package com.telecom.common.database;

import org.springframework.stereotype.Component;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;

@Component
public class DatabaseClock {

    public LocalDateTime now(Connection connection)
            throws SQLException {

        String sql = "SELECT UTC_TIMESTAMP(6)";

        try (
                PreparedStatement ps = connection.prepareStatement(sql);
                ResultSet rs = ps.executeQuery()
        ) {
            if (!rs.next()) {
                throw new SQLException("Cannot get database time");
            }

            return rs.getObject(1, LocalDateTime.class);
        }
    }
}