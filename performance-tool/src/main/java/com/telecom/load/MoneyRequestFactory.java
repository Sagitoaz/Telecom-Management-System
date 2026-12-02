package com.telecom.load;

import com.telecom.config.BenchmarkConfig;
import com.telecom.model.AccountTarget;
import com.telecom.model.MoneyTestRequest;
import java.util.*;

public class MoneyRequestFactory {
    private final BenchmarkConfig config;

    public MoneyRequestFactory(BenchmarkConfig config) {
        this.config = config;
    }

    public List<MoneyTestRequest> createRequests() {
        int total = config.totalRequests();
        int hotCount = total * config.hotPercent() / 100;
        int errorCount = total * config.errorPercent() / 100;
        int hotErrors = (int) Math.round((double) hotCount * errorCount / total);
        int coldErrors = errorCount - hotErrors;
        Random random = new Random(config.randomSeed());
        List<Integer> coldIds = new ArrayList<>();
        for (int i = 2; i <= 100_000; i++) coldIds.add(i);
        Collections.shuffle(coldIds, random);
        List<MoneyTestRequest> requests = new ArrayList<>();
        for (int i = 0; i < total; i++) {
            boolean hot = i < hotCount;
            boolean error = hot ? i < hotErrors : i - hotCount < coldErrors;
            int target = hot ? 1 : coldIds.get((i - hotCount) % coldIds.size());
            long amount = error ? (config.operation().equals("CREDIT") ? 10_000_001L : 100_000_001L)
                    : config.amountVnd();
            requests.add(new MoneyTestRequest(0, UUID.randomUUID().toString(), AccountTarget.seed(target), amount, hot, error));
        }
        Collections.shuffle(requests, random);
        List<MoneyTestRequest> ordered = new ArrayList<>();
        for (int i = 0; i < requests.size(); i++) {
            MoneyTestRequest r = requests.get(i);
            ordered.add(new MoneyTestRequest(i + 1, r.requestId(), r.target(), r.amountVnd(), r.hot(), r.expectedFailure()));
        }
        return List.copyOf(ordered);
    }
}
