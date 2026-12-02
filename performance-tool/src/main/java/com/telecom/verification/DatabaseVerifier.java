package com.telecom.verification;

import com.telecom.config.BenchmarkConfig;
import com.telecom.model.*;
import java.io.IOException;
import java.io.PrintWriter;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.*;
import java.util.*;

public class DatabaseVerifier {
    public record Snapshot(long balance, long version, long ledgerCount) {}
    public record VerificationResult(long databaseSuccess, long databaseFailed, int issues) {
        public boolean passed() { return issues == 0; }
    }
    private final BenchmarkConfig config;
    private final Properties db;
    private final Map<AccountTarget, Snapshot> before = new LinkedHashMap<>();
    private final Map<String, MoneyTestRequest> planned = new HashMap<>();
    private long databaseRows;

    public DatabaseVerifier(BenchmarkConfig config, Properties db) {
        this.config = config;
        this.db = db;
    }

    private Connection connect() throws SQLException {
        Connection c = DriverManager.getConnection(db.getProperty("DB_JDBC_URL", "jdbc:mysql://localhost:3307/telecom_dev?connectionTimeZone=UTC"),
                db.getProperty("DB_USERNAME", "telecom"), db.getProperty("DB_PASSWORD"));
        try {
            if (!"telecom_dev".equals(c.getCatalog())) throw new SQLException("Refusing database other than telecom_dev");
            c.setReadOnly(true);
            return c;
        } catch (SQLException e) { c.close(); throw e; }
    }

    public long prepare(List<MoneyTestRequest> requests) throws SQLException {
        Map<AccountTarget, Long> amounts = new LinkedHashMap<>();
        for (MoneyTestRequest r : requests) {
            planned.put(r.requestId(), r);
            amounts.merge(r.target(), r.expectedFailure() ? 0L : r.amountVnd(), Long::sum);
        }
        try (Connection c = connect()) {
            String[] tables = {"customer", "verified_document", "phone_number_inventory", "subscriber", "service_account",
                    "service_package", "package_subscription", "subscription_cycle", "financial_transaction", "operation_request"};
            for (String table : tables) {
                try (var s = c.createStatement(); var rs = s.executeQuery("SELECT COUNT(*) FROM " + table)) {
                    rs.next(); databaseRows += rs.getLong(1);
                }
            }
            if (databaseRows < 500_000) throw new SQLException("Database has fewer than 500000 business rows");
            try (var ps = c.prepareStatement("SELECT COUNT(*) FROM operation_request WHERE caller_id=?")) {
                ps.setString(1, config.callerId());
                try (var rs = ps.executeQuery()) { rs.next(); if (rs.getLong(1) != 0) throw new SQLException("Caller ID already used"); }
            }
            for (var entry : amounts.entrySet()) {
                AccountTarget t = entry.getKey();
                Snapshot snapshot = snapshot(c, t, true);
                long amount = entry.getValue();
                if (snapshot.balance() < 0 || snapshot.balance() > 100_000_000L
                        || (config.operation().equals("DEBIT") && snapshot.balance() < amount)
                        || (config.operation().equals("CREDIT") && snapshot.balance() + amount > 100_000_000L)) {
                    throw new SQLException("Insufficient headroom for " + t.accountId() + "; balance=" + snapshot.balance() + ", planned amount=" + amount);
                }
                before.put(t, snapshot);
            }
        }
        return databaseRows;
    }

