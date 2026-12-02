package com.telecom.account.integration;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.DebitRequest;
import com.telecom.account.repository.FinancialTransactionDAO;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.model.OperationStatus;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

@SpringBootTest
@ActiveProfiles("home")
@Execution(ExecutionMode.SAME_THREAD)
class ConcurrencyIT {

    private static final String CALLER_ID = "IT-CONCURRENCY";
    private static final int WORKERS = 20;
    private static final long AMOUNT = 1_000L;
    private static final long MAX_BALANCE = 100_000_000L;

    @Autowired
    private MoneyService moneyService;

    @Autowired
    private DataSource dataSource;

    // All DAO methods remain real except the explicitly targeted test hook.
    // Spring resets the stubbing after each test method by default.
    @MockitoSpyBean
    private FinancialTransactionDAO financialTxnDAO;

    private TestDataHelper helper;

    @BeforeEach
    void setUp() throws SQLException {
        try (var connection = dataSource.getConnection()) {
            assertEquals("telecom_dev", connection.getCatalog());
        }
        helper = new TestDataHelper(dataSource);
    }

    private record MoneyCommand(int fixture, OperationName operation,
                                String requestId, long amount) {}

    private MoneyCommand command(int fixture, OperationName operation, long amount) {
        return new MoneyCommand(fixture, operation, UUID.randomUUID().toString(), amount);
    }

    private List<MoneyCommand> commands(int fixture, int credits, int debits, long amount) {
        List<MoneyCommand> result = new ArrayList<>();
        for (int i = 0; i < credits; i++) {
            result.add(command(fixture, OperationName.CREDIT, amount));
        }
        for (int i = 0; i < debits; i++) {
            result.add(command(fixture, OperationName.DEBIT, amount));
        }
        return result;
    }

    private OperationResult execute(MoneyCommand command) throws SQLException {
        UUID accountId = helper.accountId(command.fixture());
        UUID subscriberId = helper.subscriberId(command.fixture());
        return switch (command.operation()) {
            case CREDIT -> moneyService.creditMoney(accountId,
                    new CreditRequest(command.requestId(), subscriberId, command.amount()),
                    CALLER_ID);
            case DEBIT -> moneyService.debitMoney(accountId,
                    new DebitRequest(command.requestId(), subscriberId,
                            helper.subscriptionId(command.fixture()), command.amount()),
                    CALLER_ID);
            default -> throw new IllegalArgumentException("Unsupported operation: " + command.operation());
        };
    }

    private List<Future<OperationResult>> submitTogether(ExecutorService executor,
            List<MoneyCommand> commands, CountDownLatch ready, CountDownLatch start) {
        List<Future<OperationResult>> futures = new ArrayList<>();
        for (MoneyCommand command : commands) {
            futures.add(executor.submit(() -> {
                ready.countDown();
                if (!start.await(15, TimeUnit.SECONDS)) {
                    throw new IllegalStateException("Start gate was not released");
                }
                return execute(command);
            }));
        }
        return futures;
    }

