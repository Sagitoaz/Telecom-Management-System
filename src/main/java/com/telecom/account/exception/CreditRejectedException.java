package com.telecom.account.exception;

import lombok.Getter;

public class CreditRejectedException extends IllegalArgumentException{

    @Getter
    private final String code;

    public CreditRejectedException(String code, String message) {
        super(message);
        this.code = code;
    }

}
