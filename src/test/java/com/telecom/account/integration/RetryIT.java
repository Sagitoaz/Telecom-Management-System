package com.telecom.account.integration;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.DebitRequest;
import com.telecom.account.repository.ServiceAccountDAO;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.model.OperationStatus;
import com.telecom.operations.repository.OperationRequestDAO;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.EnumSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

import javax.sql.DataSource;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.time.Duration;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

/**
 * Retry integration tests: use the seeded telecom_dev database only.
 * Run the functional reset SQL before running this class. Do not run other
 * integration tests or the standalone server concurrently with this class.
 * RT-01/02/04 use real InnoDB errors; the other fault scenarios are synthetic.
 */
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
@ActiveProfiles("home")
@Execution(ExecutionMode.SAME_THREAD)
class RetryIT {
    private static final String CALLER = "IT-RETRY";
    private static final int FIXTURE = 1;
    private static final long AMOUNT = 1_000L;
    private static final int LOCK_TIMEOUT = 1205;
    private static final int DEADLOCK = 1213;

    @Autowired private MoneyService moneyService;
    @LocalServerPort private int port;
    @MockitoSpyBean private DataSource dataSource;
    @MockitoSpyBean private ServiceAccountDAO accountDAO;
    @MockitoSpyBean private OperationRequestDAO operationDAO;

    private TestDataHelper helper;
    private final Map<String, List<UUID>> attempts = new ConcurrentHashMap<>();
    private final ThreadLocal<Trace> activeTrace = new ThreadLocal<>();

    private record Command(int fixture, OperationName operation, String requestId, long amount) {}

    // Only explicitly traced service calls get a connection wrapper. All SQL and
    // transaction calls delegate to Hikari/MySQL, except the named fault hooks.
    private static final class Trace {
        final AtomicInteger opened = new AtomicInteger();
        final AtomicInteger commits = new AtomicInteger();
        final AtomicInteger rollbacks = new AtomicInteger();
        final AtomicInteger closed = new AtomicInteger();
        final List<Integer> sqlErrors = new CopyOnWriteArrayList<>();
        final CountDownLatch firstClosed = new CountDownLatch(1);
        CountDownLatch allowSecondOpen;
        SQLException commitReplyError;
        SQLException rollbackError;
    }

    @BeforeEach
    void setUp() throws SQLException {
        helper = new TestDataHelper(dataSource);
        try (Connection c = dataSource.getConnection()) {
            assertEquals("telecom_dev", c.getCatalog(), "Refuse to test another database");
            try (var s = c.createStatement(); var rs = s.executeQuery(
                    "SELECT @@session.innodb_lock_wait_timeout, @@global.innodb_deadlock_detect")) {
                assertTrue(rs.next());
                assertEquals(5, rs.getInt(1), "Expected home profile lock timeout of 5 seconds");
                assertTrue(rs.getBoolean(2), "InnoDB deadlock detection must be enabled");
            }
        }
        // Record each REAL claim INSERT, even if the attempt later rolls back.
        doAnswer(inv -> {
            OperationRequest op = inv.getArgument(1, OperationRequest.class);
            int rows = (Integer) inv.callRealMethod();
            if (CALLER.equals(op.getCallerId()) && rows == 1) {
                attempts.computeIfAbsent(op.getRequestId(), k -> new CopyOnWriteArrayList<>())
                        .add(op.getId());
            }
            return rows;
        }).when(operationDAO).insertProcessingSync(any(Connection.class), any(OperationRequest.class));

        doAnswer(inv -> {
            Trace t = activeTrace.get();
            if (t == null) return inv.callRealMethod();
            int attempt = t.opened.incrementAndGet();
            if (attempt == 2 && t.allowSecondOpen != null) {
                await(t.allowSecondOpen, "Second attempt gate");
            }
            Connection real = (Connection) inv.callRealMethod();
            return wrapConnection(real, t, attempt);
        }).when(dataSource).getConnection();
    }

    private static Object invokeReal(Object target, Method method, Object[] args) throws Throwable {
        try {
            return method.invoke(target, args);
        } catch (InvocationTargetException ex) {
            throw ex.getCause();
        }
    }

