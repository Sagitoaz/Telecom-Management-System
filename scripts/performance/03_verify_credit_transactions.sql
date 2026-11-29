-- CREDIT-only benchmark reconciliation. Read-only; no changes to data.
-- Run after Postman stops AND all accepted operations have drained.
-- Change @perf_caller for each benchmark. Use a fresh caller ID per run.
-- Set @window_start_utc and @window_end_utc from the actual load window.
-- Leave them NULL if times were not captured: the script will not invent TPS.
-- The seed baseline is 100000 VND / version 0 per account.
-- Assumes seeded accounts are used only by CREDIT until this verification.
USE telecom_dev;
SET SESSION time_zone = '+00:00';
SET @perf_caller = 'perf-credit-run01';
SET @expected_amount = 1000;
SET @window_start_utc = NULL; -- e.g. '2026-11-29 15:00:00.000000'
SET @window_end_utc = NULL;   -- e.g. '2026-11-29 15:01:00.000000'
SET @hot_account = 'a6000005-0000-4000-8000-000000000001';
SET @window_seconds = TIMESTAMPDIFF(MICROSECOND,@window_start_utc,@window_end_utc)/1000000.0;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;

-- 1. Durable accepted operations; rejected HTTP requests have no DB row.
SELECT @perf_caller AS caller_id,
       COUNT(*) AS accepted_operations,
       COUNT(CASE WHEN status='SUCCEEDED' THEN 1 END) AS succeeded,
       COUNT(CASE WHEN status='FAILED' THEN 1 END) AS failed,
       COUNT(CASE WHEN status='PROCESSING' THEN 1 END) AS processing,
       COUNT(CASE WHEN status='PROCESSING' AND result_code='RECOVERY_EXHAUSTED' THEN 1 END) AS recovery_exhausted,
       MIN(received_at) AS first_received_utc,
       MAX(completed_at) AS last_completed_utc,
       IF(COUNT(*)>0 AND COUNT(CASE WHEN status='PROCESSING' THEN 1 END)=0,'DRAINED','NOT_READY_OR_EMPTY') AS drain_check
FROM operation_request WHERE caller_id=@perf_caller AND operation='CREDIT';

SELECT status, result_code, COUNT(*) AS operation_count
FROM operation_request WHERE caller_id=@perf_caller AND operation='CREDIT'
GROUP BY status,result_code ORDER BY status,result_code;

-- 2. Operation-to-ledger consistency. LEFT JOIN detects missing ledgers.
WITH audit AS (
    SELECT o.id, o.status, f.id AS ledger_id, f.amount_vnd,
           CASE WHEN o.status='SUCCEEDED' AND (
                f.id IS NULL OR a.id IS NULL OR o.completed_at IS NULL
                OR NOT (o.result_code <=> 'CREDIT_SUCCESS')
                OR f.source_type<>'CREDIT_TOPUP' OR f.direction<>'CREDIT'
                OR f.amount_vnd<>@expected_amount
                OR f.balance_after<>f.balance_before+f.amount_vnd
                OR f.subscriber_id<>a.subscriber_id
                OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.accountId')) <=> f.account_id)
                OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.subscriberId')) <=> f.subscriber_id)
                OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.amountVnd')) <=> CAST(f.amount_vnd AS CHAR))
                OR NOT (f.logical_key <=> CONCAT('CREDIT:',o.id))
                OR NOT (f.account_id LIKE 'a6000005-0000-4000-8000-%' OR f.account_id LIKE 'a6000006-0000-4000-8000-%')
                OR f.subscription_id IS NOT NULL OR f.subscription_cycle_id IS NOT NULL
           ) THEN 1 WHEN o.status<>'SUCCEEDED' AND f.id IS NOT NULL THEN 1 ELSE 0 END AS bad
    FROM operation_request o
    LEFT JOIN financial_transaction f ON f.operation_request_id=o.id
    LEFT JOIN service_account a ON a.id=f.account_id
    WHERE o.caller_id=@perf_caller AND o.operation='CREDIT'
)
SELECT COUNT(*) AS operations_checked,
       COUNT(CASE WHEN status='SUCCEEDED' THEN 1 END) AS succeeded_operations,
       COUNT(ledger_id) AS ledger_count,
       COUNT(DISTINCT ledger_id) AS distinct_ledger_count,
       COALESCE(SUM(amount_vnd),0) AS total_credited_vnd,
       COALESCE(SUM(bad),0) AS inconsistent_operations,
       IF(COUNT(*)>0 AND COUNT(ledger_id)=COUNT(CASE WHEN status='SUCCEEDED' THEN 1 END)
          AND COALESCE(SUM(bad),0)=0,'PASS','FAIL') AS operation_ledger_check
