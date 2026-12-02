package com.telecom.account.integration;

import com.telecom.account.dto.DebitRequest;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.model.OperationStatus;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;

import javax.sql.DataSource;
import java.sql.SQLException;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
@ActiveProfiles("home")
class DebitIT {

    @Autowired
    private MoneyService moneyService;

    @Autowired
    private DataSource dataSource;

    private TestDataHelper helper;

    private static final String CALLER_ID = "IT-DEBIT";

    @BeforeEach
    void setUp() throws SQLException {

        try (var connection = dataSource.getConnection()) {
            assertEquals("telecom_dev", connection.getCatalog());
        }

        helper = new TestDataHelper(dataSource);
    }

    private void assertDebitSuccess(
            int fixture,
            long amount,
            long expectedBalanceBefore
    ) throws SQLException {

        UUID accountId = helper.accountId(fixture);
        UUID subscriberId = helper.subscriberId(fixture);
        UUID subscriptionId = helper.subscriptionId(fixture);
        UUID cycleId = helper.cycleId(fixture);

        String requestId = UUID.randomUUID().toString();

        var before = helper.getAccountSnapshot(accountId);

        assertEquals(expectedBalanceBefore, before.balance());

        DebitRequest request = new DebitRequest(
                requestId,
                subscriberId,
                subscriptionId,
                amount
        );

        // Act
        OperationResult result = moneyService.debitMoney(
                accountId,
                request,
                CALLER_ID
        );

        // Assert response
        assertEquals(OperationStatus.SUCCEEDED, result.status());
        assertEquals(OperationName.DEBIT, result.operation());
        assertEquals("DEBIT_SUCCESS", result.code());
        assertEquals(requestId, result.requestId());

        // Assert account
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before.balance() - amount, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());

        // Assert operation
        var operation = helper.findOperation(
                CALLER_ID,
                "DEBIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("SUCCEEDED", operation.status());
        assertEquals("DEBIT_SUCCESS", operation.resultCode());

        assertEquals(
                operation.operationId().toString(),
                result.correlationId()
        );

        // Assert financial transaction
        var ledger = helper.findLedger(operation.operationId());

        assertNotNull(ledger);

        assertEquals(accountId, ledger.accountId());
        assertEquals(subscriberId, ledger.subscriberId());

        assertEquals(
                subscriptionId.toString(),
                ledger.subscriptionId()
        );

        assertEquals(
                cycleId.toString(),
                ledger.cycleId()
        );

        assertEquals("SERVICE_CONSUMPTION", ledger.sourceType());
        assertEquals("DEBIT", ledger.direction());

        assertEquals(amount, ledger.amount());
        assertEquals(before.balance(), ledger.balanceBefore());
        assertEquals(after.balance(), ledger.balanceAfter());

        // Assert financial response
        assertNotNull(result.financial());

        assertEquals(
                ledger.transactionId(),
                result.financial().txnId()
        );

        assertEquals(accountId, result.financial().accountId());
        assertEquals(amount, result.financial().amountVnd());

        assertEquals(
                before.balance(),
                result.financial().balanceBefore()
        );

        assertEquals(
                after.balance(),
                result.financial().balanceAfter()
        );
    }

    @Test
    void debitSuccess() throws SQLException {

        assertDebitSuccess(
                1,
                30_000L,
                100_000L
        );
    }

    @Test
    void debitEntireBalance() throws SQLException {

        assertDebitSuccess(
                6,
                100_000L,
                100_000L
        );
    }

    @Test
    void debitPendingCancelBeforeEffectiveTime()
            throws SQLException {

        assertDebitSuccess(
                9,
                10_000L,
                100_000L
        );
    }

    private void assertDebitFailure(
            UUID accountId,
            UUID subscriberId,
            UUID subscriptionId,
            long amount,
            String expectedCode
    ) throws SQLException {

        String requestId = UUID.randomUUID().toString();

        var before = helper.getAccountSnapshot(accountId);

        DebitRequest request = new DebitRequest(
                requestId,
                subscriberId,
                subscriptionId,
                amount
        );

        // Act
        OperationResult result = moneyService.debitMoney(
                accountId,
                request,
                CALLER_ID
        );

        // Assert response
        assertEquals(OperationStatus.FAILED, result.status());
        assertEquals(OperationName.DEBIT, result.operation());
        assertEquals(expectedCode, result.code());
        assertEquals(requestId, result.requestId());

        assertNull(result.financial());

        // Assert account unchanged
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before, after);

