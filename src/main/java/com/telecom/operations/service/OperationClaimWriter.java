package com.telecom.operations.service;

import com.telecom.common.database.DatabaseClock;
import com.telecom.operations.entity.OperationRequest;
import com.telecom.operations.model.RequestKey;
import com.telecom.operations.repository.OperationRequestDAO;
import org.springframework.stereotype.Service;

import java.sql.Connection;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.Map;
import java.util.UUID;

@Service
public class OperationClaimWriter {
    private final OperationRequestDAO operationDAO;
    private final DatabaseClock databaseClock;

    public OperationClaimWriter(
            OperationRequestDAO operationDAO,
            DatabaseClock databaseClock
    ) {
        this.operationDAO = operationDAO;
        this.databaseClock = databaseClock;
    }

    public UUID insertProcessingSync(
            Connection connection,
            RequestKey key,
            String fingerprint,
            Map<String, Object> payload
    ) throws SQLException {

        LocalDateTime receivedAt = databaseClock.now(connection);

        OperationRequest op = OperationRequest.newRequest(
                key.callerId(),
                key.requestId(),
                key.operation(),
                fingerprint,
                payload,
                receivedAt
        );

        int rows = operationDAO.insertProcessingSync(connection, op);

        if (rows != 1) {
            throw new IllegalStateException("Insert operation request failed");
        }

        return op.getId();
    }
}
