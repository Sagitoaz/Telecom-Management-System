package com.telecom.account.service;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.FinancialResult;
import com.telecom.account.entity.ServiceAccount;
import com.telecom.account.exception.CreditRejectedException;
import com.telecom.account.exception.RetryableCreditException;
import com.telecom.account.model.TxnDirection;
import com.telecom.account.model.TxnSourceType;
import com.telecom.account.repository.FinancialTransactionDAO;
import com.telecom.account.repository.ServiceAccountDAO;
import com.telecom.common.database.DatabaseClock;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.model.OperationName;
import com.telecom.operations.model.OperationStatus;
import com.telecom.operations.model.RequestKey;
import com.telecom.operations.repository.OperationRequestDAO;
import com.telecom.operations.service.OperationClaimService;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.Map;
import java.util.UUID;

@Service
public class MoneyService {

    private final DatabaseClock databaseClock;

    private final ServiceAccountDAO accountDAO;
    private final FinancialTransactionDAO financialTxnDAO;
    private final OperationRequestDAO operationRequestDAO;

    private final MoneyCore moneyCore;
    private final DataSource dataSource;
    private final OperationClaimService operationClaimService;

    public MoneyService(
            DatabaseClock databaseClock,
            ServiceAccountDAO accountDAO,
            FinancialTransactionDAO financialTxnDAO,
            OperationRequestDAO operationRequestDAO,
            MoneyCore moneyCore,
            DataSource dataSource,
            OperationClaimService operationClaimService
        ) {
        this.databaseClock = databaseClock;

        this.accountDAO = accountDAO;
        this.financialTxnDAO = financialTxnDAO;
        this.operationRequestDAO = operationRequestDAO;

        this.moneyCore = moneyCore;
        this.dataSource = dataSource;

        this.operationClaimService = operationClaimService;
    }

    public OperationResult creditMoney(
            UUID accountId,
            CreditRequest request,
            String callerId
    ) throws SQLException {

        final int maxAttempts = 3;
        int attempt = 0;

        while (true) {

            attempt++;

            try {
                return creditOnce(accountId, request, callerId);

            } catch (RetryableCreditException e) {

                if (e.getSuppressed().length > 0) {
                    throw e;
                }

                if (attempt >= maxAttempts) {
                    throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "Credit failed after 3 attempts", e);
                }

                try {
                    Thread.sleep(100L * attempt);

                } catch (InterruptedException interrupt) {
                    Thread.currentThread().interrupt();

                    throw new IllegalStateException("Credit interrupted", interrupt);
                }
            }
        }
    }

    private OperationResult creditOnce(
            UUID accountId,
            CreditRequest request,
            String callerId
    ) throws SQLException {

        RequestKey key = new RequestKey(
                callerId,
                OperationName.CREDIT,
                request.requestId()
        );

        Map<String, Object> payload = Map.of(
                "accountId", accountId.toString(),
                "subscriberId", request.subscriberId().toString(),
                "amountVnd", request.amountVnd()
        );

        try (Connection connection = dataSource.getConnection()) {

            connection.setAutoCommit(false);

            boolean commitStarted = false;

            try {

                UUID operationId = operationClaimService.claimSync(connection, key, payload);

                OperationResult result = executeCredit(
                        connection,
                        operationId,
                        accountId,
                        request
                );

                commitStarted = true;

                connection.commit();

                return result;

            } catch (SQLException | RuntimeException e) {

                try {
                    connection.rollback();

                } catch (SQLException rollbackError) {
                    e.addSuppressed(rollbackError);

                    throw new IllegalStateException("Credit rollback failed, cannot safely retry", e);
                }

                if (!commitStarted && e instanceof SQLException sqlError) {

                    int errorCode = sqlError.getErrorCode();

                    if (errorCode == 1213 || errorCode == 1205) {
                        throw new RetryableCreditException(sqlError);
                    }
                }

                throw e;
            }
        }
    }

    private OperationResult failCredit(
            Connection connection,
            CreditRequest request,
            UUID operationId,
            String code,
            String message
    ) throws SQLException {

        OperationResult result = new OperationResult(
                request.requestId(),
                OperationName.CREDIT,
                operationId.toString(),
                OperationStatus.FAILED,
                code,
                message,
                OffsetDateTime.now(ZoneOffset.UTC),
                null,
                null,
                null,
                null,
                null
        );

        int rows = operationRequestDAO.completeOperation(
                connection,
                operationId,
                result
        );

        if (rows != 1) {
            throw new IllegalStateException("Complete failed operation failed");
        }

        return result;
    }

    private OperationResult executeCredit(
            Connection connection,
            UUID operationId,
            UUID accountId,
            CreditRequest request
    ) throws SQLException {
        ServiceAccount account = accountDAO.findByIdForUpdate(connection, accountId);

        // Check account
        if (account == null) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    "ACCOUNT_NOT_FOUND",
                    "Account not found"
            );
        }
        if (!account.getSubscriberId().equals(request.subscriberId())) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    "SUBSCRIBER_MISMATCH",
                    "Account does not belong to subscriber"
            );
        }

        if (!"ACTIVE".equals(account.getStatus())) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    "ACCOUNT_NOT_ACTIVE",
                    "Account is not active"
            );
        }

        LocalDateTime eligibilityCheckedAt = databaseClock.now(connection);

        if (account.getExpiresAt() != null && !account.getExpiresAt().isAfter(eligibilityCheckedAt)) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    "ACCOUNT_EXPIRED",
                    "Account has expired"
            );
        }

        long oldBalance = account.getBalanceVnd();
        long newBalance = 0;
        try {
            newBalance = moneyCore.calculateCredit(oldBalance, request.amountVnd());
        } catch (CreditRejectedException e) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    e.getCode(),
                    e.getMessage()
            );
        } catch (ArithmeticException e) {
            return failCredit(
                    connection,
                    request,
                    operationId,
                    "BALANCE_LIMIT_EXCEEDED",
                    "Balance limit exceeded"
            );
        }

        int update = accountDAO.updateBalance(
                connection,
                account.getId(),
                account.getVersion(),
                newBalance
        );

        if (update != 1) {
            throw new IllegalArgumentException("Update account balance failed");
        }

        //Insert financial transaction
        UUID txnId = UUID.randomUUID();

        int insertedRows = financialTxnDAO.insertTransaction(
                connection,
                txnId,
                operationId,
                account.getId(),
                account.getSubscriberId(),
                null,
                null,
                TxnSourceType.CREDIT_TOPUP.name(),
                TxnDirection.CREDIT.name(),
                request.amountVnd(),
                oldBalance,
                newBalance,
                eligibilityCheckedAt,
                "CREDIT:" + operationId
        );

        if (insertedRows != 1) {
            throw new IllegalStateException("Insert financial transaction failed");
        }

        FinancialResult financialResult = new FinancialResult(
                txnId,
                account.getId(),
                request.amountVnd(),
                oldBalance,
                newBalance
        );

        OperationResult result = new OperationResult(
                request.requestId(),
                OperationName.CREDIT,
                operationId.toString(),
                OperationStatus.SUCCEEDED,
                "CREDIT_SUCCESS",
                "Credit completed successfully",
                OffsetDateTime.now(ZoneOffset.UTC),
                financialResult,
                null,   // subscription
                null,   // cancelAcceptedAt
                null,   // cancelEffectedAt
                null    // receiptCheckedAt
        );

        int completedRows = operationRequestDAO.completeOperation(
                connection,
                operationId,
                result
        );

        if (completedRows != 1) {
            throw new IllegalStateException("Complete operation failed");
        }

        return result;
    }
}
