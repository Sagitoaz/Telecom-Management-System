package com.telecom.account.model;

import java.util.UUID;

public record CreditRecoveryPayload(
    UUID accountId,
    UUID subscriberId,
    Long amountVnd
) {}
