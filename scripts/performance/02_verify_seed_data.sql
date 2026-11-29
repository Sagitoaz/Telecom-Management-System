-- Read-only checks for seed V1. Run before the FIRST performance test.
-- Baseline checks intentionally fail after seeded accounts have been used.
USE telecom_dev;
SET SESSION time_zone = '+00:00';
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;

-- 1. Exact row counts (not estimated information_schema.TABLE_ROWS).
WITH counts AS (
    SELECT 'customer' AS table_name, COUNT(*) AS total_rows,
           COUNT(CASE WHEN id LIKE 'a6000001-0000-4000-8000-%' THEN 1 END) AS seed_rows, 100000 AS expected_seed FROM customer
    UNION ALL SELECT 'verified_document', COUNT(*), COUNT(CASE WHEN id LIKE 'a6000002-0000-4000-8000-%' THEN 1 END), 100000 FROM verified_document
    UNION ALL SELECT 'phone_number_inventory', COUNT(*), COUNT(CASE WHEN id LIKE 'a6000003-0000-4000-8000-%' THEN 1 END), 100000 FROM phone_number_inventory
    UNION ALL SELECT 'subscriber', COUNT(*), COUNT(CASE WHEN id LIKE 'a6000004-0000-4000-8000-%' THEN 1 END), 100000 FROM subscriber
    UNION ALL SELECT 'service_account', COUNT(*), COUNT(CASE WHEN id LIKE 'a6000005-0000-4000-8000-%' OR id LIKE 'a6000006-0000-4000-8000-%' THEN 1 END), 200000 FROM service_account
    UNION ALL SELECT 'service_package', COUNT(*), 0, 0 FROM service_package
    UNION ALL SELECT 'package_subscription', COUNT(*), 0, 0 FROM package_subscription
    UNION ALL SELECT 'operation_request', COUNT(*), 0, 0 FROM operation_request
    UNION ALL SELECT 'financial_transaction', COUNT(*), 0, 0 FROM financial_transaction
    UNION ALL SELECT 'subscription_cycle', COUNT(*), 0, 0 FROM subscription_cycle
)
SELECT table_name, total_rows, seed_rows, expected_seed,
       IF(seed_rows = expected_seed, 'PASS', 'FAIL') AS seed_count_check
FROM counts
UNION ALL
SELECT 'TOTAL (business tables)', SUM(total_rows), SUM(seed_rows), SUM(expected_seed),
       IF(SUM(seed_rows)=600000 AND SUM(total_rows)>=500000
          AND SUM(seed_rows<>expected_seed)=0,'PASS','FAIL') FROM counts;

