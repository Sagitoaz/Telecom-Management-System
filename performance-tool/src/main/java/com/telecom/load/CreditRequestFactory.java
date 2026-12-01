package com.telecom.load;

import com.telecom.config.BenchmarkConfig;
import com.telecom.model.AccountTarget;
import com.telecom.model.CreditTestRequest;

import java.util.List;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.ThreadLocalRandom;

public class CreditRequestFactory {
    private final BenchmarkConfig config;
    private final AccountTarget hotAccount;
    private final List<AccountTarget> distributedAccounts;

    public CreditRequestFactory(
            BenchmarkConfig config,
            AccountTarget hotAccount,
            List<AccountTarget> distributedAccounts
    ) {
        this.config = Objects.requireNonNull(config);
        this.hotAccount = Objects.requireNonNull(hotAccount);
        this.distributedAccounts = List.copyOf(distributedAccounts);

        if (config.hotAccountRatio() < 1 && this.distributedAccounts.isEmpty()) {
            throw new IllegalArgumentException("Distributed accounts must not be empty");
        }

        if (this.distributedAccounts.stream()
                .anyMatch(account ->
                        account.accountId().equals(hotAccount.accountId()))
        ) {
            throw new IllegalArgumentException("Distributed accounts must exclude hot account");
        }
    }

    public CreditTestRequest createRequest() {
        AccountTarget target = selectAccount();

        return new CreditTestRequest(
                UUID.randomUUID().toString(),
                target.accountId(),
                target.subscriberId(),
                config.amountVnd()
        );
    }

    private AccountTarget selectAccount() {
        ThreadLocalRandom random = ThreadLocalRandom.current();

        if (random.nextDouble() < config.hotAccountRatio()) {
            return hotAccount;
        }

        int index = random.nextInt(distributedAccounts.size());

        return distributedAccounts.get(index);
    }
}
