package com.telecom.account.dto;

import jakarta.validation.constraints.*;

import java.util.UUID;

public record DebitRequest(
        @NotBlank @Size(max = 128) String requestId,
        @NotNull UUID subscriberId,
        @NotNull UUID subscriptionId,
        @NotNull @Positive Long amountVnd
) {}