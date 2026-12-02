package com.telecom.common.performance;

import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

/** Benchmark-only timing; no database writes and no change to transaction semantics. */
public final class TransactionTiming {
    private TransactionTiming() {}

    public static void record(String callerId, long elapsedNanos) {
        if (callerId == null || !callerId.startsWith("PERF-")) return;
        try {
            if (!(RequestContextHolder.getRequestAttributes() instanceof ServletRequestAttributes attributes)) return;
            var response = attributes.getResponse();
            if (response == null || response.isCommitted()) return;
            String previousNanos = response.getHeader("X-Transaction-Nanos");
            String previousAttempts = response.getHeader("X-Transaction-Attempts");
            long total = (previousNanos == null ? 0 : Long.parseLong(previousNanos)) + elapsedNanos;
            int attempts = (previousAttempts == null ? 0 : Integer.parseInt(previousAttempts)) + 1;
            response.setHeader("X-Transaction-Nanos", Long.toString(total));
            response.setHeader("X-Transaction-Attempts", Integer.toString(attempts));
        } catch (RuntimeException ignored) {
            // Measurement failure must never affect business/transaction behavior.
        }
    }
}
