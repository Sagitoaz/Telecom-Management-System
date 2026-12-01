package com.telecom.client;

import com.telecom.model.CreditTestRequest;
import com.telecom.model.RequestResult;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;

public class CreditHttpClient {
    private final HttpClient httpClient;
    private final String baseUrl;
    private final String callerId;

    public CreditHttpClient(String baseUrl, String callerId) {
        this.baseUrl = baseUrl;
        this.callerId = callerId;

        this.httpClient = HttpClient.newBuilder()
                .connectTimeout(Duration.ofSeconds(5))
                .version(HttpClient.Version.HTTP_1_1)
                .build();
    }

    private HttpRequest buildRequest(CreditTestRequest request) {
        String url = baseUrl
                + "/api/v1/accounts/"
                + request.accountId()
                + "/credits";

        String body = """
            {
                "requestId": "%s",
                "subscriberId": "%s",
                "amountVnd": %d
            }
            """.formatted(
                request.requestId(),
                request.subscriberId(),
                request.amountVnd()
        );

        return HttpRequest.newBuilder()
                .uri(URI.create(url))
                .header("Content-Type", "application/json")
                .header("X-Caller-Id", callerId)
                .timeout(Duration.ofSeconds(10))
                .POST(HttpRequest.BodyPublishers.ofString(body))
                .build();
    }

    public RequestResult sendCredit(CreditTestRequest request) {

        HttpRequest httpRequest = buildRequest(request);
        long start = System.nanoTime();

        try {
            HttpResponse<String> response = httpClient.send(
                    httpRequest,
                    HttpResponse.BodyHandlers.ofString()
            );

            long latency = System.nanoTime() - start;

            return new RequestResult(
                    request.requestId(),
                    response.statusCode(),
                    response.body(),
                    latency,
                    null
            );
        } catch (IOException e) {
            long latency = System.nanoTime() - start;

            return new RequestResult(
                    request.requestId(),
                    0,
                    null,
                    latency,
                    e.getMessage()
            );
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();

            long latency = System.nanoTime() - start;

            return new RequestResult(
                    request.requestId(),
                    0,
                    null,
                    latency,
                    "Request interrupted"
            );
        }
    }
}
