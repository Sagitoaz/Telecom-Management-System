package com.telecom;

import com.telecom.client.MoneyHttpClient;
import com.telecom.config.BenchmarkConfig;
import com.telecom.load.LoadGenerator;
import com.telecom.load.MoneyRequestFactory;
import com.telecom.model.LoadResult;
import com.telecom.monitor.ResourceMonitor;
import com.telecom.report.PerformanceReport;
import com.telecom.verification.DatabaseVerifier;
import java.io.PrintWriter;
import java.net.URI;
import java.net.http.*;
import java.nio.file.*;
import java.time.Duration;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.util.Properties;

public class Main {
    public static void main(String[] args) throws Exception {
        Path configPath = Path.of(args.length > 0 ? args[0] : "benchmark.properties");
        if (args.length == 0 && !Files.exists(configPath)) configPath = Path.of("performance-tool/benchmark.properties");
        configPath = configPath.toAbsolutePath().normalize();
        Path module = configPath.getParent(), projectRoot = module.getParent();
        BenchmarkConfig config = BenchmarkConfig.load(configPath);
        Path directory = module.resolve("reports").resolve(LocalDateTime.now().format(DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss")) + "-" + config.callerId());
        Files.createDirectories(directory);
        Files.copy(configPath, directory.resolve("benchmark.properties"));
        System.out.println("Report directory: " + directory);
        try {
            Properties db = databaseProperties(projectRoot);
            checkServer(config);
            var requests = new MoneyRequestFactory(config).createRequests();
            DatabaseVerifier verifier = new DatabaseVerifier(config, db);
            System.out.println("Checking DB size, fixture eligibility and balances...");
            long databaseRows = verifier.prepare(requests);
            System.out.println("Database rows: " + databaseRows + "; caller: " + config.callerId());
            System.out.println("Running " + config.operation() + ": " + config.totalRequests() + " requests at " + config.targetRps() + " RPS...");
            PerformanceReport report = new PerformanceReport(directory);
            LoadResult load;
            ResourceMonitor monitor = new ResourceMonitor(config, directory, projectRoot);
            try (MoneyHttpClient client = new MoneyHttpClient(config); monitor) {
                monitor.start();
                load = new LoadGenerator(config, client).run(requests);
            }
            report.writeRequests(load);
            System.out.println("Verifying committed operations, ledgers and account snapshots...");
            var verification = verifier.verify(load, directory);
            boolean pass = report.writeSummary(config, load, databaseRows, verification, monitor.summary());
            System.out.println("Saved reports: " + directory);
            if (!pass) System.out.println("Benchmark did not meet all acceptance checks; inspect summary.log and verification-issues.log.");
        } catch (Exception e) {
            try (PrintWriter out = new PrintWriter(Files.newBufferedWriter(directory.resolve("run-error.log")))) {
                e.printStackTrace(out);
            }
            throw e;
        }
    }
    private static void checkServer(BenchmarkConfig config) throws Exception {
        try (HttpClient client = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build()) {
            var request = HttpRequest.newBuilder(URI.create(config.baseUrl()+"/actuator/health")).timeout(Duration.ofSeconds(10)).GET().build();
            var response = client.send(request, HttpResponse.BodyHandlers.ofString());
            if (response.statusCode() != 200) throw new IllegalStateException("Server health check failed: HTTP " + response.statusCode());
        }
    }
    private static Properties databaseProperties(Path root) throws Exception {
        Properties p = new Properties();
        Path envFile = root.resolve(".env");
        if (Files.exists(envFile)) {
            for (String line : Files.readAllLines(envFile)) {
                String trimmed = line.trim();
                if (trimmed.isEmpty() || trimmed.startsWith("#") || !trimmed.contains("=")) continue;
                String[] parts = trimmed.split("=", 2);
                String key = parts[0].trim(), value = parts[1].trim();
                if (value.length() >= 2 && ((value.startsWith("\"") && value.endsWith("\"")) || (value.startsWith("'") && value.endsWith("'")))) value = value.substring(1,value.length()-1);
                if (key.equals("DB_JDBC_URL") || key.equals("DB_USERNAME") || key.equals("DB_PASSWORD")) p.setProperty(key,value);
            }
        }
        for (String key : new String[]{"DB_JDBC_URL", "DB_USERNAME", "DB_PASSWORD"}) {
            if (System.getenv(key) != null) p.setProperty(key, System.getenv(key));
        }
        if (p.getProperty("DB_PASSWORD", "").isEmpty()) throw new IllegalStateException("Set DB_PASSWORD in project .env or IntelliJ environment variables");
        return p;
    }
}
