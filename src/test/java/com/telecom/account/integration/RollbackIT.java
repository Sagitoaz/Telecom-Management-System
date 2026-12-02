package com.telecom.account.integration;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.DebitRequest;
import com.telecom.account.repository.ServiceAccountDAO;
import com.telecom.account.repository.FinancialTransactionDAO;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.repository.OperationRequestDAO;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.model.OperationStatus;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.EnumSource;

import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

import org.mockito.stubbing.Answer;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

import static org.mockito.Mockito.*;
import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
@ActiveProfiles("home")
class RollbackIT {

    @Autowired
    private MoneyService moneyService;

    @Autowired
    private DataSource dataSource;

    @MockitoSpyBean
    private ServiceAccountDAO accountDAO;

    @MockitoSpyBean
    private FinancialTransactionDAO financialTxnDAO;

    @MockitoSpyBean
    private OperationRequestDAO operationRequestDAO;

    private TestDataHelper helper;

    private static final String CALLER_ID = "IT-ROLLBACK";

    @BeforeEach
    void setUp() throws SQLException {

        try (var connection = dataSource.getConnection()) {
            assertEquals(
                    "telecom_dev",
                    connection.getCatalog()
            );
        }

        helper = new TestDataHelper(dataSource);
    }

    private enum FailurePoint {

        AFTER_BALANCE_UPDATE,

        AFTER_LEDGER_INSERT,

        AFTER_OPERATION_COMPLETE
    }

    private void injectFailure(
            FailurePoint point,
            UUID accountId,
            String requestId,
            Answer<Integer> failureAnswer
    ) throws SQLException {

        switch (point) {

            case AFTER_BALANCE_UPDATE ->

                    doAnswer(failureAnswer)
                            .when(accountDAO)
                            .updateBalance(
                                    any(Connection.class),
                                    eq(accountId),
                                    anyLong(),
                                    anyLong()
                            );

            case AFTER_LEDGER_INSERT ->

                    doAnswer(failureAnswer)
                            .when(financialTxnDAO)
                            .insertTransaction(
                                    any(Connection.class),
                                    any(UUID.class),
                                    any(UUID.class),
                                    eq(accountId),
                                    any(UUID.class),
                                    nullable(UUID.class),
                                    nullable(UUID.class),
                                    anyString(),
                                    anyString(),
                                    anyLong(),
                                    anyLong(),
                                    anyLong(),
                                    any(LocalDateTime.class),
                                    anyString()
                            );

            case AFTER_OPERATION_COMPLETE ->

                    doAnswer(failureAnswer)
                            .when(operationRequestDAO)
                            .completeOperation(
                                    any(Connection.class),
                                    any(UUID.class),
                                    argThat(result ->
                                            result != null
                                                    && requestId.equals(
                                                    result.requestId()
                                            )
                                                    && result.status()
                                                    == OperationStatus.SUCCEEDED
                                    )
                            );
        }
    }

    private void assertRollback(
            OperationName operation,
            FailurePoint point
    ) throws SQLException {

        // Arrange
        UUID accountId = helper.accountId(1);
        UUID subscriberId = helper.subscriberId(1);
        UUID subscriptionId = helper.subscriptionId(1);

        String requestId = UUID.randomUUID().toString();

        long amount = 30_000L;

        var before = helper.getAccountSnapshot(accountId);

        assertEquals(100_000L, before.balance());
        assertEquals(1L, before.version());
        assertEquals(1L, before.ledgerCount());

        assertEquals(
                0L,
                helper.countOperationsByRequestId(requestId)
        );

        // Track fault injection
        AtomicInteger writeCalls = new AtomicInteger(0);

        AtomicInteger affectedRows = new AtomicInteger(-1);

        AtomicReference<UUID> operationId =
                new AtomicReference<>();

        // Create artificial technical error
        SQLException injectedError = new SQLException(
                "Injected failure: " + point,
                "HY000",
                9000
        );

        Answer<Integer> failureAnswer = invocation -> {

            // Execute REAL SQL
            int rows = (Integer) invocation.callRealMethod();

            affectedRows.set(rows);

            writeCalls.incrementAndGet();

            // Capture operation ID where available
            if (point == FailurePoint.AFTER_LEDGER_INSERT) {

                operationId.set(
                        invocation.getArgument(2, UUID.class)
                );

            } else if (
                    point == FailurePoint.AFTER_OPERATION_COMPLETE
            ) {

                operationId.set(
                        invocation.getArgument(1, UUID.class)
                );
            }

            // Throw error AFTER executing SQL
            throw injectedError;
        };

        injectFailure(
                point,
                accountId,
                requestId,
                failureAnswer
        );

        // Act
        SQLException thrown = assertThrows(
                SQLException.class,
                () -> {

                    switch (operation) {

                        case CREDIT -> {

                            CreditRequest request =
                                    new CreditRequest(
                                            requestId,
                                            subscriberId,
                                            amount
                                    );

                            moneyService.creditMoney(
                                    accountId,
                                    request,
                                    CALLER_ID
                            );
                        }

                        case DEBIT -> {

                            DebitRequest request =
                                    new DebitRequest(
                                            requestId,
                                            subscriberId,
                                            subscriptionId,
                                            amount
                                    );

                            moneyService.debitMoney(
                                    accountId,
                                    request,
                                    CALLER_ID
                            );
                        }

                        default -> throw new IllegalArgumentException(
                                "Unsupported operation: " + operation
                        );
                    }
                }
        );

        // Assert correct injected error
        assertSame(injectedError, thrown);

        // Assert SQL actually executed
        assertEquals(1, writeCalls.get());
        assertEquals(1, affectedRows.get());

        // Assert account rollback
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before, after);

        // Assert operation rollback
        assertNull(
                helper.findOperation(
                        CALLER_ID,
                        operation.name(),
                        requestId
                )
        );

        assertEquals(
                0L,
                helper.countOperationsByRequestId(requestId)
        );

        // Assert ledger rollback
        if (point != FailurePoint.AFTER_BALANCE_UPDATE) {

            assertNotNull(operationId.get());

            assertNull(
                    helper.findLedger(operationId.get())
            );
        }
    }

    @ParameterizedTest
    @EnumSource(
            value = OperationName.class,
            names = {"CREDIT", "DEBIT"}
    )
    void rollbackAfterBalanceUpdate(
            OperationName operation
    ) throws SQLException {

        assertRollback(
                operation,
                FailurePoint.AFTER_BALANCE_UPDATE
        );
    }

    @ParameterizedTest
    @EnumSource(
            value = OperationName.class,
            names = {"CREDIT", "DEBIT"}
    )
    void rollbackAfterLedgerInsert(
            OperationName operation
    ) throws SQLException {

        assertRollback(
                operation,
                FailurePoint.AFTER_LEDGER_INSERT
        );
    }

    @ParameterizedTest
    @EnumSource(
            value = OperationName.class,
            names = {"CREDIT", "DEBIT"}
    )
    void rollbackAfterOperationComplete(
            OperationName operation
    ) throws SQLException {

        assertRollback(
                operation,
                FailurePoint.AFTER_OPERATION_COMPLETE
        );
    }


}