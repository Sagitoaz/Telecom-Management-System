package com.telecom.account.integration;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.model.OperationStatus;
import com.telecom.operations.model.OperationName;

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
class CreditIT {

    @Autowired
    private MoneyService moneyService;

    @Autowired
    private DataSource dataSource;

    private TestDataHelper helper;

    private static final String CALLER_ID = "IT-CREDIT";

    @BeforeEach
    void setUp() {
        helper = new TestDataHelper(dataSource);
    }

    @Test
    void creditSuccess() throws SQLException {

        // Arrange
        UUID accountId = helper.accountId(1);
        UUID subscriberId = helper.subscriberId(1);

        String requestId = UUID.randomUUID().toString();

        long amount = 20_000L;

        var before = helper.getAccountSnapshot(accountId);

        CreditRequest request = new CreditRequest(
                requestId,
                subscriberId,
                amount
        );

        // Act
        OperationResult result = moneyService.creditMoney(
                accountId,
                request,
                CALLER_ID
        );

        // Assert response
        assertEquals(OperationStatus.SUCCEEDED, result.status());
        assertEquals(OperationName.CREDIT, result.operation());
        assertEquals("CREDIT_SUCCESS", result.code());
        assertEquals(requestId, result.requestId());

        // Assert account
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before.balance() + amount, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());

        // Assert operation
        var operation = helper.findOperation(
                CALLER_ID,
                "CREDIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("SUCCEEDED", operation.status());
        assertEquals("CREDIT_SUCCESS", operation.resultCode());
        assertEquals(
                operation.operationId().toString(),
                result.correlationId()
        );

        // Assert financial transaction
        var ledger = helper.findLedger(operation.operationId());

        assertNotNull(ledger);
        assertEquals(accountId, ledger.accountId());
        assertEquals(subscriberId, ledger.subscriberId());
        assertEquals("CREDIT_TOPUP", ledger.sourceType());
        assertEquals("CREDIT", ledger.direction());

        assertEquals(amount, ledger.amount());
        assertEquals(before.balance(), ledger.balanceBefore());
        assertEquals(after.balance(), ledger.balanceAfter());

        assertNull(ledger.subscriptionId());
        assertNull(ledger.cycleId());

        // Assert financial response
        assertNotNull(result.financial());

        assertEquals(
                ledger.transactionId(),
                result.financial().txnId()
        );

        assertEquals(accountId, result.financial().accountId());
        assertEquals(amount, result.financial().amountVnd());
        assertEquals(before.balance(), result.financial().balanceBefore());
        assertEquals(after.balance(), result.financial().balanceAfter());
    }

    private void assertCreditFailure(
            UUID accountId,
            UUID subscriberId,
            long amount,
            String expectedCode
    ) throws SQLException {

        String requestId = UUID.randomUUID().toString();

        var before = helper.getAccountSnapshot(accountId);

        CreditRequest request = new CreditRequest(
                requestId,
                subscriberId,
                amount
        );

        OperationResult result = moneyService.creditMoney(
                accountId,
                request,
                CALLER_ID
        );

        // Assert response
        assertEquals(OperationStatus.FAILED, result.status());
        assertEquals(OperationName.CREDIT, result.operation());
        assertEquals(expectedCode, result.code());
        assertEquals(requestId, result.requestId());
        assertNull(result.financial());

        // Assert account unchanged
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before, after);

        // Assert operation
        var operation = helper.findOperation(
                CALLER_ID,
                "CREDIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("FAILED", operation.status());
        assertEquals(expectedCode, operation.resultCode());

        // Assert no financial transaction
        assertNull(helper.findLedger(operation.operationId()));
    }

    @Test
    void creditExceedsBalanceLimit() throws SQLException {

        assertCreditFailure(
                helper.accountId(3),
                helper.subscriberId(3),
                2_000_000L,
                "BALANCE_LIMIT_EXCEEDED"
        );
    }

    @Test
    void creditAccountNotActive() throws SQLException {

        assertCreditFailure(
                helper.accountId(4),
                helper.subscriberId(4),
                10_000L,
                "ACCOUNT_NOT_ACTIVE"
        );
    }

    @Test
    void creditAccountExpired() throws SQLException {

        assertCreditFailure(
                helper.accountId(5),
                helper.subscriberId(5),
                10_000L,
                "ACCOUNT_EXPIRED"
        );
    }

    @Test
    void creditSubscriberMismatch() throws SQLException {

        assertCreditFailure(
                helper.accountId(1),
                helper.subscriberId(6),
                10_000L,
                "SUBSCRIBER_MISMATCH"
        );
    }

    @Test
    void creditExceedsAmountLimit() throws SQLException {

        assertCreditFailure(
                helper.accountId(1),
                helper.subscriberId(1),
                10_000_001L,
                "CREDIT_REJECT"
        );
    }

    @Test
    void creditAccountNotFound() throws SQLException {

        UUID accountId = UUID.randomUUID();
        UUID subscriberId = helper.subscriberId(1);

        String requestId = UUID.randomUUID().toString();

        CreditRequest request = new CreditRequest(
                requestId,
                subscriberId,
                10_000L
        );

        OperationResult result = moneyService.creditMoney(
                accountId,
                request,
                CALLER_ID
        );

        assertEquals(OperationStatus.FAILED, result.status());
        assertEquals("ACCOUNT_NOT_FOUND", result.code());
        assertNull(result.financial());

        var operation = helper.findOperation(
                CALLER_ID,
                "CREDIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("FAILED", operation.status());
        assertEquals("ACCOUNT_NOT_FOUND", operation.resultCode());

        assertNull(helper.findLedger(operation.operationId()));
    }


}