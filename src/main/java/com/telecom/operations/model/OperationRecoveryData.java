package com.telecom.operations.model;

import java.util.UUID;

public record OperationRecoveryData(
    UUID operationId,
    String requestId,
    String canonicalPayload
) {}