FROM audit;

-- 3. List anomalies for this run (expected empty result).
SELECT o.request_id,o.id AS operation_id,o.status,o.result_code,
       f.id AS ledger_id,f.account_id,f.subscriber_id,f.amount_vnd,
       f.balance_before,f.balance_after,f.direction,f.source_type,f.logical_key
FROM operation_request o
LEFT JOIN financial_transaction f ON f.operation_request_id=o.id
LEFT JOIN service_account a ON a.id=f.account_id
WHERE o.caller_id=@perf_caller AND o.operation='CREDIT' AND (
    (o.status='SUCCEEDED' AND (
      f.id IS NULL OR a.id IS NULL OR o.completed_at IS NULL
      OR NOT (o.result_code <=> 'CREDIT_SUCCESS')
      OR f.source_type<>'CREDIT_TOPUP' OR f.direction<>'CREDIT'
      OR f.amount_vnd<>@expected_amount OR f.balance_after<>f.balance_before+f.amount_vnd
      OR f.subscriber_id<>a.subscriber_id
      OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.accountId')) <=> f.account_id)
      OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.subscriberId')) <=> f.subscriber_id)
      OR NOT (JSON_UNQUOTE(JSON_EXTRACT(o.canonical_payload,'$.amountVnd')) <=> CAST(f.amount_vnd AS CHAR))
      OR NOT (f.logical_key <=> CONCAT('CREDIT:',o.id))
      OR NOT (f.account_id LIKE 'a6000005-0000-4000-8000-%' OR f.account_id LIKE 'a6000006-0000-4000-8000-%')
      OR f.subscription_id IS NOT NULL OR f.subscription_cycle_id IS NOT NULL
    )) OR (o.status<>'SUCCEEDED' AND f.id IS NOT NULL)
) ORDER BY o.id;

-- 4. Reconcile ALL seeded accounts, including accounts with no ledger.
-- This intentionally uses all ledger rows, not just the current caller,
-- so the same initial baseline remains valid across successive CREDIT runs.
WITH ledger_totals AS (
    SELECT f.account_id, COUNT(*) AS txn_count,
           SUM(CASE WHEN f.direction='CREDIT' THEN f.amount_vnd ELSE -f.amount_vnd END) AS delta_vnd,
           SUM(CASE WHEN f.direction<>'CREDIT' OR f.source_type<>'CREDIT_TOPUP'
                     OR f.balance_after<>f.balance_before+f.amount_vnd
                     OR f.subscriber_id<>a.subscriber_id
                     OR NOT (o.status <=> 'SUCCEEDED')
                     OR NOT (o.operation <=> 'CREDIT') THEN 1 ELSE 0 END) AS bad_ledger
    FROM financial_transaction f JOIN service_account a ON a.id=f.account_id
    LEFT JOIN operation_request o ON o.id=f.operation_request_id
    WHERE f.account_id LIKE 'a6000005-0000-4000-8000-%' OR f.account_id LIKE 'a6000006-0000-4000-8000-%'
    GROUP BY f.account_id
), checks AS (
    SELECT a.id,a.balance_vnd,a.version,
           100000+COALESCE(l.delta_vnd,0) AS expected_balance,
           COALESCE(l.txn_count,0) AS expected_version,
           COALESCE(l.bad_ledger,0) AS bad_ledger
    FROM service_account a LEFT JOIN ledger_totals l ON l.account_id=a.id
    WHERE a.id LIKE 'a6000005-0000-4000-8000-%' OR a.id LIKE 'a6000006-0000-4000-8000-%'
)
SELECT COUNT(*) AS seeded_accounts_checked,
       COUNT(CASE WHEN balance_vnd<>expected_balance THEN 1 END) AS balance_mismatches,
       COUNT(CASE WHEN version<>expected_version THEN 1 END) AS version_mismatches,
       COALESCE(SUM(bad_ledger),0) AS invalid_or_non_credit_ledgers,
       SUM(balance_vnd) AS actual_total_balance,
       SUM(expected_balance) AS expected_total_balance,
       SUM(expected_version) AS total_ledger_rows,
       IF(COUNT(*)=200000 AND COUNT(CASE WHEN balance_vnd<>expected_balance OR version<>expected_version OR bad_ledger<>0 THEN 1 END)=0,'PASS','FAIL') AS balance_version_check
