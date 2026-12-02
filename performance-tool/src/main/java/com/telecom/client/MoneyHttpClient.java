package com.telecom.client;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.telecom.config.BenchmarkConfig;
import com.telecom.model.MoneyTestRequest;
import com.telecom.model.RequestResult;
import java.net.URI;
import java.net.http.*;
import java.time.Duration;

public class MoneyHttpClient implements AutoCloseable {
    private final BenchmarkConfig config;
    private final ObjectMapper mapper = new ObjectMapper();
    private final HttpClient httpClient = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(5)).version(HttpClient.Version.HTTP_1_1).build();

    public MoneyHttpClient(BenchmarkConfig config) { this.config = config; }

    private HttpRequest buildRequest(MoneyTestRequest r) {
        String body = config.operation().equals("CREDIT") ? """
                {"requestId":"%s","subscriberId":"%s","amountVnd":%d}
                """.formatted(r.requestId(), r.target().subscriberId(), r.amountVnd()) : """
                {"requestId":"%s","subscriberId":"%s","subscriptionId":"%s","amountVnd":%d}
                """.formatted(r.requestId(), r.target().subscriberId(), r.target().subscriptionId(), r.amountVnd());
        String url = config.baseUrl() + "/api/v1/accounts/" + r.target().accountId()
                + (config.operation().equals("CREDIT") ? "/credits" : "/debits");
        return HttpRequest.newBuilder(URI.create(url)).header("Content-Type", "application/json")
                .header("X-Caller-Id", config.callerId())
                .timeout(Duration.ofSeconds(config.requestTimeoutSeconds()))
                .POST(HttpRequest.BodyPublishers.ofString(body)).build();
    }

    public RequestResult send(MoneyTestRequest r) {
        long start = System.nanoTime();
        long end = start;
        int http = 0;
        long txn = -1;
        int attempts = -1;
        try {
            HttpRequest request = buildRequest(r);
            start = System.nanoTime();
            var response = httpClient.send(request, HttpResponse.BodyHandlers.ofString());
            end = System.nanoTime();
            http = response.statusCode();
            txn = headerLong(response, "X-Transaction-Nanos");
            long attemptHeader = headerLong(response, "X-Transaction-Attempts");
            attempts = attemptHeader > 0 && attemptHeader <= Integer.MAX_VALUE ? (int) attemptHeader : -1;
            if (http != 200) {
                return failure(r, http, start, end, txn, attempts, "HTTP " + http + ": " + response.body());
            }
            JsonNode body = mapper.readTree(response.body());
            if (body == null || !body.isObject() || !r.requestId().equals(body.path("requestId").asText())
                    || !config.operation().equals(body.path("operation").asText())
                    || body.path("correlationId").asText().isBlank()) {
                return failure(r, http, start, end, txn, attempts, "Invalid response identity: " + response.body());
            }
            JsonNode financial = body.path("financial");
            return new RequestResult(r, http, body.path("status").asText(), body.path("code").asText(),
                    body.path("correlationId").asText(), financial.path("txnId").asText(""),
                    financial.path("amountVnd").asLong(-1), financial.path("balanceBefore").asLong(-1),
                    financial.path("balanceAfter").asLong(-1), financial.path("accountId").asText(""),
                    end - start, txn, attempts, start, end, null);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return failure(r, http, start, System.nanoTime(), txn, attempts, "Interrupted");
        } catch (Exception e) {
            if (end <= start) end = System.nanoTime();
            return failure(r, http, start, end, txn, attempts, e.toString());
        }
    }

    private long headerLong(HttpResponse<?> response, String name) {
        try { return Long.parseLong(response.headers().firstValue(name).orElse("-1")); }
        catch (NumberFormatException e) { return -1; }
    }

    private RequestResult failure(MoneyTestRequest r, int http, long start, long end,
                                  long txn, int attempts, String message) {
        return new RequestResult(r, http, "", "", "", "", -1, -1, -1, "",
                end - start, txn, attempts, start, end, message);
    }

    @Override public void close() { httpClient.close(); }
}
