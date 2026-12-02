package com.telecom.model;

public record RequestResult(
        MoneyTestRequest request, int statusCode, String businessStatus,
        String resultCode, String correlationId, String transactionId,
        long financialAmount, long balanceBefore, long balanceAfter,
        String financialAccountId, long latencyNanos, long transactionNanos,
        int attempts, long startedNanos, long completedNanos, String errorMessage
) {
    public boolean isSuccess() {
        return statusCode == 200 && "SUCCEEDED".equals(businessStatus) && errorMessage == null;
    }

    public boolean isExpectedFailure(String operation) {
        String expectedCode = operation.equals("CREDIT") ? "CREDIT_REJECT" : "INSUFFICIENT_BALANCE";
        return request.expectedFailure() && statusCode == 200 && "FAILED".equals(businessStatus)
                && expectedCode.equals(resultCode) && errorMessage == null;
    }

    public boolean isTechnicalError() {
        return errorMessage != null || statusCode != 200
                || !("SUCCEEDED".equals(businessStatus) || "FAILED".equals(businessStatus));
    }

    public boolean isCorrectSuccess(String operation) {
        return !request.expectedFailure() && isSuccess() && (operation + "_SUCCESS").equals(resultCode);
    }
}
