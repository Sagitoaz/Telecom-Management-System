package com.telecom.account.dto;

import jakarta.validation.Validation;
import jakarta.validation.Validator;
import jakarta.validation.ValidatorFactory;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

class MoneyRequestValidationTest {

    private static ValidatorFactory factory;
    private static Validator validator;

    @BeforeAll
    static void setUp() {
        factory = Validation.buildDefaultValidatorFactory();
        validator = factory.getValidator();
    }

    @AfterAll
    static void tearDown() {
        factory.close();
    }

    @Test
    void validCreditRequest() {

        CreditRequest request = new CreditRequest(
                "CREDIT-001",
                UUID.randomUUID(),
                10_000L
        );

        assertTrue(validator.validate(request).isEmpty());
    }

    @Test
    void creditRejectBlankRequestId() {

        CreditRequest request = new CreditRequest(
                "",
                UUID.randomUUID(),
                10_000L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void creditRejectNullSubscriber() {

        CreditRequest request = new CreditRequest(
                "CREDIT-002",
                null,
                10_000L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void creditRejectNullAmount() {

        CreditRequest request = new CreditRequest(
                "CREDIT-003",
                UUID.randomUUID(),
                null
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void creditRejectZeroAmount() {

        CreditRequest request = new CreditRequest(
                "CREDIT-004",
                UUID.randomUUID(),
                0L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void creditRejectNegativeAmount() {

        CreditRequest request = new CreditRequest(
                "CREDIT-005",
                UUID.randomUUID(),
                -1L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void validDebitRequest() {

        DebitRequest request = new DebitRequest(
                "DEBIT-001",
                UUID.randomUUID(),
                UUID.randomUUID(),
                10_000L
        );

        assertTrue(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectBlankRequestId() {

        DebitRequest request = new DebitRequest(
                "",
                UUID.randomUUID(),
                UUID.randomUUID(),
                10_000L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectNullSubscriber() {

        DebitRequest request = new DebitRequest(
                "DEBIT-002",
                null,
                UUID.randomUUID(),
                10_000L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectNullSubscription() {

        DebitRequest request = new DebitRequest(
                "DEBIT-003",
                UUID.randomUUID(),
                null,
                10_000L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectNullAmount() {

        DebitRequest request = new DebitRequest(
                "DEBIT-004",
                UUID.randomUUID(),
                UUID.randomUUID(),
                null
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectZeroAmount() {

        DebitRequest request = new DebitRequest(
                "DEBIT-005",
                UUID.randomUUID(),
                UUID.randomUUID(),
                0L
        );

        assertFalse(validator.validate(request).isEmpty());
    }

    @Test
    void debitRejectNegativeAmount() {

        DebitRequest request = new DebitRequest(
                "DEBIT-006",
                UUID.randomUUID(),
                UUID.randomUUID(),
                -1L
        );

        assertFalse(validator.validate(request).isEmpty());
    }
}