    private List<OperationResult> collect(List<Future<OperationResult>> futures) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(60);
        List<OperationResult> results = new ArrayList<>();
        for (Future<OperationResult> future : futures) {
            long remaining = deadline - System.nanoTime();
            assertTrue(remaining > 0, "Concurrent batch exceeded its deadline");
            // ExecutionException is not swallowed: an unexpected technical error fails the test.
            results.add(future.get(remaining, TimeUnit.NANOSECONDS));
        }
        return results;
    }

    private void shutdown(ExecutorService executor) throws InterruptedException {
        executor.shutdownNow();
        assertTrue(executor.awaitTermination(30, TimeUnit.SECONDS), "Worker threads did not stop");
    }

    private List<OperationResult> runConcurrent(List<MoneyCommand> commands) throws Exception {
        ExecutorService executor = Executors.newFixedThreadPool(commands.size());
        CountDownLatch ready = new CountDownLatch(commands.size());
        CountDownLatch start = new CountDownLatch(1);
        try {
            var futures = submitTogether(executor, commands, ready, start);
            assertTrue(ready.await(10, TimeUnit.SECONDS), "Workers not ready");
            start.countDown();
            return collect(futures);
        } finally {
            start.countDown();
            shutdown(executor);
        }
    }

    private TestDataHelper.AccountSnapshot initial(int fixture, long balance,
                                                     long version, long ledgerCount) throws SQLException {
        var before = helper.getAccountSnapshot(helper.accountId(fixture));
        assertEquals(balance, before.balance(), "Reset functional data before running this class");
        assertEquals(version, before.version());
        assertEquals(ledgerCount, before.ledgerCount());
        return before;
    }

    private void verifySuccess(MoneyCommand command, OperationResult result,
                               Set<UUID> operationIds, Set<UUID> ledgerIds) throws SQLException {
        assertEquals(command.requestId(), result.requestId());
        assertEquals(command.operation(), result.operation());
        assertEquals(OperationStatus.SUCCEEDED, result.status());
        String code = command.operation().name() + "_SUCCESS";
        assertEquals(code, result.code());
        var operation = helper.findOperation(CALLER_ID, command.operation().name(), command.requestId());
        assertNotNull(operation);
        assertTrue(operationIds.add(operation.operationId()), "Duplicate operation ID");
        assertEquals("SUCCEEDED", operation.status());
        assertEquals(code, operation.resultCode());
        assertEquals(operation.operationId().toString(), result.correlationId());
        assertEquals(1L, helper.countOperationsByRequestId(command.requestId()));

        var ledger = helper.findLedger(operation.operationId());
        assertNotNull(ledger);
        assertTrue(ledgerIds.add(ledger.transactionId()), "Duplicate ledger ID");
        assertEquals(helper.accountId(command.fixture()), ledger.accountId());
        assertEquals(helper.subscriberId(command.fixture()), ledger.subscriberId());
        assertEquals(command.amount(), ledger.amount());
        assertTrue(ledger.balanceBefore() >= 0 && ledger.balanceBefore() <= MAX_BALANCE);
        assertTrue(ledger.balanceAfter() >= 0 && ledger.balanceAfter() <= MAX_BALANCE);
        if (command.operation() == OperationName.CREDIT) {
            assertEquals("CREDIT_TOPUP", ledger.sourceType());
            assertEquals("CREDIT", ledger.direction());
            assertNull(ledger.subscriptionId());
            assertNull(ledger.cycleId());
            assertEquals(ledger.balanceBefore() + command.amount(), ledger.balanceAfter());
        } else {
            assertEquals("SERVICE_CONSUMPTION", ledger.sourceType());
            assertEquals("DEBIT", ledger.direction());
            assertEquals(helper.subscriptionId(command.fixture()).toString(), ledger.subscriptionId());
            assertEquals(helper.cycleId(command.fixture()).toString(), ledger.cycleId());
            assertEquals(ledger.balanceBefore() - command.amount(), ledger.balanceAfter());
        }
        assertNotNull(result.financial());
        assertEquals(ledger.transactionId(), result.financial().txnId());
        assertEquals(ledger.accountId(), result.financial().accountId());
        assertEquals(ledger.amount(), result.financial().amountVnd());
        assertEquals(ledger.balanceBefore(), result.financial().balanceBefore());
        assertEquals(ledger.balanceAfter(), result.financial().balanceAfter());
    }

    private void verifyInsufficient(MoneyCommand command, OperationResult result,
                                    Set<UUID> operationIds) throws SQLException {
        assertEquals(OperationName.DEBIT, command.operation());
        assertEquals(command.requestId(), result.requestId());
        assertEquals(command.operation(), result.operation());
        assertEquals(OperationStatus.FAILED, result.status());
        assertEquals("INSUFFICIENT_BALANCE", result.code());
        assertNull(result.financial());
        var operation = helper.findOperation(CALLER_ID, "DEBIT", command.requestId());
        assertNotNull(operation);
        assertTrue(operationIds.add(operation.operationId()), "Duplicate operation ID");
        assertEquals("FAILED", operation.status());
        assertEquals("INSUFFICIENT_BALANCE", operation.resultCode());
        assertEquals(operation.operationId().toString(), result.correlationId());
        assertEquals(1L, helper.countOperationsByRequestId(command.requestId()));
        assertNull(helper.findLedger(operation.operationId()));
    }

    private void verifyAccount(int fixture, TestDataHelper.AccountSnapshot before,
                               long delta, int successes) throws SQLException {
        var after = helper.getAccountSnapshot(helper.accountId(fixture));
        assertEquals(before.balance() + delta, after.balance());
        assertEquals(before.version() + successes, after.version());
        assertEquals(before.ledgerCount() + successes, after.ledgerCount());
        assertTrue(after.balance() >= 0 && after.balance() <= MAX_BALANCE);
    }

    private void verifyBatch(int fixture, TestDataHelper.AccountSnapshot before,
                             List<MoneyCommand> commands, List<OperationResult> results,
                             int expectedCredits, int expectedDebits, int expectedRejected) throws SQLException {
        assertEquals(commands.size(), results.size());
        Set<UUID> operationIds = new HashSet<>();
        Set<UUID> ledgerIds = new HashSet<>();
        int credits = 0, debits = 0, rejected = 0;
        long delta = 0;
        // Verify continuity of the ledger where all successful transactions have one direction.
        List<Long> balancesBefore = new ArrayList<>();
        List<Long> balancesAfter = new ArrayList<>();
        for (int i = 0; i < commands.size(); i++) {
            var command = commands.get(i);
            var result = results.get(i);
            assertEquals(fixture, command.fixture());
            if (result.status() == OperationStatus.SUCCEEDED) {
                verifySuccess(command, result, operationIds, ledgerIds);
                balancesBefore.add(result.financial().balanceBefore());
                balancesAfter.add(result.financial().balanceAfter());
                if (command.operation() == OperationName.CREDIT) {
                    credits++;
                    delta += command.amount();
                } else {
                    debits++;
                    delta -= command.amount();
                }
            } else {
                verifyInsufficient(command, result, operationIds);
                rejected++;
            }
        }
        assertEquals(expectedCredits, credits);
        assertEquals(expectedDebits, debits);
        assertEquals(expectedRejected, rejected);
        assertEquals(commands.size(), operationIds.size());
        assertEquals(credits + debits, ledgerIds.size());
        verifyAccount(fixture, before, delta, credits + debits);

        // The submission/response order is not the DB lock acquisition order.
        // For a monotonic balance, sorting reconstructs the only possible chain.
        if (credits + debits > 0 && (credits == 0 || debits == 0)) {
            var order = credits > 0 ? java.util.Comparator.<Long>naturalOrder()
                                    : java.util.Comparator.<Long>reverseOrder();
            balancesBefore.sort(order);
            balancesAfter.sort(order);
            assertEquals(before.balance(), balancesBefore.get(0).longValue());
            for (int i = 1; i < balancesBefore.size(); i++) {
                assertEquals(balancesAfter.get(i - 1), balancesBefore.get(i), "Broken ledger chain");
            }
            assertEquals(before.balance() + delta, balancesAfter.get(balancesAfter.size() - 1).longValue());
        }
    }

    @Test
    @DisplayName("CC-01: 20 concurrent credits on one account")
    void concurrentCreditSameAccount() throws Exception {
        // IT_11 has an active account but no cycle; CREDIT does not need a cycle.
        var before = initial(11, 100_000L, 0L, 0L);
        var commands = commands(11, WORKERS, 0, AMOUNT);
        verifyBatch(11, before, commands, runConcurrent(commands), 20, 0, 0);
    }

    @Test
    @DisplayName("CC-02: 20 concurrent debits on one account")
    void concurrentDebitSameAccount() throws Exception {
        var before = initial(6, 100_000L, 1L, 1L);
        var commands = commands(6, 0, WORKERS, AMOUNT);
        verifyBatch(6, before, commands, runConcurrent(commands), 0, 20, 0);
    }

    @Test
    @DisplayName("CC-03: 20 debits compete for funds sufficient for only 10")
    void concurrentDebitInsufficientBalance() throws Exception {
        var before = initial(9, 100_000L, 1L, 1L);
        var commands = commands(9, 0, WORKERS, 10_000L);
        verifyBatch(9, before, commands, runConcurrent(commands), 0, 10, 10);
    }

    @Test
    @DisplayName("CC-04: 10 credits and 10 debits on one account")
    void concurrentCreditAndDebitSameAccount() throws Exception {
        var before = initial(3, 99_000_000L, 1L, 1L);
        var commands = commands(3, 10, 10, AMOUNT);
        verifyBatch(3, before, commands, runConcurrent(commands), 10, 10, 0);
    }

    // Wait until a service worker's locking SELECT is visible in MySQL.
    // SHOW FULL PROCESSLIST normally exposes sessions of the current MySQL user
    // without PROCESS privilege. An observer connection is reserved before launch
    // so the workers cannot starve it when the Hikari pool fills up.
    private void awaitContendingSelect(Connection observer, UUID accountId) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
        while (System.nanoTime() < deadline) {
            try (var statement = observer.createStatement()) {
                statement.setQueryTimeout(2);
                try (var rs = statement.executeQuery("SHOW FULL PROCESSLIST")) {
                    while (rs.next()) {
                        String info = rs.getString("Info");
                        if (info == null) continue;
                        String normalized = info.toLowerCase(Locale.ROOT).replaceAll("\\s+", " ");
                        if (normalized.contains("service_account") && normalized.contains("for update")
                                && (normalized.contains(accountId.toString()) || normalized.contains("?"))) {
                            return;
                        }
                    }
                }
            }
            Thread.sleep(25);
        }
        fail("No competing SELECT FOR UPDATE observed while the victim held the lock. "
                + "Check SHOW FULL PROCESSLIST visibility, pool size and lock timeout.");
    }

    // Install a test-only hook after the REAL ledger INSERT, restricted to the holder
    // thread and account. All other callers execute the normal DAO method.
    private void pauseAfterLedger(UUID accountId, AtomicReference<Thread> holderThread,
                                  CountDownLatch ledgerWritten, CountDownLatch release,
                                  AtomicReference<UUID> operationId, AtomicInteger hookCalls,
                                  SQLException injectedError) throws SQLException {
        doAnswer(invocation -> {
            int rows = (Integer) invocation.callRealMethod();
            if (Thread.currentThread() != holderThread.get()) return rows;
            assertEquals(1, rows, "Real ledger INSERT must succeed before the hook");
            hookCalls.incrementAndGet();
            operationId.set(invocation.getArgument(2, UUID.class));
            ledgerWritten.countDown();
            if (!release.await(20, TimeUnit.SECONDS)) {
                throw new SQLException("Test release gate timed out", "HY000", 9001);
            }
            if (injectedError != null) throw injectedError;
            return rows;
        }).when(financialTxnDAO).insertTransaction(
                any(Connection.class), any(UUID.class), any(UUID.class), eq(accountId),
                any(UUID.class), nullable(UUID.class), nullable(UUID.class), anyString(), anyString(),
                anyLong(), anyLong(), anyLong(), any(LocalDateTime.class), anyString());
    }

    @Test
    @DisplayName("CC-05: one debit rolls back while other debits contend for the same lock")
    void concurrentDebitWithOneRollback() throws Exception {
        int fixture = 1;
        UUID accountId = helper.accountId(fixture);
        var before = initial(fixture, 100_000L, 1L, 1L);
        var victim = command(fixture, OperationName.DEBIT, AMOUNT);
        var otherCommands = commands(fixture, 0, WORKERS - 1, AMOUNT);
        var holderThread = new AtomicReference<Thread>();
        var victimOperationId = new AtomicReference<UUID>();
        var hookCalls = new AtomicInteger();
        var ledgerWritten = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        var ready = new CountDownLatch(otherCommands.size());
        var start = new CountDownLatch(1);
        // Deliberately not a retryable 1205/1213 error.
        var injectedError = new SQLException("CC-05 injected after ledger INSERT", "HY000", 9000);
        pauseAfterLedger(accountId, holderThread, ledgerWritten, release,
                victimOperationId, hookCalls, injectedError);

        ExecutorService executor = Executors.newFixedThreadPool(WORKERS);
        List<OperationResult> otherResults;
        try (Connection observer = dataSource.getConnection()) {
            Future<OperationResult> victimFuture = executor.submit(() -> {
                holderThread.set(Thread.currentThread());
                return execute(victim);
            });
            assertTrue(ledgerWritten.await(10, TimeUnit.SECONDS), "Victim did not insert its ledger");
            var otherFutures = submitTogether(executor, otherCommands, ready, start);
            assertTrue(ready.await(10, TimeUnit.SECONDS), "Competing workers not ready");
            start.countDown();
            // The victim has not committed, so this locking SELECT cannot obtain its row lock.
            awaitContendingSelect(observer, accountId);
            assertFalse(victimFuture.isDone());
            assertTrue(otherFutures.stream().noneMatch(Future::isDone),
                    "A competing debit completed before the holder released its lock");
            release.countDown();

            ExecutionException thrown = assertThrows(ExecutionException.class,
                    () -> victimFuture.get(15, TimeUnit.SECONDS));
            assertSame(injectedError, thrown.getCause());
            assertEquals(1, hookCalls.get());
            otherResults = collect(otherFutures);
        } finally {
            release.countDown();
            start.countDown();
            shutdown(executor);
        }

        assertNotNull(victimOperationId.get());
        assertEquals(0L, helper.countOperationsByRequestId(victim.requestId()));
        assertNull(helper.findOperation(CALLER_ID, "DEBIT", victim.requestId()));
        assertNull(helper.findLedger(victimOperationId.get()));
        // Only the other 19 debits may change the account: 100000 -> 81000.
        verifyBatch(fixture, before, otherCommands, otherResults, 0, 19, 0);
    }

    @Test
    @DisplayName("CC-06: independent accounts can commit without waiting for each other")
    void concurrentIndependentAccounts() throws Exception {
        // Both accounts are ACTIVE. CREDIT is independent of subscription state.
        int fixtureA = 10, fixtureB = 12;
        var beforeA = initial(fixtureA, 100_000L, 1L, 1L);
        var beforeB = initial(fixtureB, 100_000L, 1L, 1L);
        var commandA = command(fixtureA, OperationName.CREDIT, AMOUNT);
        var commandB = command(fixtureB, OperationName.CREDIT, AMOUNT);
        var holderThread = new AtomicReference<Thread>();
        var operationA = new AtomicReference<UUID>();
        var hookCalls = new AtomicInteger();
        var ledgerWritten = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        pauseAfterLedger(helper.accountId(fixtureA), holderThread, ledgerWritten, release,
                operationA, hookCalls, null);

        ExecutorService executor = Executors.newFixedThreadPool(2);
        OperationResult resultA, resultB;
        try {
            Future<OperationResult> futureA = executor.submit(() -> {
                holderThread.set(Thread.currentThread());
                return execute(commandA);
            });
            assertTrue(ledgerWritten.await(10, TimeUnit.SECONDS), "Account A did not reach the pause point");
            Future<OperationResult> futureB = executor.submit(() -> execute(commandB));
            // B must finish while A is still inside its uncommitted transaction.
            resultB = futureB.get(5, TimeUnit.SECONDS);
            assertFalse(futureA.isDone(), "A must still be paused when B commits");
            // An independent connection sees B's committed changes, but not A's uncommitted ones.
            verifyAccount(fixtureB, beforeB, AMOUNT, 1);
            assertEquals(beforeA, helper.getAccountSnapshot(helper.accountId(fixtureA)));
            assertNull(helper.findOperation(CALLER_ID, "CREDIT", commandA.requestId()));
            release.countDown();
            resultA = futureA.get(15, TimeUnit.SECONDS);
        } finally {
            release.countDown();
            shutdown(executor);
        }
        assertEquals(1, hookCalls.get());
        Set<UUID> operationIds = new HashSet<>();
        Set<UUID> ledgerIds = new HashSet<>();
        verifySuccess(commandA, resultA, operationIds, ledgerIds);
        verifySuccess(commandB, resultB, operationIds, ledgerIds);
        assertEquals(operationA.get().toString(), resultA.correlationId());
        verifyAccount(fixtureA, beforeA, AMOUNT, 1);
        verifyAccount(fixtureB, beforeB, AMOUNT, 1);
    }
}
