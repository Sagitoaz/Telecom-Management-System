package com.telecom.operations.service;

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
    private final CreditRecoveryWorker recoveryWorker;

    public CreditRecoveryScheduler(
            DataSource dataSource,
            OperationRequestDAO operationRequestDAO,
            CreditRecoveryWorker recoveryWorker
    ) {
        this.dataSource = dataSource;
        this.operationRequestDAO = operationRequestDAO;
        this.recoveryWorker = recoveryWorker;
    }

    @Scheduled(fixedDelay = 5000)
    public void recoverCredit() {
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
            try {
                recoveryWorker.recover(operationId);
            } catch (SQLException | RuntimeException e) {
                log.error("Failed to recover credit for operationId: {}", operationId, e);
            }
        }
    }
}