    private static Connection wrapConnection(Connection real, Trace trace, int attempt) {
        return (Connection) Proxy.newProxyInstance(RetryIT.class.getClassLoader(),
                new Class<?>[]{Connection.class}, (proxy, method, args) -> {
                    String name = method.getName();
                    if (name.equals("commit") && method.getParameterCount() == 0) {
                        trace.commits.incrementAndGet();
                        Object result = invokeReal(real, method, args);
                        // Simulate a lost reply AFTER the real commit succeeded.
                        if (attempt == 1 && trace.commitReplyError != null) throw trace.commitReplyError;
                        return result;
                    }
                    if (name.equals("rollback") && method.getParameterCount() == 0) {
                        trace.rollbacks.incrementAndGet();
                        // Simulate JDBC failure BEFORE delegating rollback.
                        if (attempt == 1 && trace.rollbackError != null) throw trace.rollbackError;
                    }
                    Object result = invokeReal(real, method, args);
                    if (name.equals("close") && method.getParameterCount() == 0) {
                        trace.closed.incrementAndGet();
                        if (attempt == 1) trace.firstClosed.countDown();
                    }
                    if (name.equals("prepareStatement") && result instanceof PreparedStatement ps) {
                        // Observe REAL vendor errors from SQL execution, including 1213.
                        return Proxy.newProxyInstance(RetryIT.class.getClassLoader(),
                                new Class<?>[]{PreparedStatement.class}, (p, m, a) -> {
                                    try {
                                        return invokeReal(ps, m, a);
                                    } catch (SQLException e) {
                                        if (m.getName().startsWith("execute")) trace.sqlErrors.add(e.getErrorCode());
                                        throw e;
                                    }
                                });
                    }
                    return result;
                });
    }

    private Command command(int fixture, OperationName operation, long amount) {
        return new Command(fixture, operation, UUID.randomUUID().toString(), amount);
    }

    private OperationResult execute(Command c) throws SQLException {
        UUID account = helper.accountId(c.fixture());
        UUID subscriber = helper.subscriberId(c.fixture());
        return switch (c.operation()) {
            case CREDIT -> moneyService.creditMoney(account,
                    new CreditRequest(c.requestId(), subscriber, c.amount()), CALLER);
            case DEBIT -> moneyService.debitMoney(account,
                    new DebitRequest(c.requestId(), subscriber, helper.subscriptionId(c.fixture()), c.amount()), CALLER);
            default -> throw new IllegalArgumentException("Unsupported operation " + c.operation());
        };
    }

    private OperationResult executeTraced(Command c, Trace t) throws SQLException {
        activeTrace.set(t);
        try { return execute(c); }
        finally { activeTrace.remove(); }
    }

    private static void await(CountDownLatch gate, String description) throws SQLException {
        try {
            if (!gate.await(20, TimeUnit.SECONDS)) throw new SQLException(description + " timed out", "HY000", 9001);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new SQLException(description + " interrupted", e);
        }
    }

    private static void stop(ExecutorService pool) throws InterruptedException {
        pool.shutdownNow();
        assertTrue(pool.awaitTermination(30, TimeUnit.SECONDS), "Worker did not stop");
    }

    private static SQLException error(int code) {
        return new SQLException("RT injected error " + code, code == DEADLOCK ? "40001" : "HY000", code);
    }

    private TestDataHelper.AccountSnapshot snapshot(int fixture) throws SQLException {
        return helper.getAccountSnapshot(helper.accountId(fixture));
    }

    private List<UUID> ids(Command c) {
        return List.copyOf(attempts.getOrDefault(c.requestId(), List.of()));
    }

    private long countOperationId(UUID id) throws SQLException {
        try (Connection c = dataSource.getConnection();
             var ps = c.prepareStatement("SELECT COUNT(*) FROM operation_request WHERE id=?")) {
            ps.setString(1, id.toString());
            try (var rs = ps.executeQuery()) { assertTrue(rs.next()); return rs.getLong(1); }
        }
    }

