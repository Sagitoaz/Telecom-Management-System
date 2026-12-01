package com.telecom.load;

import com.telecom.client.CreditHttpClient;
import com.telecom.config.BenchmarkConfig;
import com.telecom.model.CreditTestRequest;
import com.telecom.model.LoadResult;
import com.telecom.model.RequestResult;

import java.util.List;
import java.util.concurrent.*;
import java.util.concurrent.locks.LockSupport;

public class LoadGenerator {
    private final BenchmarkConfig config;
    private final CreditRequestFactory requestFactory;
    private CreditHttpClient httpClient;

    public LoadGenerator(
            BenchmarkConfig config,
            CreditRequestFactory requestFactory,
            CreditHttpClient httpClient
    ) {
        this.config = config;
        this.requestFactory = requestFactory;
        this.httpClient = httpClient;
    }

    public LoadResult run() throws InterruptedException {

        ExecutorService executor = Executors.newFixedThreadPool(config.maxInFlight());

        Semaphore inFlight = new Semaphore(config.maxInFlight());

        ConcurrentLinkedQueue<RequestResult> results = new ConcurrentLinkedQueue<>();

        long totalRequests = (long) config.targetRps() * config.durationSeconds();

        long durationNanos = TimeUnit.SECONDS.toNanos(config.durationSeconds());

        long submittedRequests = 0;
        long droppedRequests = 0;

        long start = System.nanoTime();

        try {
            for (long i = 0; i < totalRequests; i++) {

                long scheduledTime = start + (long) (i * (1_000_000_000.0 / config.targetRps()));

                waitUntil(scheduledTime);

                if (System.nanoTime() - start >= durationNanos) {
                    droppedRequests += totalRequests - i;
                    break;
                }

                if (!inFlight.tryAcquire()) {
                    droppedRequests++;
                    continue;
                }

                try {
                    CreditTestRequest request = requestFactory.createRequest();

                    executor.submit(() -> {
                        try {
                            RequestResult result = httpClient.sendCredit(request);

                            results.add(result);
                        } finally {
                            inFlight.release();
                        }
                    });

                    submittedRequests++;
                } catch (RuntimeException e) {
                    inFlight.release();
                    throw e;
                }
            }
            waitUntil(start + durationNanos);
        } finally {
            executor.shutdown();

            try {
                if (!executor.awaitTermination(30, TimeUnit.SECONDS)) {
                    executor.shutdownNow();
                    throw new IllegalStateException("HTTP workers did not finish in time");
                }
            } catch (InterruptedException e) {
                executor.shutdownNow();
                throw e;
            }
        }

        return new LoadResult(
                totalRequests,
                submittedRequests,
                droppedRequests,
                System.nanoTime() - start,
                List.copyOf(results)
        );
    }

    private void waitUntil(long targetTime) throws InterruptedException {
        while (true) {
            if (Thread.interrupted()) {
                throw new InterruptedException();
            }

            long remaining = targetTime - System.nanoTime();

            if (remaining <= 0) {
                return;
            }

            LockSupport.parkNanos(remaining);
        }
    }
}
