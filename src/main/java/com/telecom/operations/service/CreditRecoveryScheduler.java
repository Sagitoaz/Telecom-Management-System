package com.telecom.operations.service;

import com.telecom.account.queue.MoneyQueue;
import com.telecom.operations.repository.OperationRequestDAO;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.List;
import java.util.UUID;

@Service
public class CreditRecoveryScheduler {
    private static final Logger log = LoggerFactory.getLogger(CreditRecoveryScheduler.class);

    private static final int BATCH_SIZE = 50;

    private final DataSource dataSource;
    private final OperationRequestDAO operationRequestDAO;
    private final MoneyQueue moneyQueue;

    public CreditRecoveryScheduler(
            DataSource dataSource,
            OperationRequestDAO operationRequestDAO,
            MoneyQueue moneyQueue
    ) {
        this.dataSource = dataSource;
        this.operationRequestDAO = operationRequestDAO;
        this.moneyQueue = moneyQueue;
    }

    @Scheduled(fixedDelay = 5000)
    public void recoverCredit() {
        handleExhaustedCredits();

        List<UUID> operationIds;

        try (Connection connection = dataSource.getConnection()) {

            operationIds = operationRequestDAO.findRecoverableCredits(
                    connection,
                    BATCH_SIZE
            );

        } catch (SQLException | RuntimeException e) {
            log.error("Failed to find recoverable credits", e);
            return;
        }

        for (UUID operationId : operationIds) {
            boolean accepted = moneyQueue.offer(operationId);

            if (!accepted) {
                log.warn("Money queue is full");
                break;
            }
        }
    }

    private void handleExhaustedCredits() {

        try (Connection connection = dataSource.getConnection()) {

            connection.setAutoCommit(false);

            try {

                int rows = operationRequestDAO.markExhaustedCredits(connection, BATCH_SIZE);

                connection.commit();

                if (rows > 0) {
                    log.error("{} credit operations require manual review", rows);
                }

            } catch (SQLException | RuntimeException e) {

                try {
                    connection.rollback();
                } catch (SQLException rollbackError) {
                    e.addSuppressed(rollbackError);
                }

                throw e;
            }

        } catch (SQLException | RuntimeException e) {
            log.error("Failed to mark exhausted credits", e);
        }
    }

}