    private void verifyAttempts(Command c, int expected, UUID committed) throws SQLException {
        List<UUID> recorded = ids(c);
        assertEquals(expected, recorded.size(), "Wrong number of real claim INSERTs");
        assertEquals(expected, new HashSet<>(recorded).size(), "Attempt IDs must be distinct");
        if (committed != null) assertEquals(committed, recorded.getLast());
        for (UUID id : recorded) {
            boolean kept = id.equals(committed);
            assertEquals(kept ? 1L : 0L, countOperationId(id), "Unexpected persisted attempt " + id);
            if (!kept) assertNull(helper.findLedger(id), "Rolled-back attempt left a ledger");
        }
        assertEquals(committed == null ? 0L : 1L, helper.countOperationsByRequestId(c.requestId()));
    }

    private void verifyTrace(Trace t, int opens, int commits, int rollbacks) {
        assertEquals(opens, t.opened.get(), "Connection acquisitions / attempts");
        assertEquals(opens, t.closed.get(), "All borrowed connections must be closed");
        assertEquals(commits, t.commits.get(), "COMMIT calls");
        assertEquals(rollbacks, t.rollbacks.get(), "ROLLBACK calls");
    }

    private void verifySuccess(Command c, OperationResult result,
                               TestDataHelper.AccountSnapshot before, int expectedAttempts) throws SQLException {
        assertEquals(c.requestId(), result.requestId());
        assertEquals(c.operation(), result.operation());
        assertEquals(OperationStatus.SUCCEEDED, result.status());
        assertEquals(c.operation().name() + "_SUCCESS", result.code());
        verifyCommittedSuccess(c, before, expectedAttempts, result);
    }

    // Also used by RT-07: database committed, although no successful response reached the caller.
    private void verifyCommittedSuccess(Command c, TestDataHelper.AccountSnapshot before,
                                        int expectedAttempts, OperationResult result) throws SQLException {
        long delta = c.operation() == OperationName.CREDIT ? c.amount() : -c.amount();
        var after = snapshot(c.fixture());
        assertEquals(before.balance() + delta, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());
        var op = helper.findOperation(CALLER, c.operation().name(), c.requestId());
        assertNotNull(op);
        assertEquals("SUCCEEDED", op.status());
        assertEquals(c.operation().name() + "_SUCCESS", op.resultCode());
        verifyAttempts(c, expectedAttempts, op.operationId());
        var ledger = helper.findLedger(op.operationId());
        assertNotNull(ledger);
        assertEquals(helper.accountId(c.fixture()), ledger.accountId());
        assertEquals(helper.subscriberId(c.fixture()), ledger.subscriberId());
        assertEquals(c.amount(), ledger.amount());
        assertEquals(before.balance(), ledger.balanceBefore());
        assertEquals(after.balance(), ledger.balanceAfter());
        assertEquals(c.operation().name(), ledger.direction());
        if (c.operation() == OperationName.DEBIT) {
            assertEquals("SERVICE_CONSUMPTION", ledger.sourceType());
            assertEquals(helper.subscriptionId(c.fixture()).toString(), ledger.subscriptionId());
            assertEquals(helper.cycleId(c.fixture()).toString(), ledger.cycleId());
        } else {
            assertEquals("CREDIT_TOPUP", ledger.sourceType());
            assertNull(ledger.subscriptionId());
            assertNull(ledger.cycleId());
        }
        if (result != null) {
            assertEquals(op.operationId().toString(), result.correlationId());
            assertNotNull(result.financial());
            assertEquals(ledger.transactionId(), result.financial().txnId());
            assertEquals(ledger.accountId(), result.financial().accountId());
            assertEquals(c.amount(), result.financial().amountVnd());
            assertEquals(before.balance(), result.financial().balanceBefore());
            assertEquals(after.balance(), result.financial().balanceAfter());
        }
    }

    private void verifyNoCommit(Command c, TestDataHelper.AccountSnapshot before, int expected) throws SQLException {
        assertEquals(before, snapshot(c.fixture()));
        assertNull(helper.findOperation(CALLER, c.operation().name(), c.requestId()));
        verifyAttempts(c, expected, null);
    }

