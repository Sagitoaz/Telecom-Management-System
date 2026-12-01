package com.telecom.model;

import java.util.List;

public record LoadResult(
        long scheduledRequests,
        long submittedRequests,
        long droppedRequests,
        long durationNanos,
        List<RequestResult> results
) {
    public LoadResult {
        results = List.copyOf(results);
    }
}
