package com.telecom.credit.it;

import com.mysql.cj.jdbc.MysqlDataSource;
import org.junit.jupiter.api.Assumptions;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;

/**
 * Hỗ trợ cho integration test CREDIT dùng MySQL THẬT (không mock).
 * Chỉ chạy khi có biến môi trường CREDIT_IT_JDBC_URL / CREDIT_IT_DB_USER / CREDIT_IT_DB_PASSWORD
 * (do scripts/testing/run-credit-integration-tests.ps1 cấp); nếu thiếu thì test bị SKIP,
 * nên `mvn test` thường không bị ảnh hưởng và không chạm vào DB nào.
 */
final class ItDb {
    private ItDb() {}

    static MysqlDataSource dataSource() {
        String url = System.getenv("CREDIT_IT_JDBC_URL");
        String user = System.getenv("CREDIT_IT_DB_USER");
        String pwd = System.getenv("CREDIT_IT_DB_PASSWORD");
        Assumptions.assumeTrue(url != null && user != null && pwd != null,
                "SKIPPED: thiếu CREDIT_IT_JDBC_URL/CREDIT_IT_DB_USER/CREDIT_IT_DB_PASSWORD");
        // Chốt an toàn: chỉ chạy trên DB test riêng.
        Assumptions.assumeTrue(url.contains("telecom_credit_it"), "SKIPPED: chỉ chạy trên DB telecom_credit_it");
        MysqlDataSource ds = new MysqlDataSource();
        ds.setURL(url);
        ds.setUser(user);
        ds.setPassword(pwd);
        return ds;
    }

    static void exec(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) ps.setObject(i + 1, args[i]);
            ps.executeUpdate();
        }
    }

    static String scalar(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) ps.setObject(i + 1, args[i]);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getString(1) : null;
            }
        }
    }

    record Fixture(UUID customerId, UUID subscriberId, UUID accountId) {}

    /** Customer -> số ASSIGNED -> Subscriber -> ServiceAccount(MAIN) đúng quan hệ FK. */
    static Fixture newFixture(Connection c, long balance) throws SQLException {
        UUID cu = UUID.randomUUID(), ph = UUID.randomUUID(), su = UUID.randomUUID(), ac = UUID.randomUUID();
        String msisdn = "08" + String.format("%09d", (long) (Math.random() * 999_999_999L));
        exec(c, "INSERT INTO customer(id,full_name,birth_date,created_at) VALUES(?, 'JUnit IT', '1990-01-01', UTC_TIMESTAMP(6))", cu.toString());
        exec(c, "INSERT INTO phone_number_inventory(id,msisdn,status,random_key,created_at,assigned_at) VALUES(?,?,'ASSIGNED',RAND(),UTC_TIMESTAMP(6),UTC_TIMESTAMP(6))", ph.toString(), msisdn);
        exec(c, "INSERT INTO subscriber(id,customer_id,phone_number_id,status,activated_at) VALUES(?,?,?,'ACTIVE',UTC_TIMESTAMP(6))", su.toString(), cu.toString(), ph.toString());
        exec(c, "INSERT INTO service_account(id,subscriber_id,account_type,balance_vnd,status,version,created_at) VALUES(?,?,'MAIN',?,'ACTIVE',0,UTC_TIMESTAMP(6))", ac.toString(), su.toString(), balance);
        return new Fixture(cu, su, ac);
    }

    /** In dòng bằng chứng; script PowerShell trích dòng bắt đầu bằng EVIDENCE: từ system-out của surefire. */
    static void evidence(String text) {
        System.out.println("EVIDENCE: " + text);
    }
}
