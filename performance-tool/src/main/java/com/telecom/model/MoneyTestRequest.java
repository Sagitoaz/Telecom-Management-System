package com.telecom.model;

public record MoneyTestRequest(
        int sequence, String requestId, AccountTarget target,
        long amountVnd, boolean hot, boolean expectedFailure
) {}