    private Snapshot snapshot(Connection c, AccountTarget t, boolean preflight) throws SQLException {
        String sql = """
                SELECT a.balance_vnd,a.version,
                       (SELECT COUNT(*) FROM financial_transaction f WHERE f.account_id=a.id) AS ledger_count,
                       (a.status='ACTIVE' AND (a.expires_at IS NULL OR a.expires_at>TIMESTAMPADD(SECOND,?,UTC_TIMESTAMP(6)))) AS account_ok,
                       a.subscriber_id,a.account_type
                FROM service_account a WHERE a.id=?
                """;
        int margin = config.durationSeconds() + config.requestTimeoutSeconds() + 120;
        Snapshot result;
        try (var ps = c.prepareStatement(sql)) {
            ps.setInt(1, margin); ps.setString(2, t.accountId().toString());
            try (var rs = ps.executeQuery()) {
                if (!rs.next()) throw new SQLException("Missing performance account " + t.accountId());
                if (!t.subscriberId().toString().equals(rs.getString("subscriber_id")) || !"MAIN".equals(rs.getString("account_type")))
                    throw new SQLException("Unexpected account ownership/type " + t.accountId());
                if (preflight && !rs.getBoolean("account_ok")) throw new SQLException("Account inactive or expiring: " + t.accountId());
                result = new Snapshot(rs.getLong(1), rs.getLong(2), rs.getLong(3));
            }
        }
        if (preflight && config.operation().equals("DEBIT")) {
            String query = """
                    SELECT COUNT(*), SUM(cy.id=?) FROM package_subscription p JOIN subscription_cycle cy ON cy.subscription_id=p.id
                    WHERE p.id=? AND p.subscriber_id=? AND p.state='ACTIVE'
                    AND p.coverage_end>TIMESTAMPADD(SECOND,?,UTC_TIMESTAMP(6))
                    AND cy.starts_at<=UTC_TIMESTAMP(6) AND cy.ends_at>TIMESTAMPADD(SECOND,?,UTC_TIMESTAMP(6))
                    """;
            try (var ps = c.prepareStatement(query)) {
                ps.setString(1, t.cycleId().toString()); ps.setString(2, t.subscriptionId().toString());
                ps.setString(3, t.subscriberId().toString()); ps.setInt(4, margin); ps.setInt(5, margin);
                try (var rs = ps.executeQuery()) { rs.next(); if (rs.getLong(1) != 1 || rs.getLong(2) != 1)
                    throw new SQLException("Missing/expired performance subscription cycle: " + t.subscriptionId()); }
            }
        }
        return result;
    }

    private record Ledger(long amount, long before, long after) {}

