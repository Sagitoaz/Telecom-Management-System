package com.telecom.account.exception;

import java.sql.SQLException;

public class RetryableDebitException extends SQLException {

    public RetryableDebitException(SQLException cause) {
        super(
                cause.getMessage(),
                cause.getSQLState(),
                cause.getErrorCode(),
                cause
        );
    }
}