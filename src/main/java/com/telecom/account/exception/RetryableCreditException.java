package com.telecom.account.exception;

import java.sql.SQLException;

public class RetryableCreditException extends SQLException {

    public RetryableCreditException(SQLException cause) {
        super(
                cause.getMessage(),
                cause.getSQLState(),
                cause.getErrorCode(),
                cause
        );
    }
}