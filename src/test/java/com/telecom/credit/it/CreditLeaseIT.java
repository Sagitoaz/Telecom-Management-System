package com.telecom.credit.it;

import com.telecom.account.config.MoneyLimit;
import com.telecom.account.queue.MoneyQueue;
import com.telecom.account.repository.FinancialTransactionDAO;
import com.telecom.account.repository.ServiceAccountDAO;
import com.telecom.account.service.MoneyCore;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.repository.OperationRequestDAO;
import com.telecom.operations.service.CanonicalPayload;
import com.telecom.operations.service.ClaimAdmissionControl;
import com.telecom.operations.service.OperationClaimService;
import com.telecom.operations.service.OperationClaimWriter;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;
import tools.jackson.databind.ObjectMapper;
import tools.jackson.databind.json.JsonMapper;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Integration test (MySQL thật) cho lease / fencing token / attempt_count / exponential backoff / RECOVERY_EXHAUSTED.
 * Gọi trực tiếp OperationRequestDAO và MoneyService.recoverCredit (không mock). Thời gian "trôi" được mô phỏng
 * bằng UPDATE lease_until/retry_at về quá khứ (ghi rõ trong bằng chứng), KHÔNG chờ thật 60 giây.
 */
@TestMethodOrder(MethodOrderer.MethodName.class)
class CreditLeaseIT {

    static DataSource ds;
    static OperationRequestDAO opDao;
    static MoneyService moneyService;
    static final String RUN = UUID.randomUUID().toString().substring(0, 8);

    @BeforeAll
    static void setUp() {
        ds = ItDb.dataSource();
        ObjectMapper mapper = JsonMapper.builder().findAndAddModules().build();
        opDao = new OperationRequestDAO(mapper);
        MoneyCore core = new MoneyCore(new MoneyLimit(100_000_000L, 10_000_000L));
        OperationClaimService claim = new OperationClaimService(opDao, new OperationClaimWriter(opDao, ds), mapper, ds);
        moneyService = new MoneyService(new ServiceAccountDAO(), new FinancialTransactionDAO(), opDao, core, ds,
                claim, new ClaimAdmissionControl(), new MoneyQueue(), mapper);
    }

    // ---------------------------------------------------------------- helpers
    record Op(UUID id, ItDb.Fixture fx, String requestId, long amount) {}

    private Op newOp(String tag, long accountBalance, long amount) throws SQLException {
        try (Connection c = ds.getConnection()) {
            ItDb.Fixture fx = ItDb.newFixture(c, accountBalance);
            return newOpFor(c, tag, fx, amount);
        }
    }

    private Op newOpFor(Connection c, String tag, ItDb.Fixture fx, long amount) throws SQLException {
        String requestId = "junit-" + RUN + "-" + tag + "-" + UUID.randomUUID().toString().substring(0, 6);
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("accountId", fx.accountId().toString());
        payload.put("subscriberId", fx.subscriberId().toString());
        payload.put("amountVnd", amount);
        String canonical = CanonicalPayload.canonicalize(payload);
        OperationRequest op = OperationRequest.newRequest("junit-" + RUN, requestId, OperationName.CREDIT,
                CanonicalPayload.sha256(canonical), payload, java.time.LocalDateTime.now(java.time.ZoneOffset.UTC));
        c.setAutoCommit(true);
        assertEquals(1, opDao.insertProcessing(c, op));
        return new Op(op.getId(), fx, requestId, amount);
    }

    private Long acquire(UUID opId, String worker) throws SQLException {
        try (Connection c = ds.getConnection()) {
            c.setAutoCommit(false);
            Long fence = opDao.tryAcquireRecoveyLease(c, opId, worker);
            c.commit();
            return fence;
        }
    }

