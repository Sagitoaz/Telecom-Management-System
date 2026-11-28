package com.telecom.operations.service;

import com.telecom.account.service.MoneyService;
import com.telecom.operations.repository.OperationRequestDAO;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.UUID;

@Service
public class CreditRecoveryWorker {
    private final DataSource dataSource;
    private final OperationRequestDAO operationRequestDAO;
    private final MoneyService moneyService;

    private final String workerId = UUID.randomUUID().toString();

    public CreditRecoveryWorker(
            DataSource dataSource,
            OperationRequestDAO operationRequestDAO,
            MoneyService moneyService
    ) {
        this.dataSource = dataSource;
        this.operationRequestDAO = operationRequestDAO;
        this.moneyService = moneyService;
    }

    public void recover(UUID operationId) throws SQLException {
        Long fence = acquiredLease(operationId);

        if (fence == null) {
            return;
        }

        moneyService.recoverCredit(
                operationId,
                workerId,
                fence
        );
    }

    private Long acquiredLease(UUID operationID) throws SQLException {
        try (Connection connection = dataSource.getConnection()) {
            connection.setAutoCommit(false);

            try {
                Long fence = operationRequestDAO.tryAcquireRecoveyLease(
                        connection,
                        operationID,
                        workerId
                );

                connection.commit();

                return fence;
            } catch (SQLException | RuntimeException e) {
                try {
                    connection.rollback();
                } catch (SQLException rollbackError) {
                    e.addSuppressed(rollbackError);
                }
                throw e;
            }
        }
    }
}
