package com.telecom.account.exception;

import lombok.Getter;

public class DebitRejectedException extends IllegalArgumentException {

    @Getter
    private final String code;

    public DebitRejectedException(String code, String message) {
        super(message);
        this.code = code;
    }
}