    /** MÔ PHỎNG thời gian trôi: lease và retry_at về quá khứ. */
    private void expire(UUID opId) throws SQLException {
        try (Connection c = ds.getConnection()) {
            ItDb.exec(c, "UPDATE operation_request SET lease_until = UTC_TIMESTAMP(6) - INTERVAL 1 SECOND, retry_at = UTC_TIMESTAMP(6) - INTERVAL 1 SECOND WHERE id=?", opId.toString());
        }
    }

    private Map<String, String> row(UUID opId) throws SQLException {
        try (Connection c = ds.getConnection();
             var ps = c.prepareStatement("SELECT status, result_code, attempt_count, fence, lease_owner, lease_until, retry_at, TIMESTAMPDIFF(SECOND, UTC_TIMESTAMP(6), retry_at) AS retry_in FROM operation_request WHERE id=?")) {
            ps.setString(1, opId.toString());
            try (var rs = ps.executeQuery()) {
                assertTrue(rs.next());
                Map<String, String> m = new LinkedHashMap<>();
                for (String k : List.of("status", "result_code", "attempt_count", "fence", "lease_owner", "lease_until", "retry_at", "retry_in")) {
                    m.put(k, rs.getString(k));
                }
                return m;
            }
        }
    }

    private long balance(UUID accountId) throws SQLException {
        try (Connection c = ds.getConnection()) {
            return Long.parseLong(ItDb.scalar(c, "SELECT balance_vnd FROM service_account WHERE id=?", accountId.toString()));
        }
    }

    private int ledgerCount(UUID accountId) throws SQLException {
        try (Connection c = ds.getConnection()) {
            return Integer.parseInt(ItDb.scalar(c, "SELECT COUNT(*) FROM financial_transaction WHERE account_id=?", accountId.toString()));
        }
    }

    // ---------------------------------------------------------------- RC03: hai worker không cùng giành một lease còn hiệu lực
    @Test
    void RC03_twoWorkersCannotHoldSameValidLease() throws Exception {
        final int rounds = 40;
        int bothWon = 0;
        int noneWon = 0;
        int oneWon = 0;
        ExecutorService pool = Executors.newFixedThreadPool(2);
        try {
            for (int i = 0; i < rounds; i++) {
                Op op = newOp("rc03", 0, 1000);
                CyclicBarrier barrier = new CyclicBarrier(2);
                Callable<Long> w1 = () -> {
                    barrier.await();
                    return acquire(op.id(), "W1");
                };
                Callable<Long> w2 = () -> {
                    barrier.await();
                    return acquire(op.id(), "W2");
                };
                Future<Long> f1 = pool.submit(w1);
                Future<Long> f2 = pool.submit(w2);
                Long r1 = f1.get(30, TimeUnit.SECONDS);
                Long r2 = f2.get(30, TimeUnit.SECONDS);
                int winners = (r1 != null ? 1 : 0) + (r2 != null ? 1 : 0);
                if (winners == 2) bothWon++;
                else if (winners == 0) noneWon++;
                else oneWon++;
                Map<String, String> r = row(op.id());
                assertEquals("1", r.get("attempt_count"), "attempt_count phải =1 sau lease đầu");
                assertEquals("1", r.get("fence"), "fence phải =1 sau lease đầu");
                assertEquals(r1 != null ? "W1" : "W2", r.get("lease_owner"), "lease_owner phải là worker thắng");
            }
        } finally {
            pool.shutdownNow();
        }
        ItDb.evidence("RC03 rounds=" + rounds + " exactlyOneWinner=" + oneWon + " bothWon=" + bothWon + " noneWon=" + noneWon);
        assertEquals(0, bothWon, "Không được có vòng nào cả hai worker cùng giành lease");
        assertEquals(0, noneWon, "Luôn phải có đúng một worker thắng");
        assertEquals(rounds, oneWon);
    }

