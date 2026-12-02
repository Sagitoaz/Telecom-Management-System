package com.telecom.load;

import com.telecom.client.MoneyHttpClient;
import com.telecom.config.BenchmarkConfig;
import com.telecom.model.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.locks.LockSupport;

public class LoadGenerator {
    private final BenchmarkConfig config;
    private final MoneyHttpClient httpClient;

    public LoadGenerator(BenchmarkConfig config, MoneyHttpClient httpClient) {
        this.config = config;
        this.httpClient = httpClient;
    }

    public LoadResult run(List<MoneyTestRequest> requests) throws InterruptedException, ExecutionException {
        ExecutorService executor = Executors.newFixedThreadPool(config.maxInFlight());
        Semaphore inFlight = new Semaphore(config.maxInFlight());
        List<Future<RequestResult>> futures = new ArrayList<>();
        List<MoneyTestRequest> dropped = new ArrayList<>();
        long measurement = TimeUnit.SECONDS.toNanos(config.durationSeconds());
        long interval = 1_000_000_000L / config.targetRps();
        long start = System.nanoTime();
        try {
            for (int i = 0; i < requests.size(); i++) {
                long scheduled = start + (long) i * 1_000_000_000L / config.targetRps();
                waitUntil(scheduled);
                MoneyTestRequest request = requests.get(i);
                long now = System.nanoTime();
                // Do not send a catch-up burst if the generator has fallen behind.
                if (now - start >= measurement || now - scheduled >= interval || !inFlight.tryAcquire()) {
                    dropped.add(request);
                    continue;
                }
                try {
                    futures.add(executor.submit(() -> {
                        try { return httpClient.send(request); }
                        finally { inFlight.release(); }
                    }));
                } catch (RuntimeException e) {
                    inFlight.release();
                    throw e;
                }
            }
            waitUntil(start + measurement);
            executor.shutdown();
            if (!executor.awaitTermination(config.requestTimeoutSeconds() + 15L, TimeUnit.SECONDS)) {
                throw new IllegalStateException("HTTP workers did not finish; benchmark incomplete");
            }
            long elapsed = System.nanoTime() - start;
            List<RequestResult> results = new ArrayList<>();
            for (Future<RequestResult> future : futures) results.add(future.get());
            return new LoadResult(measurement, elapsed, results, dropped);
        } finally {
            executor.shutdownNow();
        }
    }

    private void waitUntil(long target) throws InterruptedException {
        while (true) {
            if (Thread.interrupted()) throw new InterruptedException();
            long remaining = target - System.nanoTime();
            if (remaining <= 0) return;
            LockSupport.parkNanos(remaining);
        }
    }
}
