package com.telecom.account.integration;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.test.context.ActiveProfiles;

import tools.jackson.databind.ObjectMapper;

import javax.sql.DataSource;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.sql.SQLException;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT
)
@ActiveProfiles("home")
class MoneyApiIT {

    @LocalServerPort
    private int port;

    @Autowired
    private DataSource dataSource;

    @Autowired
    private ObjectMapper objectMapper;

    private TestDataHelper helper;

    private static final String CALLER_ID = "IT-API";

    private static final HttpClient CLIENT =
            HttpClient.newBuilder()
                    .connectTimeout(Duration.ofSeconds(5))
                    .build();

    @BeforeEach
    void setUp() throws SQLException {

        try (var connection = dataSource.getConnection()) {
            assertEquals("telecom_dev", connection.getCatalog());
        }

        helper = new TestDataHelper(dataSource);
    }

    private HttpResponse<String> post(
            String accountId,
            String endpoint,
            String callerId,
            String body
    ) throws Exception {

        String url = "http://localhost:" + port
                + "/api/v1/accounts/"
                + accountId
                + "/"
                + endpoint;

        HttpRequest.Builder builder = HttpRequest.newBuilder()
                .uri(URI.create(url))
                .timeout(Duration.ofSeconds(60))
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(body));

        if (callerId != null) {
            builder.header("X-Caller-Id", callerId);
        }