    // ---------------------------------------------------------------- RC03b: lease hết hạn thì worker khác giành được (fence tăng)
    @Test
    void RC03b_expiredLeaseCanBeTakenByAnotherWorker() throws Exception {
        Op op = newOp("rc03b", 0, 1000);
        Long f1 = acquire(op.id(), "W1");
        assertEquals(1L, f1);
        assertNull(acquire(op.id(), "W2"), "Lease còn hạn: W2 không được giành");
        ItDb.evidence("RC03b W2 khi lease còn hiệu lực => null (đúng)");
        expire(op.id());
        Long f2 = acquire(op.id(), "W2");
        assertEquals(2L, f2, "Sau khi hết hạn W2 giành được và fence tăng lên 2");
        Map<String, String> r = row(op.id());
        assertEquals("W2", r.get("lease_owner"));
        assertEquals("2", r.get("attempt_count"));
        ItDb.evidence("RC03b sau hết hạn: W2 fence=" + f2 + " attempt_count=" + r.get("attempt_count"));
    }

    // ---------------------------------------------------------------- RC04a: worker cũ (khác owner, fence cũ) không được cập nhật tiền
    @Test
    void RC04a_staleWorkerWithOldFenceCannotUpdateMoney() throws Exception {
        Op op = newOp("rc04a", 5_000, 1_000);
        assertEquals(1L, acquire(op.id(), "W1"));
        expire(op.id());
        assertEquals(2L, acquire(op.id(), "W2"));

        IllegalStateException ex = assertThrows(IllegalStateException.class,
                () -> moneyService.recoverCredit(op.id(), "W1", 1L));
        ItDb.evidence("RC04a W1(fence=1) bị từ chối: " + ex.getMessage());
        assertEquals("Worker has lost execution right", ex.getMessage());
        assertEquals(5_000L, balance(op.fx().accountId()), "Balance không đổi");
        assertEquals(0, ledgerCount(op.fx().accountId()), "Không có ledger");
        assertEquals("PROCESSING", row(op.id()).get("status"));
        assertEquals("W2", row(op.id()).get("lease_owner"));

        // Worker hợp lệ (W2, fence=2) hoàn tất đúng một lần
        moneyService.recoverCredit(op.id(), "W2", 2L);
        assertEquals(6_000L, balance(op.fx().accountId()));
        assertEquals(1, ledgerCount(op.fx().accountId()));
        Map<String, String> r = row(op.id());
        assertEquals("SUCCEEDED", r.get("status"));
        assertNull(r.get("lease_owner"));
        assertNull(r.get("lease_until"));
        assertNull(r.get("retry_at"));
        ItDb.evidence("RC04a W2(fence=2) hoàn tất: balance=6000 ledger=1 lease/retry đã xoá");
    }

    // ---------------------------------------------------------------- RC04b: cùng workerId nhưng fence cũ
    @Test
    void RC04b_sameWorkerIdButOldFenceIsRejected() throws Exception {
        Op op = newOp("rc04b", 5_000, 1_000);
        assertEquals(1L, acquire(op.id(), "WX"));
        expire(op.id());
        assertEquals(2L, acquire(op.id(), "WX"));
        IllegalStateException ex = assertThrows(IllegalStateException.class,
                () -> moneyService.recoverCredit(op.id(), "WX", 1L));
        ItDb.evidence("RC04b WX(fence=1) khi fence hiện tại=2 bị từ chối: " + ex.getMessage());
        assertEquals(5_000L, balance(op.fx().accountId()));
        assertEquals(0, ledgerCount(op.fx().accountId()));
        moneyService.recoverCredit(op.id(), "WX", 2L);
        assertEquals(6_000L, balance(op.fx().accountId()));
        assertEquals(1, ledgerCount(op.fx().accountId()));
    }

    // ---------------------------------------------------------------- RC04c: lease đã hết hạn (chưa ai giành lại) => không được ghi tiền
    @Test
    void RC04c_expiredLeaseWorkerCannotUpdateMoney() throws Exception {
        Op op = newOp("rc04c", 5_000, 1_000);
        assertEquals(1L, acquire(op.id(), "W1"));
        expire(op.id());
        IllegalStateException ex = assertThrows(IllegalStateException.class,
                () -> moneyService.recoverCredit(op.id(), "W1", 1L));
        ItDb.evidence("RC04c W1 với lease đã hết hạn bị từ chối: " + ex.getMessage());
        assertEquals(5_000L, balance(op.fx().accountId()));
        assertEquals(0, ledgerCount(op.fx().accountId()));
        assertEquals("PROCESSING", row(op.id()).get("status"));
    }

