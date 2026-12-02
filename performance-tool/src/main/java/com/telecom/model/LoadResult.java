package com.telecom.model;

import java.util.List;

public record LoadResult(long measurementNanos, long elapsedNanos, List<RequestResult> results,
                         List<MoneyTestRequest> dropped) {
    public LoadResult {
        results = List.copyOf(results);
        dropped = List.copyOf(dropped);
    }
}
