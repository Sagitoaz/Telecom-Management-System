package com.telecom.account.service;

import com.telecom.account.config.MoneyLimit;
import com.telecom.account.exception.CreditRejectedException;
import com.telecom.account.exception.DebitRejectedException;
import org.springframework.stereotype.Component;

@Component
public final class MoneyCore {

    private final MoneyLimit limit;

    public MoneyCore(MoneyLimit limit) {
        this.limit = limit;
    }

    public long calculateCredit(long balance, long amount) {
        if (balance < 0) {
            throw new CreditRejectedException("ACCOUNT_BALANCE_INVALID", "Invalid balance");
        }
        if (balance > limit.maxBalance()) {
            throw new CreditRejectedException("BALANCE_LIMIT_EXCEEDED", "Account balance already exceeds limit");
        }
        if (amount <= 0 || amount > limit.maxCreditAmount()) {
            throw new CreditRejectedException("CREDIT_REJECT", "Invalid amount");
        }

        long newBalance = Math.addExact(balance, amount);

        if (newBalance > limit.maxBalance()) {
            throw new CreditRejectedException("BALANCE_LIMIT_EXCEEDED", "Balance limit exceed");
        }
        return newBalance;
    }

    public long calculateDebit(long balance, long amount) {

        if (balance < 0) {
            throw new DebitRejectedException("ACCOUNT_BALANCE_INVALID", "Invalid balance");
        }

        if (amount <= 0) {
            throw new DebitRejectedException("DEBIT_REJECT", "Invalid amount");
        }

        if (amount > balance) {
            throw new DebitRejectedException("INSUFFICIENT_BALANCE", "Insufficient account balance");
        }

        return balance - amount;
    }
}
