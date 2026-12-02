package com.telecom.config;

import java.io.IOException;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Locale;
import java.util.Properties;
import java.util.UUID;

public record BenchmarkConfig(
        String operation, String baseUrl, String callerId,
        int targetRps, int durationSeconds, int maxInFlight,
        long amountVnd, int hotPercent, int errorPercent, long randomSeed,
        int requestTimeoutSeconds, boolean requireTransactionTiming,
        long serverPid, String mysqlContainer, int resourceSampleSeconds
) {
    public BenchmarkConfig {
        if (!operation.equals("CREDIT") && !operation.equals("DEBIT")) {
            throw new IllegalArgumentException("Only CREDIT and DEBIT are implemented");
        }
        URI uri = URI.create(baseUrl);
        if (!"http".equals(uri.getScheme()) && !"https".equals(uri.getScheme())) {
            throw new IllegalArgumentException("baseUrl must be HTTP(S)");
        }
        if (targetRps <= 0 || durationSeconds <= 0 || maxInFlight <= 0 || maxInFlight > 512
                || amountVnd <= 0 || amountVnd > 10_000_000L || requestTimeoutSeconds < 20
                || resourceSampleSeconds < 1 || serverPid < 0) {
            throw new IllegalArgumentException("Invalid numeric configuration");
        }
        if (hotPercent < 0 || hotPercent > 100 || errorPercent < 0 || errorPercent > 100) {
            throw new IllegalArgumentException("Ratios must be between 0 and 100");
        }
        long total = (long) targetRps * durationSeconds;
        if (total > 100_000 || total * hotPercent % 100 != 0 || total * errorPercent % 100 != 0) {
            throw new IllegalArgumentException("Use <= 100000 requests and an integer count for both ratios (e.g. 35*60)");
        }
    }

    public int totalRequests() {
        return targetRps * durationSeconds;
    }

    public static BenchmarkConfig load(Path path) throws IOException {
        Properties p = new Properties();
        try (var in = Files.newInputStream(path)) { p.load(in); }
        String op = p.getProperty("operation", "DEBIT").trim().toUpperCase(Locale.ROOT);
        return new BenchmarkConfig(op, p.getProperty("baseUrl", "http://localhost:8080").replaceAll("/+$", ""),
                "PERF-" + op + "-" + UUID.randomUUID(),
                Integer.parseInt(p.getProperty("targetRps", "35")),
                Integer.parseInt(p.getProperty("durationSeconds", "60")),
                Integer.parseInt(p.getProperty("maxInFlight", "32")),
                Long.parseLong(p.getProperty("amountVnd", "1000")),
                Integer.parseInt(p.getProperty("hotPercent", "50")),
                Integer.parseInt(p.getProperty("errorPercent", "2")),
                Long.parseLong(p.getProperty("randomSeed", "20261203")),
                Integer.parseInt(p.getProperty("requestTimeoutSeconds", "60")),
                Boolean.parseBoolean(p.getProperty("requireTransactionTiming", "true")),
                Long.parseLong(p.getProperty("serverPid", "0")),
                p.getProperty("mysqlContainer", "").trim(),
                Integer.parseInt(p.getProperty("resourceSampleSeconds", "3")));
    }
}