    public VerificationResult verify(LoadResult load, Path directory) throws SQLException, IOException {
        Map<String, RequestResult> sent = new HashMap<>();
        for (RequestResult r : load.results()) sent.put(r.request().requestId(), r);
        Map<AccountTarget, List<Ledger>> ledgers = new HashMap<>();
        Set<String> seen = new HashSet<>();
        List<String> issues = new ArrayList<>();
        long successes = 0, failures = 0;
        String query = """
                SELECT o.id AS op_id,o.request_id,o.operation,o.status,o.result_code,
                       f.id AS txn_id,f.account_id,f.subscriber_id,f.subscription_id,f.subscription_cycle_id,
                       f.source_type,f.direction,f.amount_vnd,f.balance_before,f.balance_after
                FROM operation_request o LEFT JOIN financial_transaction f ON f.operation_request_id=o.id
                WHERE o.caller_id=?
                """;
        try (Connection c = connect(); var ps = c.prepareStatement(query);
             PrintWriter accountLog = new PrintWriter(Files.newBufferedWriter(directory.resolve("verification.csv")))) {
            ps.setString(1, config.callerId());
            try (var rs = ps.executeQuery()) {
                while (rs.next()) {
                    String id = rs.getString("request_id");
                    MoneyTestRequest r = planned.get(id);
                    RequestResult response = sent.get(id);
                    if (!seen.add(id)) issues.add(id + " duplicate operation/ledger row");
                    if (r == null || response == null) { issues.add(id + " unexpected operation (not sent)"); continue; }
                    String status = rs.getString("status"), code = rs.getString("result_code"), txn = rs.getString("txn_id");
                    if (!config.operation().equals(rs.getString("operation"))) issues.add(id + " wrong operation");
                    if (response.isTechnicalError()) issues.add(id + " HTTP outcome uncertain; DB status=" + status);
                    else if (!Objects.equals(response.businessStatus(), status) || !Objects.equals(response.resultCode(), code)
                            || !Objects.equals(response.correlationId(), rs.getString("op_id"))) issues.add(id + " response/DB mismatch");
                    if ("SUCCEEDED".equals(status)) {
                        successes++;
                        if (r.expectedFailure() || !(config.operation()+"_SUCCESS").equals(code)) issues.add(id + " unexpected success/code");
                        if (txn == null) { issues.add(id + " missing ledger"); continue; }
                        long amount = rs.getLong("amount_vnd"), b = rs.getLong("balance_before"), a = rs.getLong("balance_after");
                        AccountTarget t = r.target();
                        boolean debit = config.operation().equals("DEBIT");
                        if (!t.accountId().toString().equals(rs.getString("account_id")) || !t.subscriberId().toString().equals(rs.getString("subscriber_id"))
                                || amount != r.amountVnd() || !config.operation().equals(rs.getString("direction"))
                                || !(debit ? "SERVICE_CONSUMPTION" : "CREDIT_TOPUP").equals(rs.getString("source_type"))
                                || !Objects.equals(debit ? t.subscriptionId().toString() : null, rs.getString("subscription_id"))
                                || !Objects.equals(debit ? t.cycleId().toString() : null, rs.getString("subscription_cycle_id"))
                                || a != b + (debit ? -amount : amount) || b < 0 || a < 0 || a > 100_000_000L) issues.add(id + " invalid ledger");
                        if (!response.isTechnicalError() && (!txn.equals(response.transactionId()) || amount != response.financialAmount()
                                || b != response.balanceBefore() || a != response.balanceAfter()
                                || !t.accountId().toString().equals(response.financialAccountId()))) issues.add(id + " financial response mismatch");
                        ledgers.computeIfAbsent(t, k -> new ArrayList<>()).add(new Ledger(amount, b, a));
                    } else if ("FAILED".equals(status)) {
                        failures++;
                        String expected = config.operation().equals("CREDIT") ? "CREDIT_REJECT" : "INSUFFICIENT_BALANCE";
                        if (!r.expectedFailure() || !expected.equals(code) || txn != null || !response.transactionId().isEmpty()) issues.add(id + " incorrect business rejection or extra ledger");
                    } else issues.add(id + " operation not terminal: " + status);
                }
            }
            for (String id : sent.keySet()) if (!seen.contains(id)) issues.add(id + " no committed operation visible");
            accountLog.println("account_id,balance_before,balance_expected,balance_actual,version_before,version_expected,version_actual,ledger_before,ledger_expected,ledger_actual,pass");
            for (var entry : before.entrySet()) {
                AccountTarget target = entry.getKey(); Snapshot initial = entry.getValue();
                Snapshot actual = snapshot(c, target, false);
                List<Ledger> list = new ArrayList<>(ledgers.getOrDefault(target, List.of()));
                boolean debit = config.operation().equals("DEBIT");
                list.sort(debit ? Comparator.comparingLong(Ledger::before).reversed() : Comparator.comparingLong(Ledger::before));
                long expected = initial.balance(), chain = initial.balance();
                boolean validChain = true;
                for (Ledger l : list) {
                    expected += debit ? -l.amount() : l.amount();
                    if (l.before() != chain) validChain = false;
                    chain = l.after();
                }
                long expectedVersion = initial.version() + list.size(), expectedLedger = initial.ledgerCount() + list.size();
                boolean pass = validChain && chain == expected && actual.balance() == expected && actual.version() == expectedVersion && actual.ledgerCount() == expectedLedger;
                if (!pass) issues.add(target.accountId() + " balance/version/ledger chain mismatch");
                accountLog.printf(Locale.ROOT, "%s,%d,%d,%d,%d,%d,%d,%d,%d,%d,%s%n", target.accountId(), initial.balance(), expected,
                        actual.balance(), initial.version(), expectedVersion, actual.version(), initial.ledgerCount(), expectedLedger, actual.ledgerCount(), pass);
            }
        }
        Files.write(directory.resolve("verification-issues.log"), issues);
        return new VerificationResult(successes, failures, issues.size());
    }
}
