
package com.telecom.account.queue;

import com.telecom.operations.service.CreditRecoveryWorker;
import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;

import java.sql.SQLException;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

@Component
public class MoneyQueueWorker {

    private static final Logger log = LoggerFactory.getLogger(MoneyQueueWorker.class);

    private static final int WORKER_COUNT = 4;

    private final MoneyQueue moneyQueue;
    private final CreditRecoveryWorker recoveryWorker;

    private final ExecutorService executorService = Executors.newFixedThreadPool(WORKER_COUNT);

    private volatile boolean running = true;

    public MoneyQueueWorker(
            MoneyQueue moneyQueue,
            CreditRecoveryWorker recoveryWorker
    ) {
        this.moneyQueue = moneyQueue;
        this.recoveryWorker = recoveryWorker;
    }

    @PostConstruct
    public void start() {
        for (int i = 0; i < WORKER_COUNT; i++) {
            executorService.execute(this::consume);
        }

        log.info("Started {} money workers", WORKER_COUNT);
    }

    private void consume() {

        while (!Thread.currentThread().isInterrupted()) {

            UUID operationId;

            try {
                operationId = moneyQueue.take();
            } catch (InterruptedException e) {
                if (!running) {
                    Thread.currentThread().interrupt();
                    break;
                }

                log.warn("Money consumer interrupted unexpectedly");
                continue;
            }

            try {
                recoveryWorker.recover(operationId);
            } catch (SQLException | RuntimeException e) {
                log.error("Money worker failed. operationId={}", operationId, e);
            } finally {
                moneyQueue.finish(operationId);
            }
        }
    }

    @PreDestroy
    public void shutdown() {
        running = false;
        executorService.shutdownNow();
        log.info("Money workers shutdown requested");
    }
}
