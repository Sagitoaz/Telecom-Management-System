package com.telecom.account.service;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.FinancialResult;
import com.telecom.account.entity.ServiceAccount;
import com.telecom.account.model.CreditRecoveryPayload;
import com.telecom.account.model.TxnDirection;
import com.telecom.account.model.TxnSourceType;
import com.telecom.account.repository.FinancialTransactionDAO;
import com.telecom.account.repository.ServiceAccountDAO;
import com.telecom.operations.dto.OperationResult;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.*;
import com.telecom.operations.repository.OperationRequestDAO;
import com.telecom.operations.service.OperationClaimService;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;
import tools.jackson.databind.ObjectMapper;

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

    private final ServiceAccountDAO accountDAO;
    private final MoneyCore moneyCore;
    private final DataSource dataSource;
    private final FinancialTransactionDAO financialTxnDAO;
    private final OperationRequestDAO operationRequestDAO;
    private final OperationClaimService operationClaimService;
    private final ObjectMapper mapper;

    public MoneyService(
            ServiceAccountDAO accountDAO,
            MoneyCore moneyCore,
            DataSource dataSource,
            FinancialTransactionDAO financialTxnDAO,
            OperationRequestDAO operationRequestDAO,
            OperationClaimService operationClaimService,
            ObjectMapper mapper
        ) {
        this.accountDAO = accountDAO;
        this.moneyCore = moneyCore;
        this.dataSource = dataSource;
        this.financialTxnDAO = financialTxnDAO;
        this.operationRequestDAO = operationRequestDAO;
        this.operationClaimService = operationClaimService;
        this.mapper = mapper;
    }

    public OperationResult creditMoney(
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

        Claim claim = operationClaimService.claim(key, payload);

        // Check request status
        if (claim.outcome() == ClaimOutcome.REPLAY) {
            return claim.existingResult();
        }
        if (claim.outcome() == ClaimOutcome.PROCESSING) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Operation is still processing");
        }

        return processCreditWithRety(
                claim.operationRequestId(),
                accountId,
                request,
                null,
                0L
        );
    }

    private OperationResult processCreditOnce(
            UUID operationId,
            UUID accountId,
            CreditRequest request,
            String workerId,
            Long fence
    ) throws SQLException {
        try (Connection connection = dataSource.getConnection()) {

            connection.setAutoCommit(false);

            try {
                OperationStatus operationStatus = operationRequestDAO.findStatusByIdForUpdate(connection, operationId);

                if (operationStatus == OperationStatus.SUCCEEDED || operationStatus == OperationStatus.FAILED) {
                    OperationResult existingResult = operationRequestDAO.findCompletedResult(connection, operationId);
                    connection.commit();
                    return existingResult;
                }

                if (operationStatus != OperationStatus.PROCESSING) {
                    throw new IllegalStateException("Operation is not in PROCESSING status");
                }

                boolean hasRight = operationRequestDAO.hasExecutionRight(
                        connection,
                        operationId,
                        workerId,
                        fence
                );

                if (!hasRight) {
                    if (workerId == null) {
                        throw new ResponseStatusException(HttpStatus.CONFLICT, "Operation is being recovered");
                    }

                    throw new IllegalStateException("Worker has lost execution right");
                }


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
                if (!account.getStatus().equals("ACTIVE")) {
                    return failCredit(
                            connection,
                            request,
                            operationId,
                            "ACCOUNT_NOT_ACTIVE",
                            "Account is not active"
                    );
                }

                long oldBalance = account.getBalanceVnd();
                long newBalance = 0;
                try {
                    newBalance = moneyCore.calculateCredit(oldBalance, request.amountVnd());
                } catch (IllegalArgumentException e) {
                    if (e.getMessage().equals("Invalid balance")) {
                        throw e;
                    }

                    return failCredit(
                            connection,
                            request,
                            operationId,
                            "CREDIT_REJECTED",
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

                LocalDateTime eligibilityCheckedAt = LocalDateTime.now(ZoneOffset.UTC);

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

                connection.commit();

                return result;

            } catch (SQLException | RuntimeException e) {
                try {
                    connection.rollback();
                } catch (SQLException rollbackError) {
                    e.addSuppressed(rollbackError);

                    throw new IllegalStateException("Rollback failed, cant safely retry", e);
                }
                throw e;
            }
        }
    }

    private OperationResult processCreditWithRety(
            UUID operationId,
            UUID accountId,
            CreditRequest request,
            String workerId,
            Long fence
    ) throws SQLException {
        final int maxAttempts = 3;
        int attempt = 0;

        while (true) {
            attempt++;
            try {
                return processCreditOnce(
                        operationId,
                        accountId,
                        request,
                        workerId,
                        fence
                );
            } catch (SQLException e) {
                int error = e.getErrorCode();
                boolean retry = (error == 1213 || error == 1205);

                if (!retry || attempt >= maxAttempts) {
                    throw e;
                }

                try {
                    Thread.sleep(100L * attempt);
                } catch (InterruptedException interrupt) {
                    Thread.currentThread().interrupt();

                    throw new IllegalStateException("Credit interrupt", interrupt);
                }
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
                null, // financial
                null, // subscription
                null, // cancelAcceptedAt
                null, // cancelEffectedAt
                null  // receiptCheckedAt
        );

        int rows = operationRequestDAO.completeOperation(
                connection,
                operationId,
                result
        );

        if (rows != 1) {
            throw new IllegalStateException(
                    "Complete failed operation failed"
            );
        }

        connection.commit();

        return result;
    }

    public void recoverCredit(
            UUID operationId,
            String workerId,
            Long fence
    ) throws SQLException {
        OperationRecoveryData data;

        try (Connection connection = dataSource.getConnection()) {
            data = operationRequestDAO.findCreditRecoveryData(
                    connection,
                    operationId
            );

            if (data == null) {
                return;
            }

            CreditRecoveryPayload payload = mapper.readValue(
                    data.canonicalPayload(),
                    CreditRecoveryPayload.class
            );

            if (payload == null
                    || payload.accountId() == null
                    || payload.subscriberId() == null
                    || payload.amountVnd() == null
                    || data.requestId() == null
                    || data.requestId().isBlank()
            ) {
                throw new IllegalStateException("Invalid credit recovery data");
            }

            CreditRequest request = new CreditRequest(
                    data.requestId(),
                    payload.subscriberId(),
                    payload.amountVnd()
            );

            processCreditWithRety(
                    operationId,
                    payload.accountId(),
                    request,
                    workerId,
                    fence
            );
        }
    }
}
