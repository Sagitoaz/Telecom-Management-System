package com.telecom.model;

import java.util.UUID;

public record CreditTestRequest(
        String requestId,
        UUID accountId,
        UUID subscriberId,
        long amountVnd
) {}