    // table is a constant controlled by this test, never user input.
    private static void lockRow(Connection c, String table, UUID id) throws SQLException {
        if (!table.equals("service_account") && !table.equals("package_subscription")) {
            throw new IllegalArgumentException("Unexpected lock table");
        }
        try (var ps = c.prepareStatement("SELECT id FROM " + table + " WHERE id=? FOR UPDATE")) {
            ps.setString(1, id.toString());
            try (var rs = ps.executeQuery()) { assertTrue(rs.next(), "Fixture row missing"); }
        }
    }

    // Inject after the actual account UPDATE; use real SQL and real rollback.
    private void failAfterUpdate(int fixture, AtomicInteger calls, List<SQLException> faults) throws SQLException {
        doAnswer(inv -> {
            int rows = (Integer) inv.callRealMethod();
            assertEquals(1, rows);
            int n = calls.getAndIncrement();
            if (n < faults.size()) throw faults.get(n);
            return rows;
        }).when(accountDAO).updateBalance(any(Connection.class), eq(helper.accountId(fixture)), anyLong(), anyLong());
    }

    @ParameterizedTest(name = "RT-01 {0}: real lock timeout then success")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void retryAfterRealLockTimeout(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        var firstTimeout = new CountDownLatch(1);
        var releaseError = new CountDownLatch(1);
        var errors = new CopyOnWriteArrayList<Integer>();
        doAnswer(inv -> {
            try { return inv.callRealMethod(); }
            catch (SQLException e) {
                errors.add(e.getErrorCode());
                if (e.getErrorCode() == LOCK_TIMEOUT && errors.size() == 1) {
                    firstTimeout.countDown();
                    await(releaseError, "Release real timeout");
                }
                throw e;
            }
        }).when(accountDAO).findByIdForUpdate(any(Connection.class), eq(helper.accountId(FIXTURE)));

        ExecutorService pool = Executors.newSingleThreadExecutor();
        OperationResult result;
        try (Connection blocker = dataSource.getConnection()) {
            blocker.setAutoCommit(false);
            try {
                lockRow(blocker, "service_account", helper.accountId(FIXTURE));
                var future = pool.submit(() -> executeTraced(c, trace));
                await(firstTimeout, "Wait for actual MySQL 1205");
                blocker.rollback();
                releaseError.countDown();
                result = future.get(30, TimeUnit.SECONDS);
            } finally {
                try { blocker.rollback(); } finally { releaseError.countDown(); }
            }
        } finally { releaseError.countDown(); stop(pool); }
        assertEquals(List.of(LOCK_TIMEOUT), errors);
        assertEquals(List.of(LOCK_TIMEOUT), trace.sqlErrors);
        verifyTrace(trace, 2, 1, 1);
        verifySuccess(c, result, before, 2);
    }

