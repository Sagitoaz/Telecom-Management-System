USE telecom_dev;
SET SESSION time_zone = '+00:00';
-- Baseline check immediately after 01+02, before any test API calls.
-- Expected PASS for each count, total 900105. After tests counts may differ.
SELECT table_name, actual_rows, expected_rows,
       IF(actual_rows=expected_rows,'PASS','FAIL') AS result
FROM (
SELECT 'customer' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM customer
UNION ALL
SELECT 'verified_document' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM verified_document
UNION ALL
SELECT 'phone_number_inventory' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM phone_number_inventory
UNION ALL
SELECT 'subscriber' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM subscriber
UNION ALL
SELECT 'service_account' AS table_name, COUNT(*) AS actual_rows, 200012 AS expected_rows FROM service_account
UNION ALL
SELECT 'service_package' AS table_name, COUNT(*) AS actual_rows, 11 AS expected_rows FROM service_package
UNION ALL
SELECT 'package_subscription' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM package_subscription
UNION ALL
SELECT 'subscription_cycle' AS table_name, COUNT(*) AS actual_rows, 100011 AS expected_rows FROM subscription_cycle
UNION ALL
SELECT 'financial_transaction' AS table_name, COUNT(*) AS actual_rows, 100011 AS expected_rows FROM financial_transaction
UNION ALL
SELECT 'operation_request' AS table_name, COUNT(*) AS actual_rows, 0 AS expected_rows FROM operation_request
) x;
SELECT SUM(actual_rows) AS total_business_rows, 900105 AS expected_rows,
       IF(SUM(actual_rows)>=500000,'PASS','FAIL') AS minimum_500k
FROM (
SELECT 'customer' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM customer
UNION ALL
SELECT 'verified_document' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM verified_document
UNION ALL
SELECT 'phone_number_inventory' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM phone_number_inventory
UNION ALL
SELECT 'subscriber' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM subscriber
UNION ALL
SELECT 'service_account' AS table_name, COUNT(*) AS actual_rows, 200012 AS expected_rows FROM service_account
UNION ALL
SELECT 'service_package' AS table_name, COUNT(*) AS actual_rows, 11 AS expected_rows FROM service_package
UNION ALL
SELECT 'package_subscription' AS table_name, COUNT(*) AS actual_rows, 100012 AS expected_rows FROM package_subscription
UNION ALL
SELECT 'subscription_cycle' AS table_name, COUNT(*) AS actual_rows, 100011 AS expected_rows FROM subscription_cycle
UNION ALL
SELECT 'financial_transaction' AS table_name, COUNT(*) AS actual_rows, 100011 AS expected_rows FROM financial_transaction
UNION ALL
SELECT 'operation_request' AS table_name, COUNT(*) AS actual_rows, 0 AS expected_rows FROM operation_request
) x;
-- Reserved ID groups (exact expected counts, useful for batch diagnostics).
SELECT LEFT(id,8) AS prefix, COUNT(*) AS rows_in_group FROM service_account GROUP BY LEFT(id,8);
SELECT LEFT(id,8) AS prefix, COUNT(*) AS rows_in_group FROM customer GROUP BY LEFT(id,8);
-- Expected zero in all anomaly counters immediately after seeding.
SELECT 'wrong_fee_link' AS check_name, COUNT(*) AS anomalies
FROM subscription_cycle cy JOIN package_subscription p ON p.id=cy.subscription_id
JOIN financial_transaction f ON f.id=cy.fee_transaction_id
JOIN service_account a ON a.id=f.account_id
WHERE NOT (f.subscription_id <=> p.id) OR f.subscriber_id<>p.subscriber_id
   OR a.subscriber_id<>p.subscriber_id OR f.source_type<>'PACKAGE_FEE'
   OR f.direction<>'DEBIT' OR f.amount_vnd<>cy.price_vnd
   OR f.balance_before-f.amount_vnd<>f.balance_after
   OR f.subscription_cycle_id IS NOT NULL
