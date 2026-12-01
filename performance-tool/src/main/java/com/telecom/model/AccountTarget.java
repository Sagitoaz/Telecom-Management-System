package com.telecom.model;

import java.util.UUID;

public record AccountTarget(
        UUID accountId,
        UUID subscriberId
) {}