    @Test
    @DisplayName("RT-02: real InnoDB deadlock -> DEBIT retry")
    void retryAfterRealDeadlock() throws Exception {
        var c = command(FIXTURE, OperationName.DEBIT, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        var accountLocked = new CountDownLatch(1);
        doAnswer(inv -> {
            Object account = inv.callRealMethod();
            accountLocked.countDown();
            return account;
        }).when(accountDAO).findByIdForUpdate(any(Connection.class), eq(helper.accountId(FIXTURE)));

        ExecutorService pool = Executors.newSingleThreadExecutor();
        OperationResult result;
        try (Connection blocker = dataSource.getConnection()) {
            blocker.setAutoCommit(false);
            try {
                // Increase blocker transaction weight so InnoDB normally chooses
                // the smaller service transaction as victim. Never commit these writes.
                try (var ps = blocker.prepareStatement("UPDATE service_account SET version=version+1 WHERE id=?")) {
                    for (int n : new int[]{4,5,7,8,10,11,12}) {
                        ps.setString(1, helper.accountId(n).toString());
                        assertEquals(1, ps.executeUpdate());
                    }
                }
                lockRow(blocker, "package_subscription", helper.subscriptionId(FIXTURE));
                var future = pool.submit(() -> executeTraced(c, trace));
                await(accountLocked, "DEBIT must hold account lock");
                // Service: Account -> Subscription. Blocker: Subscription -> Account.
                // Whichever requests its second lock first creates the wait cycle
                // as soon as the other requests its second lock.
                SQLException blockerError = null;
                try { lockRow(blocker, "service_account", helper.accountId(FIXTURE)); }
                catch (SQLException e) { blockerError = e; }
                finally { blocker.rollback(); }
                result = future.get(30, TimeUnit.SECONDS);
                assertNull(blockerError, "MySQL chose the blocker as victim; this run did not prove service retry");
            } finally { blocker.rollback(); }
        } finally { stop(pool); }
        assertEquals(List.of(DEADLOCK), trace.sqlErrors, "Service must receive a REAL 1213");
        verifyTrace(trace, 2, 1, 1);
        verifySuccess(c, result, before, 2);
    }

    @ParameterizedTest(name = "RT-03 {0}: succeed on third attempt")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void succeedsOnThirdAttempt(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        var calls = new AtomicInteger();
        // These two error codes are synthetic, not actual lock failures.
        failAfterUpdate(FIXTURE, calls, List.of(error(LOCK_TIMEOUT), error(DEADLOCK)));
        var result = executeTraced(c, trace);
        assertEquals(3, calls.get());
        verifyTrace(trace, 3, 1, 2);
        verifySuccess(c, result, before, 3);
    }

    private HttpResponse<String> post(Command c) throws Exception {
        String extra = c.operation() == OperationName.DEBIT
                ? ",\"subscriptionId\":\"" + helper.subscriptionId(c.fixture()) + "\"" : "";
        String body = "{\"requestId\":\"" + c.requestId() + "\",\"subscriberId\":\""
                + helper.subscriberId(c.fixture()) + "\",\"amountVnd\":" + c.amount() + extra + "}";
        String endpoint = c.operation() == OperationName.CREDIT ? "credits" : "debits";
        var request = HttpRequest.newBuilder(URI.create("http://localhost:" + port + "/api/v1/accounts/"
                        + helper.accountId(c.fixture()) + "/" + endpoint))
                .timeout(Duration.ofSeconds(60)).header("Content-Type", "application/json")
                .header("X-Caller-Id", CALLER).POST(HttpRequest.BodyPublishers.ofString(body)).build();
        return HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build()
                .send(request, HttpResponse.BodyHandlers.ofString());
    }

    @ParameterizedTest(name = "RT-04 {0}: exhaust 3 real lock timeouts -> HTTP 503")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void retryExhaustedReturns503(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var errors = new CopyOnWriteArrayList<Integer>();
        doAnswer(inv -> {
            try { return inv.callRealMethod(); }
            catch (SQLException e) { errors.add(e.getErrorCode()); throw e; }
        }).when(accountDAO).findByIdForUpdate(any(Connection.class), eq(helper.accountId(FIXTURE)));
        HttpResponse<String> response;
        // Keep the blocker locked until the REAL HTTP call completes.
        try (Connection blocker = dataSource.getConnection()) {
            blocker.setAutoCommit(false);
            try {
                lockRow(blocker, "service_account", helper.accountId(FIXTURE));
                response = post(c);
            } finally { blocker.rollback(); }
        }
        assertEquals(503, response.statusCode(), response.body());
        assertEquals(List.of(LOCK_TIMEOUT, LOCK_TIMEOUT, LOCK_TIMEOUT), errors);
        verifyNoCommit(c, before, 3);
    }

    @Test
    @DisplayName("RT-05: retry reads new balance after another DEBIT commits")
    void retryReadsLatestBalance() throws Exception {
        int fixture = 6; // reserved exclusively for RT-05
        var first = command(fixture, OperationName.DEBIT, 80_000L);
        var other = command(fixture, OperationName.DEBIT, 70_000L);
        var before = snapshot(fixture);
        assertEquals(100_000L, before.balance(), "Reset functional fixtures before running RetryIT");
        var trace = new Trace();
        trace.allowSecondOpen = new CountDownLatch(1);
        var calls = new AtomicInteger();
        // First update is by the retried request. The next real UPDATE is by
        // the competitor; retry must reject before executing another UPDATE.
        failAfterUpdate(fixture, calls, List.of(error(LOCK_TIMEOUT)));
        ExecutorService pool = Executors.newSingleThreadExecutor();
        OperationResult retried;
        try {
            var future = pool.submit(() -> executeTraced(first, trace));
            await(trace.firstClosed, "First attempt must rollback and return connection");
            assertEquals(1, trace.rollbacks.get());
            assertEquals(before, snapshot(fixture));
            verifyAttempts(first, 1, null);
            // The second acquisition is gated, not a timing-dependent sleep.
            // This proves another request can commit between attempts.
            var result = execute(other);
            verifySuccess(other, result, before, 1);
            assertEquals(30_000L, snapshot(fixture).balance());
            trace.allowSecondOpen.countDown();
            retried = future.get(30, TimeUnit.SECONDS);
        } finally { trace.allowSecondOpen.countDown(); stop(pool); }
        assertEquals(first.requestId(), retried.requestId());
        assertEquals(OperationName.DEBIT, retried.operation());
        assertEquals(OperationStatus.FAILED, retried.status());
        assertEquals("INSUFFICIENT_BALANCE", retried.code());
        assertNull(retried.financial());
        var op = helper.findOperation(CALLER, "DEBIT", first.requestId());
        assertNotNull(op);
        assertEquals("FAILED", op.status());
        assertEquals("INSUFFICIENT_BALANCE", op.resultCode());
        assertEquals(op.operationId().toString(), retried.correlationId());
        verifyAttempts(first, 2, op.operationId());
        assertNull(helper.findLedger(op.operationId()));
        assertEquals(2, calls.get(), "Only first rolled-back UPDATE and competitor UPDATE may execute");
        verifyTrace(trace, 2, 1, 1); // second attempt commits a FAILED operation
        var after = snapshot(fixture);
        assertEquals(30_000L, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());
    }

    @ParameterizedTest(name = "RT-06 {0}: non-retryable SQL error")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void noRetryOnOrdinarySqlError(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        var calls = new AtomicInteger();
        var fault = error(9000);
        failAfterUpdate(FIXTURE, calls, List.of(fault));
        assertSame(fault, assertThrows(SQLException.class, () -> executeTraced(c, trace)));
        assertEquals(1, calls.get());
        verifyTrace(trace, 1, 0, 1);
        verifyNoCommit(c, before, 1);
    }

    @ParameterizedTest(name = "RT-07 {0}: real COMMIT succeeds but reply fails")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void noRetryAfterCommitStarted(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        // Intentionally use a normally retryable code, to exercise commitStarted.
        // A real lost connection typically has another SQLState / vendor code.
        trace.commitReplyError = error(LOCK_TIMEOUT);
        var thrown = assertThrows(SQLException.class, () -> executeTraced(c, trace));
        assertSame(trace.commitReplyError, thrown);
        verifyTrace(trace, 1, 1, 1);
        // Rollback issued after COMMIT cannot undo that committed transaction.
        verifyCommittedSuccess(c, before, 1, null);
    }

    @ParameterizedTest(name = "RT-08 {0}: rollback fails -> no retry, close connection")
    @EnumSource(value = OperationName.class, names = {"CREDIT", "DEBIT"})
    void noRetryWhenRollbackFails(OperationName operation) throws Exception {
        var c = command(FIXTURE, operation, AMOUNT);
        var before = snapshot(FIXTURE);
        var trace = new Trace();
        var calls = new AtomicInteger();
        SQLException original = error(LOCK_TIMEOUT);
        trace.rollbackError = error(9002);
        failAfterUpdate(FIXTURE, calls, List.of(original));
        var thrown = assertThrows(IllegalStateException.class, () -> executeTraced(c, trace));
        assertSame(original, thrown.getCause());
        assertTrue(List.of(original.getSuppressed()).contains(trace.rollbackError),
                "Original exception must retain rollback error");
        assertEquals(1, calls.get());
        verifyTrace(trace, 1, 0, 1);
        // The synthetic failure intercepts only our wrapper's rollback(). The
        // underlying Hikari connection is still healthy and close() can clean
        // its uncommitted work. This is NOT proof of recovery after network loss.
        verifyNoCommit(c, before, 1);
    }
}
