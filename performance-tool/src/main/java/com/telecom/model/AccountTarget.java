package com.telecom.model;

import java.util.Locale;
import java.util.UUID;

public record AccountTarget(UUID accountId, UUID subscriberId, UUID subscriptionId, UUID cycleId) {
    public static AccountTarget seed(int number) {
        return new AccountTarget(id("a6000005", number), id("a6000004", number),
                id("a6000007", number), id("a6000009", number));
    }

    private static UUID id(String prefix, int number) {
        return UUID.fromString(String.format(Locale.ROOT, "%s-0000-4000-8000-%012d", prefix, number));
    }
}
