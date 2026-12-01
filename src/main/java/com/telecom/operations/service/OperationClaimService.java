package com.telecom.operations.service;

import com.telecom.operations.model.RequestKey;
import org.springframework.stereotype.Service;

import java.sql.Connection;
import java.sql.SQLException;
import java.util.Map;
import java.util.UUID;

@Service
public class OperationClaimService {

    private final OperationClaimWriter writer;

    public OperationClaimService(
            OperationClaimWriter writer
    ) {
        this.writer = writer;
    }

    public UUID claimSync(
            Connection connection,
            RequestKey key,
            Map<String, Object> payload
    ) throws SQLException {

        String canonical = CanonicalPayload.canonicalize(payload);

        String fingerprint = CanonicalPayload.sha256(canonical);

        return writer.insertProcessingSync(
                connection,
                key,
                fingerprint,
                payload
        );
    }
}