FROM checks;

-- 5. Verify each CREDIT ledger chain. Sorting by balance_before is valid
-- ONLY for a CREDIT-only history (positive monotonic increments).
-- Do not sort by recorded_at: that timestamp is not necessarily commit order.
WITH chain AS (
    SELECT f.account_id,f.id,f.balance_before,f.balance_after,f.amount_vnd,
           LAG(f.balance_after,1,100000) OVER (PARTITION BY f.account_id ORDER BY f.balance_before,f.id) AS expected_before,
           f.direction,f.source_type
    FROM financial_transaction f
    WHERE f.account_id LIKE 'a6000005-0000-4000-8000-%' OR f.account_id LIKE 'a6000006-0000-4000-8000-%'
)
SELECT COUNT(*) AS ledger_rows_checked,
       COUNT(CASE WHEN balance_before<>expected_before OR balance_after<>balance_before+amount_vnd
                  OR direction<>'CREDIT' OR source_type<>'CREDIT_TOPUP' THEN 1 END) AS broken_chain_rows,
       IF(COUNT(*)>0 AND COUNT(CASE WHEN balance_before<>expected_before OR balance_after<>balance_before+amount_vnd
                  OR direction<>'CREDIT' OR source_type<>'CREDIT_TOPUP' THEN 1 END)=0,'PASS','FAIL') AS credit_chain_check
FROM chain;

-- 6. Hot-account concentration among completed operations, NOT sent HTTP requests.
SELECT COUNT(f.id) AS completed_credits,
       COUNT(CASE WHEN f.account_id=@hot_account THEN 1 END) AS hot_account_credits,
       ROUND(100.0*COUNT(CASE WHEN f.account_id=@hot_account THEN 1 END)/NULLIF(COUNT(f.id),0),2) AS hot_completed_pct,
       COUNT(DISTINCT f.account_id) AS distinct_accounts
FROM operation_request o JOIN financial_transaction f ON f.operation_request_id=o.id
WHERE o.caller_id=@perf_caller AND o.operation='CREDIT' AND o.status='SUCCEEDED';

SELECT id AS account_id,subscriber_id,balance_vnd,version,status
FROM service_account WHERE id=@hot_account;

-- 7. Completion throughput in the actual load window (half-open interval).
-- completed_at is the application's completion timestamp, not a DB commit clock.
-- Only rows visible after commit in this snapshot are counted.
-- Never count HTTP 202 as completion or divide drained successes by load duration.
SELECT @window_start_utc AS window_start_utc,@window_end_utc AS window_end_utc,
       @window_seconds AS window_seconds,
       COUNT(*) AS durable_success_with_ledger_all_time,
       CASE WHEN @window_seconds>0 THEN COUNT(CASE WHEN o.completed_at>=@window_start_utc AND o.completed_at<@window_end_utc THEN 1 END) END AS completed_in_window,
       CASE WHEN @window_seconds>0 THEN ROUND(COUNT(CASE WHEN o.completed_at>=@window_start_utc AND o.completed_at<@window_end_utc THEN 1 END)/@window_seconds,3) END AS completed_tps_in_window,
       CASE WHEN @window_seconds>0 THEN COUNT(CASE WHEN o.completed_at>=@window_end_utc THEN 1 END) END AS completed_after_window,
       IF(@window_seconds>0,'WINDOW_SET','SET_ACTUAL_UTC_WINDOW_TO_MEASURE_TPS') AS measurement_status
FROM operation_request o JOIN financial_transaction f ON f.operation_request_id=o.id
WHERE o.caller_id=@perf_caller AND o.operation='CREDIT' AND o.status='SUCCEEDED';

-- 8. Completion counts per UTC second (includes drain period; missing seconds = 0).
SELECT DATE_FORMAT(o.completed_at,'%Y-%m-%d %H:%i:%s') AS completed_second_utc,
       COUNT(*) AS completed_operations
FROM operation_request o JOIN financial_transaction f ON f.operation_request_id=o.id
WHERE o.caller_id=@perf_caller AND o.operation='CREDIT' AND o.status='SUCCEEDED' AND o.completed_at IS NOT NULL
GROUP BY completed_second_utc ORDER BY completed_second_utc;

COMMIT;
-- Postman RPS, sent requests, 503, latency, and actual sent hot ratio must
-- be recorded separately. A PASS above is not proof of 30 TPS for DEBIT or REGISTER_PACKAGE.