        // Assert operation
        var operation = helper.findOperation(
                CALLER_ID,
                "DEBIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("FAILED", operation.status());
        assertEquals(expectedCode, operation.resultCode());

        assertEquals(
                operation.operationId().toString(),
                result.correlationId()
        );

        // Assert no financial transaction
        assertNull(helper.findLedger(operation.operationId()));
    }

    private void assertDebitFailure(
            int fixture,
            long amount,
            String expectedCode
    ) throws SQLException {

        assertDebitFailure(
                helper.accountId(fixture),
                helper.subscriberId(fixture),
                helper.subscriptionId(fixture),
                amount,
                expectedCode
        );
    }

    @Test
    void debitInsufficientBalance() throws SQLException {

        assertDebitFailure(
                2,
                10_000L,
                "INSUFFICIENT_BALANCE"
        );
    }

    @Test
    void debitAccountNotActive() throws SQLException {

        assertDebitFailure(
                4,
                10_000L,
                "ACCOUNT_NOT_ACTIVE"
        );
    }

    @Test
    void debitAccountExpired() throws SQLException {

        assertDebitFailure(
                5,
                10_000L,
                "ACCOUNT_EXPIRED"
        );
    }

    @Test
    void debitSubscriberMismatch() throws SQLException {

        assertDebitFailure(
                helper.accountId(1),
                helper.subscriberId(6),
                helper.subscriptionId(1),
                10_000L,
                "SUBSCRIBER_MISMATCH"
        );
    }

    @Test
    void debitSubscriptionMismatch() throws SQLException {

        assertDebitFailure(
                helper.accountId(1),
                helper.subscriberId(1),
                helper.subscriptionId(6),
                10_000L,
                "SUBSCRIPTION_MISMATCH"
        );
    }

    @Test
    void debitSubscriptionNotFound() throws SQLException {

        assertDebitFailure(
                helper.accountId(1),
                helper.subscriberId(1),
                UUID.randomUUID(),
                10_000L,
                "SUBSCRIPTION_NOT_FOUND"
        );
    }

    @Test
    void debitSubscriptionNotActive() throws SQLException {

        assertDebitFailure(
                7,
                10_000L,
                "SUBSCRIPTION_NOT_ACTIVE"
        );
    }

    @Test
    void debitSubscriptionCoverageExpired()
            throws SQLException {

        assertDebitFailure(
                8,
                10_000L,
                "SUBSCRIPTION_EXPIRED"
        );
    }

    @Test
    void debitPendingCancelAfterEffectiveTime()
            throws SQLException {

        assertDebitFailure(
                10,
                10_000L,
                "SUBSCRIPTION_CANCELLED"
        );
    }

    @Test
    void debitNoActiveCycle() throws SQLException {

        assertDebitFailure(
                11,
                10_000L,
                "NO_ACTIVE_CYCLE"
        );
    }

    @Test
    void debitCancelledSubscription() throws SQLException {

        assertDebitFailure(
                12,
                10_000L,
                "SUBSCRIPTION_NOT_ACTIVE"
        );
    }

    @Test
    void debitAccountNotFound() throws SQLException {

        UUID accountId = UUID.randomUUID();

        String requestId = UUID.randomUUID().toString();

        DebitRequest request = new DebitRequest(
                requestId,
                helper.subscriberId(1),
                helper.subscriptionId(1),
                10_000L
        );

        OperationResult result = moneyService.debitMoney(
                accountId,
                request,
                CALLER_ID
        );

        assertEquals(OperationStatus.FAILED, result.status());
        assertEquals(OperationName.DEBIT, result.operation());
        assertEquals("ACCOUNT_NOT_FOUND", result.code());
        assertEquals(requestId, result.requestId());

        assertNull(result.financial());

        var operation = helper.findOperation(
                CALLER_ID,
                "DEBIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("FAILED", operation.status());

        assertEquals(
                "ACCOUNT_NOT_FOUND",
                operation.resultCode()
        );

        assertNull(helper.findLedger(operation.operationId()));
    }
}