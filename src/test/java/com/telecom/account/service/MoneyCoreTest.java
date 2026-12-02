package com.telecom.account.service;

import com.telecom.account.config.MoneyLimit;
import com.telecom.account.exception.CreditRejectedException;
import com.telecom.account.exception.DebitRejectedException;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class MoneyCoreTest {
    private final MoneyCore moneyCore = new MoneyCore(
            new MoneyLimit(100_000_000, 10_000_000)
    );


    // ------------------ CREDIT TESTS -----------------

    @Test
    void creditSuccess() {

        long result = moneyCore.calculateCredit(
                50_000,
                20_000
        );

        assertEquals(70_000L, result);
    }

    @Test
    void creditAtMaxBalance() {

        long result = moneyCore.calculateCredit(
                90_000_000,
                10_000_000
        );

        assertEquals(100_000_000L, result);
    }

    @Test
    void creditExceedsBalanceLimit() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(
                        95_000_000,
                        6_000_000
                )
        );

        assertEquals(
                "BALANCE_LIMIT_EXCEEDED",
                exception.getCode()
        );
    }

    @Test
    void creditExceedsAmountLimit() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(
                        100_000,
                        10_000_001
                )
        );

        assertEquals("CREDIT_REJECT", exception.getCode());
    }

    @Test
    void creditRejectZeroAmount() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(100_000, 0)
        );

        assertEquals("CREDIT_REJECT", exception.getCode());
    }

    @Test
    void creditRejectNegativeAmount() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(100_000, -1)
        );

        assertEquals("CREDIT_REJECT", exception.getCode());
    }

    @Test
    void creditRejectNegativeBalance() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(-1, 1000)
        );

        assertEquals(
                "ACCOUNT_BALANCE_INVALID",
                exception.getCode()
        );
    }

    @Test
    void creditRejectInvalidBalanceLimit() {

        CreditRejectedException exception = assertThrows(
                CreditRejectedException.class,
                () -> moneyCore.calculateCredit(
                        100_000_001,
                        1000
                )
        );

        assertEquals(
                "BALANCE_LIMIT_EXCEEDED",
                exception.getCode()
        );
    }

    // ------------------ DEBIT TESTS -----------------

    @Test
    void debitSuccess() {

        long result = moneyCore.calculateDebit(
                100_000,
                30_000
        );

        assertEquals(70_000L, result);
    }

    @Test
    void debitEntireBalance() {

        long result = moneyCore.calculateDebit(
                100_000,
                100_000
        );

        assertEquals(0L, result);
    }

    @Test
    void debitInsufficientBalance() {

        DebitRejectedException exception = assertThrows(
                DebitRejectedException.class,
                () -> moneyCore.calculateDebit(
                        100_000,
                        100_001
                )
        );

        assertEquals(
                "INSUFFICIENT_BALANCE",
                exception.getCode()
        );
    }

    @Test
    void debitEmptyBalance() {

        DebitRejectedException exception = assertThrows(
                DebitRejectedException.class,
                () -> moneyCore.calculateDebit(0, 1000)
        );

        assertEquals(
                "INSUFFICIENT_BALANCE",
                exception.getCode()
        );
    }

    @Test
    void debitRejectZeroAmount() {

        DebitRejectedException exception = assertThrows(
                DebitRejectedException.class,
                () -> moneyCore.calculateDebit(100_000, 0)
        );

        assertEquals("DEBIT_REJECT", exception.getCode());
    }

    @Test
    void debitRejectNegativeAmount() {

        DebitRejectedException exception = assertThrows(
                DebitRejectedException.class,
                () -> moneyCore.calculateDebit(100_000, -1)
        );

        assertEquals("DEBIT_REJECT", exception.getCode());
    }

    @Test
    void debitRejectNegativeBalance() {

        DebitRejectedException exception = assertThrows(
                DebitRejectedException.class,
                () -> moneyCore.calculateDebit(-1, 1000)
        );

        assertEquals(
                "ACCOUNT_BALANCE_INVALID",
                exception.getCode()
        );
    }


}