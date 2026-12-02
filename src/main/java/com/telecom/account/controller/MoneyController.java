package com.telecom.account.controller;

import com.telecom.account.dto.CreditRequest;
import com.telecom.account.dto.DebitRequest;
import com.telecom.account.service.MoneyService;
import com.telecom.operations.dto.OperationResult;
import com.telecom.security.HeaderIdentityResolver;
import jakarta.validation.Valid;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.sql.SQLException;
import java.util.UUID;

@RestController
@RequestMapping("/api/v1/accounts")
public class MoneyController {

    private final MoneyService moneyService;
    private final HeaderIdentityResolver callerIdentityResolver;

    public MoneyController(MoneyService moneyService, HeaderIdentityResolver callerIdentityResolver) {
        this.moneyService = moneyService;
        this.callerIdentityResolver = callerIdentityResolver;
    }

    @PostMapping("/{accountId}/credits")
    public ResponseEntity<OperationResult> creditMoney(
            @PathVariable UUID accountId,
            @Valid @RequestBody CreditRequest request
    ) throws SQLException {
        String callerId = callerIdentityResolver.resolve();

        OperationResult result = moneyService.creditMoney(
                accountId,
                request,
                callerId
        );

        return ResponseEntity.ok(result);
    }

    @PostMapping("/{accountId}/debits")
    public ResponseEntity<OperationResult> debitMoney(
            @PathVariable UUID accountId,
            @Valid @RequestBody DebitRequest request
    ) throws SQLException {

        String callerId = callerIdentityResolver.resolve();

        OperationResult result = moneyService.debitMoney(
                accountId,
                request,
                callerId
        );

        return ResponseEntity.ok(result);
    }
}