UNION ALL
SELECT 'wrong_seed_balance_or_version', COUNT(*) FROM financial_transaction f
JOIN service_account a ON a.id=f.account_id
WHERE (f.id LIKE 'a6000008-0000-4000-8000-%' OR f.id LIKE 'a7000008-0000-4000-8000-%')
  AND (a.balance_vnd<>f.balance_after OR a.version<>1)
UNION ALL
SELECT 'invalid_perf_main', COUNT(*) FROM service_account a
WHERE a.id LIKE 'a6000005-0000-4000-8000-%'
AND (a.balance_vnd<>IF(a.id='a6000005-0000-4000-8000-000000000001',50000000,5000000)
 OR a.version<>1 OR a.status<>'ACTIVE' OR a.account_type<>'MAIN' OR a.expires_at IS NOT NULL)
UNION ALL
SELECT 'invalid_perf_bonus', COUNT(*) FROM service_account a
WHERE a.id LIKE 'a6000006-0000-4000-8000-%'
AND (a.balance_vnd<>100000 OR a.version<>0 OR a.status<>'ACTIVE' OR a.account_type<>'BONUS' OR a.expires_at IS NOT NULL)
UNION ALL
SELECT 'missing_or_invalid_perf_subscription_cycle', COUNT(*)
FROM subscriber s LEFT JOIN package_subscription p ON p.subscriber_id=s.id
LEFT JOIN subscription_cycle cy ON cy.subscription_id=p.id
WHERE s.id LIKE 'a6000004-0000-4000-8000-%'
AND (p.id IS NULL OR cy.id IS NULL OR p.state<>'ACTIVE' OR p.coverage_end IS NULL
 OR p.coverage_end<=UTC_TIMESTAMP(6) OR p.coverage_end<>cy.ends_at
 OR cy.starts_at>UTC_TIMESTAMP(6) OR cy.ends_at<=UTC_TIMESTAMP(6));
-- Expected 100000 eligible MAIN targets, 100000 distinct subscribers, 100000 cycles.
SELECT COUNT(*) AS eligible_main_targets, COUNT(DISTINCT a.subscriber_id) AS distinct_subscribers,
       COUNT(DISTINCT cy.id) AS distinct_cycles
FROM service_account a JOIN package_subscription p ON p.subscriber_id=a.subscriber_id
JOIN subscription_cycle cy ON cy.subscription_id=p.id
WHERE a.id LIKE 'a6000005-0000-4000-8000-%' AND a.status='ACTIVE' AND a.balance_vnd>0
AND p.state='ACTIVE' AND p.coverage_end>UTC_TIMESTAMP(6)
AND cy.starts_at<=UTC_TIMESTAMP(6) AND cy.ends_at>UTC_TIMESTAMP(6);
-- Functional fixture map (12 rows).
SELECT c.full_name AS fixture, a.id AS account_id, a.subscriber_id,
       p.id AS subscription_id, cy.id AS cycle_id, a.balance_vnd, a.version,
       a.status AS account_status, a.expires_at, p.state, p.coverage_end,
       p.cancel_effective_at, cy.starts_at, cy.ends_at
FROM customer c JOIN subscriber s ON s.customer_id=c.id
JOIN service_account a ON a.subscriber_id=s.id JOIN package_subscription p ON p.subscriber_id=s.id
LEFT JOIN subscription_cycle cy ON cy.subscription_id=p.id
WHERE c.id LIKE 'a7000001-0000-4000-8000-%' ORDER BY c.id;
-- Hot account and example REGISTER_PACKAGE target (package 02 not yet registered for subscriber 1).
SELECT a.id AS account_id, a.subscriber_id, p.id AS subscription_id, cy.id AS cycle_id,
       a.balance_vnd, p.package_id, 'a6000010-0000-4000-8000-000000000002' AS example_new_package_id
FROM service_account a JOIN package_subscription p ON p.subscriber_id=a.subscriber_id
JOIN subscription_cycle cy ON cy.subscription_id=p.id
WHERE a.id='a6000005-0000-4000-8000-000000000001';