        return CLIENT.send(
                builder.build(),
                HttpResponse.BodyHandlers.ofString()
        );
    }

    private String creditBody(
            String requestId,
            int fixture,
            long amount
    ) {

        return """
            {
                "requestId": "%s",
                "subscriberId": "%s",
                "amountVnd": %d
            }
            """.formatted(
                requestId,
                helper.subscriberId(fixture),
                amount
        );
    }

    private String debitBody(
            String requestId,
            int fixture,
            long amount
    ) {

        return """
            {
                "requestId": "%s",
                "subscriberId": "%s",
                "subscriptionId": "%s",
                "amountVnd": %d
            }
            """.formatted(
                requestId,
                helper.subscriberId(fixture),
                helper.subscriptionId(fixture),
                amount
        );
    }

    @Test
    void creditApiSuccess() throws Exception {

        UUID accountId = helper.accountId(1);

        String requestId = UUID.randomUUID().toString();

        long amount = 20_000L;

        var before = helper.getAccountSnapshot(accountId);

        var response = post(
                accountId.toString(),
                "credits",
                CALLER_ID,
                creditBody(requestId, 1, amount)
        );

        // Assert HTTP status
        assertEquals(200, response.statusCode(), response.body());

        // Parse JSON response
        var json = objectMapper.readTree(response.body());

        assertEquals("SUCCEEDED", json.get("status").asText());
        assertEquals("CREDIT_SUCCESS", json.get("code").asText());
        assertEquals("CREDIT", json.get("operation").asText());
        assertEquals(requestId, json.get("requestId").asText());

        // Assert database
        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before.balance() + amount, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());

        var operation = helper.findOperation(
                CALLER_ID,
                "CREDIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("SUCCEEDED", operation.status());

        assertEquals(
                operation.operationId().toString(),
                json.get("correlationId").asText()
        );

        var ledger = helper.findLedger(operation.operationId());

        assertNotNull(ledger);

        var financial = json.get("financial");

        assertNotNull(financial);

        assertEquals(
                ledger.transactionId().toString(),
                financial.get("txnId").asText()
        );

        assertEquals(
                amount,
                financial.get("amountVnd").asLong()
        );

        assertEquals(
                after.balance(),
                financial.get("balanceAfter").asLong()
        );
    }

    @Test
    void debitApiSuccess() throws Exception {

        UUID accountId = helper.accountId(6);

        String requestId = UUID.randomUUID().toString();

        long amount = 30_000L;

        var before = helper.getAccountSnapshot(accountId);

        var response = post(
                accountId.toString(),
                "debits",
                CALLER_ID,
                debitBody(requestId, 6, amount)
        );

        assertEquals(200, response.statusCode(), response.body());

        var json = objectMapper.readTree(response.body());

        assertEquals("SUCCEEDED", json.get("status").asText());
        assertEquals("DEBIT_SUCCESS", json.get("code").asText());
        assertEquals("DEBIT", json.get("operation").asText());
        assertEquals(requestId, json.get("requestId").asText());

        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before.balance() - amount, after.balance());
        assertEquals(before.version() + 1, after.version());
        assertEquals(before.ledgerCount() + 1, after.ledgerCount());

        var operation = helper.findOperation(
                CALLER_ID,
                "DEBIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("SUCCEEDED", operation.status());

        var ledger = helper.findLedger(operation.operationId());

        assertNotNull(ledger);

        assertEquals(
                helper.subscriptionId(6).toString(),
                ledger.subscriptionId()
        );

        assertEquals(
                helper.cycleId(6).toString(),
                ledger.cycleId()
        );

        assertEquals("DEBIT", ledger.direction());
        assertEquals(amount, ledger.amount());

        assertEquals(
                after.balance(),
                json.get("financial").get("balanceAfter").asLong()
        );
    }

    @Test
    void debitApiInsufficientBalance() throws Exception {

        UUID accountId = helper.accountId(2);

        String requestId = UUID.randomUUID().toString();

        var before = helper.getAccountSnapshot(accountId);

        var response = post(
                accountId.toString(),
                "debits",
                CALLER_ID,
                debitBody(requestId, 2, 10_000L)
        );

        assertEquals(200, response.statusCode(), response.body());

        var json = objectMapper.readTree(response.body());

        assertEquals("FAILED", json.get("status").asText());

        assertEquals(
                "INSUFFICIENT_BALANCE",
                json.get("code").asText()
        );

        assertEquals(requestId, json.get("requestId").asText());

        assertTrue(
                json.get("financial") == null
                        || json.get("financial").isNull()
        );

        var after = helper.getAccountSnapshot(accountId);

        assertEquals(before, after);

        var operation = helper.findOperation(
                CALLER_ID,
                "DEBIT",
                requestId
        );

        assertNotNull(operation);
        assertEquals("FAILED", operation.status());
        assertEquals("INSUFFICIENT_BALANCE", operation.resultCode());

        assertNull(helper.findLedger(operation.operationId()));
    }

    private void assertBadRequest(
            String accountPath,
            String endpoint,
            String callerId,
            String requestId,
            String body
    ) throws Exception {

        UUID fixtureAccount = helper.accountId(1);

        var before = helper.getAccountSnapshot(fixtureAccount);

        assertEquals(
                0L,
                helper.countOperationsByRequestId(requestId)
        );

        var response = post(
                accountPath,
                endpoint,
                callerId,
                body
        );

        assertEquals(
                400,
                response.statusCode(),
                response.body()
        );

        var after = helper.getAccountSnapshot(fixtureAccount);

        assertEquals(before, after);

        assertEquals(
                0L,
                helper.countOperationsByRequestId(requestId)
        );
    }

    @Test
    void creditApiNegativeAmount() throws Exception {

        String requestId = UUID.randomUUID().toString();

        assertBadRequest(
                helper.accountId(1).toString(),
                "credits",
                CALLER_ID,
                requestId,
                creditBody(requestId, 1, -10_000L)
        );
    }

    @Test
    void debitApiMissingSubscriptionId() throws Exception {

        String requestId = UUID.randomUUID().toString();

        String body = """
            {
                "requestId": "%s",
                "subscriberId": "%s",
                "amountVnd": 10000
            }
            """.formatted(
                requestId,
                helper.subscriberId(1)
        );

        assertBadRequest(
                helper.accountId(1).toString(),
                "debits",
                CALLER_ID,
                requestId,
                body
        );
    }

    @Test
    void creditApiMissingCallerId() throws Exception {

        String requestId = UUID.randomUUID().toString();

        assertBadRequest(
                helper.accountId(1).toString(),
                "credits",
                null,
                requestId,
                creditBody(requestId, 1, 10_000L)
        );
    }

    @Test
    void creditApiInvalidCallerId() throws Exception {

        String requestId = UUID.randomUUID().toString();

        assertBadRequest(
                helper.accountId(1).toString(),
                "credits",
                "IT@INVALID!",
                requestId,
                creditBody(requestId, 1, 10_000L)
        );
    }

    @Test
    void creditApiInvalidAccountId() throws Exception {

        String requestId = UUID.randomUUID().toString();

        assertBadRequest(
                "invalid-uuid",
                "credits",
                CALLER_ID,
                requestId,
                creditBody(requestId, 1, 10_000L)
        );
    }
}