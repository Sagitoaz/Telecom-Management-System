package com.telecom.model;

public record RequestResult(
        String requestId,
        int statusCode,
        String responseBody,
        long latencyNanos,
        String errorMessage
) {

    public double latencyMillis() {
        return latencyNanos / 1_000_000.0;
    }

    public boolean isAccepted() {
        return statusCode == 202;
    }

    public boolean isTransportError() {
        return statusCode == 0;
    }
}