    // ---------------------------------------------------------------- RC05: attempt_count, exponential backoff, ngân sách recovery, RECOVERY_EXHAUSTED
    @Test
    void RC05_attemptCountBackoffAndExhaustion() throws Exception {
        Op op = newOp("rc05", 0, 1_000);
        long[] expectedBackoff = {60, 120, 240, 480, 900, 900, 900, 900};
        List<String> lines = new ArrayList<>();
        for (int i = 1; i <= 8; i++) {
            expire(op.id());
            Long fence = acquire(op.id(), "WK");
            assertNotNull(fence, "Lần giành lease thứ " + i + " phải thành công");
            assertEquals((long) i, fence, "fence phải =" + i);
            Map<String, String> r = row(op.id());
            assertEquals(String.valueOf(i), r.get("attempt_count"));
            long retryIn = Long.parseLong(r.get("retry_in"));
            lines.add("RC05 attempt=" + i + " fence=" + fence + " retry_in_s=" + retryIn + " expected~" + expectedBackoff[i - 1]);
            // retry_at được đặt = now + backoff (sai số do TIMESTAMPDIFF cắt phần nguyên + thời gian chạy)
            assertTrue(Math.abs(retryIn - expectedBackoff[i - 1]) <= 3,
                    "backoff lần " + i + " phải ≈" + expectedBackoff[i - 1] + "s, thực tế " + retryIn + "s");
        }
        lines.forEach(ItDb::evidence);

        // Hết ngân sách: không giành thêm lease và không còn trong danh sách recoverable
        expire(op.id());
        assertNull(acquire(op.id(), "WK"), "attempt_count=8 => không được giành lease lần 9");
        try (Connection c = ds.getConnection()) {
            assertFalse(opDao.findRecoverableCredits(c, 1000).contains(op.id()), "Op hết ngân sách không được nằm trong recoverable");
            c.setAutoCommit(false);
            int marked = opDao.markExhaustedCredits(c, 1000);
            c.commit();
            ItDb.evidence("RC05 markExhaustedCredits cập nhật " + marked + " dòng");
            assertTrue(marked >= 1);
        }
        Map<String, String> r = row(op.id());
        ItDb.evidence("RC05 sau exhausted: status=" + r.get("status") + " result_code=" + r.get("result_code") + " fence=" + r.get("fence")
                + " retry_at=" + r.get("retry_at") + " lease_owner=" + r.get("lease_owner") + " lease_until=" + r.get("lease_until"));
        assertEquals("RECOVERY_EXHAUSTED", r.get("result_code"));
        assertNull(r.get("retry_at"));
        assertNull(r.get("lease_owner"));
        assertNull(r.get("lease_until"));
        assertEquals("9", r.get("fence"), "fence tăng thêm 1 khi đánh dấu exhausted (vô hiệu hoá worker cũ)");
        assertEquals("8", r.get("attempt_count"));
        // Worker cuối (fence=8) không còn quyền ghi tiền
        try (Connection c = ds.getConnection()) {
            assertFalse(opDao.hasExecutionRight(c, op.id(), "WK", 8L));
        }
        assertEquals(0L, balance(op.fx().accountId()));
        assertEquals(0, ledgerCount(op.fx().accountId()));
        // GHI NHẬN thiết kế: status vẫn PROCESSING (không phải FAILED) -> xem CREDIT_DEFECT_REPORT.md (OBS-02)
        ItDb.evidence("RC05 OBS: status sau RECOVERY_EXHAUSTED = " + r.get("status"));
    }
}
