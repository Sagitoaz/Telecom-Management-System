-- 900,010 performance rows (100,000 subscribers), 20 batches of 5,000.
-- Run once after 01, Spring Boot stopped. No FK/CHECK disabling.
-- Each successful batch commits; on error inspect 03 and prior committed_from/to.
-- Resume ONLY after confirming prior batches complete: set @seed_first to next batch.
-- MySQL CLI without --force; routines need CREATE ROUTINE, ALTER ROUTINE, EXECUTE.
-- MAIN balance after fee: 5,000,000; hot account n=1: 50,000,000. BONUS: 100,000.
-- Cycles: start yesterday, end in 29 days. Each subscriber has one of 10 packages.
USE telecom_dev;
SET SESSION time_zone = '+00:00';
SET @seed_first = 1;

DROP PROCEDURE IF EXISTS seed_perf_money_v2;
DELIMITER $$
CREATE PROCEDURE seed_perf_money_v2(IN p_first INT)
BEGIN
    DECLARE v_first INT;
    DECLARE v_last INT;
    DECLARE v_now DATETIME(6);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        DROP TEMPORARY TABLE IF EXISTS tmp_perf_money_seq_v2;
        RESIGNAL;
    END;

    IF p_first IS NULL OR p_first < 1 OR p_first > 100000
       OR MOD(p_first - 1, 5000) <> 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid first batch';
    END IF;

    -- Protect synthetic document range against existing non-seed rows.
    IF EXISTS (
        SELECT 1 FROM verified_document
        WHERE document_type = 'CCCD'
          AND normalized_number BETWEEN '990000000001' AND '990000100000'
          AND CHAR_LENGTH(normalized_number) = 12
          AND id NOT LIKE 'a6000002-0000-4000-8000-%'
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Synthetic CCCD range already in use';
    END IF;

    CREATE TEMPORARY TABLE tmp_perf_money_seq_v2 (
        n INT NOT NULL PRIMARY KEY
    ) ENGINE=InnoDB;
    INSERT INTO tmp_perf_money_seq_v2 (n)
    WITH digits AS (
        SELECT 0 AS d UNION ALL SELECT 1 UNION ALL SELECT 2
        UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
        UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9
    )
    SELECT 1 + a.d + 10*b.d + 100*c.d + 1000*d.d + 10000*e.d
    FROM digits a CROSS JOIN digits b CROSS JOIN digits c
    CROSS JOIN digits d CROSS JOIN digits e;

    IF (SELECT COUNT(*) FROM customer WHERE id LIKE 'a6000001-0000-4000-8000-%') <> p_first - 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Wrong first batch; inspect existing performance seed rows';
    END IF;
    IF (SELECT COUNT(*) FROM service_package WHERE id LIKE 'a6000010-0000-4000-8000-%') <> IF(p_first = 1, 0, 10) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unexpected performance catalog count';
    END IF;
    SET v_first = p_first;
    WHILE v_first <= 100000 DO
        SET v_last = LEAST(v_first + 4999, 100000);
        SET v_now = UTC_TIMESTAMP(6);
        START TRANSACTION;

        IF v_first = 1 THEN
            INSERT INTO service_package
                (id, code, name, catalog_version, price_vnd, duration_days,
                 sale_status, grandfather_renewal, created_at, updated_at)
            SELECT CONCAT('a6000010-0000-4000-8000-', LPAD(n,12,'0')),
                   CONCAT('PERF-PKG-', LPAD(n,2,'0')),
                   CONCAT('Synthetic performance package ', n),
                   1, n * 10000, 30, 'ON_SALE', FALSE,
                   DATE_SUB(v_now, INTERVAL 60 DAY), DATE_SUB(v_now, INTERVAL 60 DAY)
            FROM tmp_perf_money_seq_v2 WHERE n BETWEEN 1 AND 10;
        END IF;

        INSERT INTO customer
            (id, full_name, birth_date, address, occupation, contact, created_at)
        SELECT CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('PERF_CUSTOMER_', LPAD(n,6,'0')),
               DATE_ADD('1980-01-01', INTERVAL MOD(n, 10958) DAY),
               'Synthetic performance test data', 'Test occupation', NULL, DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO verified_document
            (id, customer_id, document_type, normalized_number,
             verification_ref, verified_at, created_at)
        SELECT CONCAT('a6000002-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               'CCCD', CONCAT('990000', LPAD(n,6,'0')),
               CONCAT('PERF-SEED-V1-', LPAD(n,6,'0')), DATE_SUB(v_now, INTERVAL 60 DAY), DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO phone_number_inventory
            (id, msisdn, status, random_key, created_at, assigned_at)
        SELECT CONCAT('a6000003-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('0998', LPAD(n,6,'0')), 'ASSIGNED', RAND(), DATE_SUB(v_now, INTERVAL 60 DAY), DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO subscriber
            (id, customer_id, phone_number_id, status, activated_at)
        SELECT CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000003-0000-4000-8000-', LPAD(n,12,'0')),
               'ACTIVE', DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO service_account
            (id, subscriber_id, account_type, balance_vnd, expires_at,
             status, version, created_at)
        SELECT CONCAT('a6000005-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               'MAIN', IF(n=1, 50000000, 5000000), NULL, 'ACTIVE', 1, DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO service_account
            (id, subscriber_id, account_type, balance_vnd, expires_at,
             status, version, created_at)
        SELECT CONCAT('a6000006-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               'BONUS', 100000, NULL, 'ACTIVE', 0, DATE_SUB(v_now, INTERVAL 60 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO package_subscription
            (id, subscriber_id, package_id, version, state, coverage_end, auto_renew,
             cancel_effective_at, cancel_accepted_at, created_at, updated_at)
        SELECT CONCAT('a6000007-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000010-0000-4000-8000-', LPAD(1+MOD(n-1,10),12,'0')),
               0, 'ACTIVE', DATE_ADD(v_now, INTERVAL 29 DAY), FALSE,
               NULL, NULL, DATE_SUB(v_now, INTERVAL 1 DAY), DATE_SUB(v_now, INTERVAL 1 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO financial_transaction
            (id, operation_request_id, account_id, subscriber_id, subscription_id,
             subscription_cycle_id, source_type, direction, amount_vnd, balance_before,
             balance_after, recorded_at, eligibility_checked_at, logical_key)
        SELECT CONCAT('a6000008-0000-4000-8000-', LPAD(n,12,'0')), NULL,
               CONCAT('a6000005-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000007-0000-4000-8000-', LPAD(n,12,'0')), NULL,
               'PACKAGE_FEE', 'DEBIT', (1+MOD(n-1,10))*10000,
               IF(n=1,50000000,5000000)+(1+MOD(n-1,10))*10000,
               IF(n=1,50000000,5000000), DATE_SUB(v_now, INTERVAL 1 DAY),
               DATE_SUB(v_now, INTERVAL 1 DAY), CONCAT('PERF-SEED-FEE:', LPAD(n,6,'0'))
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO subscription_cycle
            (id, subscription_id, cycle_key, starts_at, ends_at, price_vnd,
             duration_days, catalog_version, fee_transaction_id, created_at)
        SELECT CONCAT('a6000009-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000007-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('PERF-CYCLE-', LPAD(n,6,'0')), DATE_SUB(v_now, INTERVAL 1 DAY),
               DATE_ADD(v_now, INTERVAL 29 DAY), (1+MOD(n-1,10))*10000, 30, 1,
               CONCAT('a6000008-0000-4000-8000-', LPAD(n,12,'0')), DATE_SUB(v_now, INTERVAL 1 DAY)
        FROM tmp_perf_money_seq_v2 WHERE n BETWEEN v_first AND v_last;

        COMMIT;
        SELECT v_first AS committed_from, v_last AS committed_to,
               (v_last-v_first+1)*9 + IF(v_first=1,10,0) AS rows_inserted;
        SET v_first = v_last + 1;
    END WHILE;
    DROP TEMPORARY TABLE tmp_perf_money_seq_v2;
END$$
DELIMITER ;

CALL seed_perf_money_v2(@seed_first);
DROP PROCEDURE seed_perf_money_v2;

