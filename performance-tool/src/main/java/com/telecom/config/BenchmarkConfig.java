package com.telecom.config;

public record BenchmarkConfig(
        String baseUrl,
        String callerId,
        int targetRps,
        int durationSeconds,
        int maxInFlight,
        long amountVnd,
        double hotAccountRatio
) {
    public BenchmarkConfig {
        if (targetRps <= 0) {
            throw new IllegalArgumentException("Target RPS must be positive");
        }

        if (durationSeconds <= 0) {
            throw new IllegalArgumentException("Duration must be positive");
        }

        if (maxInFlight <= 0) {
            throw new IllegalArgumentException("Max in-flight must be positive");
        }

        if (amountVnd <= 0) {
            throw new IllegalArgumentException("Amount must be positive");
        }

        if (!Double.isFinite(hotAccountRatio)
                || hotAccountRatio < 0
                || hotAccountRatio > 1
        ) {
            throw new IllegalArgumentException("Hot account ratio must be between 0 and 1");
        }
    }
}