-- 2. Check all six related rows for each expected sequence number.
-- This detects missing rows, wrong references, wrong status/type and baseline drift.
WITH digits AS (
    SELECT 0 AS d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3
    UNION ALL SELECT 4 UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7
    UNION ALL SELECT 8 UNION ALL SELECT 9
), seq AS (
    SELECT 1+a.d+10*b.d+100*c.d+1000*d.d+10000*e.d AS n
    FROM digits a CROSS JOIN digits b CROSS JOIN digits c CROSS JOIN digits d CROSS JOIN digits e
), checks AS (
    SELECT q.n,
       IF(c.id IS NOT NULL AND c.full_name=CONCAT('PERF_CUSTOMER_',LPAD(q.n,6,'0')),0,1) AS bad_customer,
       IF(v.id IS NOT NULL AND v.customer_id=c.id AND v.document_type='CCCD'
          AND v.normalized_number=CONCAT('990000',LPAD(q.n,6,'0'))
          AND v.verification_ref=CONCAT('PERF-SEED-V1-',LPAD(q.n,6,'0')),0,1) AS bad_document,
       IF(p.id IS NOT NULL AND p.msisdn=CONCAT('0998',LPAD(q.n,6,'0'))
          AND p.status='ASSIGNED' AND p.assigned_at IS NOT NULL
          AND p.random_key>=0 AND p.random_key<1,0,1) AS bad_phone,
       IF(s.id IS NOT NULL AND s.customer_id=c.id AND s.phone_number_id=p.id AND s.status='ACTIVE',0,1) AS bad_subscriber,
       IF(m.id IS NOT NULL AND m.subscriber_id=s.id AND m.account_type='MAIN'
          AND m.status='ACTIVE' AND m.balance_vnd=100000 AND m.version=0 AND m.expires_at IS NULL,0,1) AS bad_main,
       IF(b.id IS NOT NULL AND b.subscriber_id=s.id AND b.account_type='BONUS'
          AND b.status='ACTIVE' AND b.balance_vnd=100000 AND b.version=0 AND b.expires_at IS NULL,0,1) AS bad_bonus
    FROM seq q
    LEFT JOIN customer c ON c.id=CONCAT('a6000001-0000-4000-8000-',LPAD(q.n,12,'0'))
    LEFT JOIN verified_document v ON v.id=CONCAT('a6000002-0000-4000-8000-',LPAD(q.n,12,'0'))
    LEFT JOIN phone_number_inventory p ON p.id=CONCAT('a6000003-0000-4000-8000-',LPAD(q.n,12,'0'))
    LEFT JOIN subscriber s ON s.id=CONCAT('a6000004-0000-4000-8000-',LPAD(q.n,12,'0'))
    LEFT JOIN service_account m ON m.id=CONCAT('a6000005-0000-4000-8000-',LPAD(q.n,12,'0'))
    LEFT JOIN service_account b ON b.id=CONCAT('a6000006-0000-4000-8000-',LPAD(q.n,12,'0'))
)
SELECT COUNT(*) AS expected_subscribers_checked,
       SUM(bad_customer) AS bad_customers, SUM(bad_document) AS bad_documents,
       SUM(bad_phone) AS bad_phones, SUM(bad_subscriber) AS bad_subscribers,
       SUM(bad_main) AS bad_main_accounts, SUM(bad_bonus) AS bad_bonus_accounts,
       IF(SUM(bad_customer+bad_document+bad_phone+bad_subscriber+bad_main+bad_bonus)=0,'PASS','FAIL') AS baseline_check
FROM checks;

-- 3. Batch coverage, useful if seed was interrupted. Each full batch = 5000 each.
SELECT FLOOR((CAST(RIGHT(id,12) AS UNSIGNED)-1)/5000)+1 AS batch_no,
       MIN(CAST(RIGHT(id,12) AS UNSIGNED)) AS first_no,
       MAX(CAST(RIGHT(id,12) AS UNSIGNED)) AS last_no,
       COUNT(*) AS account_count
FROM service_account
WHERE id LIKE 'a6000005-0000-4000-8000-%' OR id LIKE 'a6000006-0000-4000-8000-%'
GROUP BY batch_no ORDER BY batch_no;

-- 4. Seed opening balances; expected 100000 each, total 20,000,000,000 VND.
SELECT account_type, COUNT(*) AS accounts, MIN(balance_vnd) AS min_balance,
       MAX(balance_vnd) AS max_balance, SUM(balance_vnd) AS total_balance,
       SUM(version<>0) AS nonzero_versions
FROM service_account
WHERE id LIKE 'a6000005-0000-4000-8000-%' OR id LIKE 'a6000006-0000-4000-8000-%'
GROUP BY account_type;

-- 5. There should be no ledger on these seeded accounts BEFORE the first test.
SELECT COUNT(*) AS seed_ledger_count_before_test,
       IF(COUNT(*)=0,'PASS','FAIL') AS no_prior_transactions
FROM financial_transaction
WHERE account_id LIKE 'a6000005-0000-4000-8000-%' OR account_id LIKE 'a6000006-0000-4000-8000-%';

-- 6. Hot account: copy this accountId/subscriberId into Postman.
SELECT a.id AS accountId, a.subscriber_id AS subscriberId, a.balance_vnd, a.version
FROM service_account a WHERE a.id='a6000005-0000-4000-8000-000000000001';

-- 7. Sample distributed account list. Export result grid as CSV if needed.
SELECT a.id AS accountId, a.subscriber_id AS subscriberId
FROM service_account a JOIN subscriber s ON s.id=a.subscriber_id
WHERE a.id LIKE 'a6000005-0000-4000-8000-%'
  AND a.id <> 'a6000005-0000-4000-8000-000000000001'
  AND a.account_type='MAIN' AND a.status='ACTIVE' AND s.status='ACTIVE'
ORDER BY a.id LIMIT 10000;

COMMIT;
