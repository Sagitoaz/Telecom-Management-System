-- MySQL 8.0 / telecom_dev. Run ONLY after functional tests finish.
-- Run in mysql client (source command), without --force.
-- 100,000 synthetic customers, documents, numbers, subscribers;
-- 200,000 accounts (MAIN and BONUS), opening balance 100,000 VND each.
-- No existing rows are updated/deleted; no FK or CHECK is disabled.
-- Each batch of 5,000 subscribers = 30,000 rows in one transaction.
-- On failure, current batch rolls back; earlier committed batches remain.
-- Resume only after inspecting file 02: edit @seed_first to the first
-- missing batch (1, 5001, 10001, ...). Do NOT blindly rerun from 1.
-- If a failed run leaves the routine behind, inspect it and explicitly
-- DROP PROCEDURE telecom_dev.seed_perf_credit_v1 before resuming.
-- Requires CREATE ROUTINE / ALTER ROUTINE / EXECUTE privileges.
USE telecom_dev;
SET SESSION time_zone = '+00:00';
SET @seed_first = 1;

DELIMITER $$
CREATE PROCEDURE seed_perf_credit_v1(IN p_first INT)
BEGIN
    DECLARE v_first INT;
    DECLARE v_last INT;
    DECLARE v_now DATETIME(6);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        DROP TEMPORARY TABLE IF EXISTS tmp_perf_seed_seq_v1;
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

    CREATE TEMPORARY TABLE tmp_perf_seed_seq_v1 (
        n INT NOT NULL PRIMARY KEY
    ) ENGINE=InnoDB;
    INSERT INTO tmp_perf_seed_seq_v1 (n)
    WITH digits AS (
        SELECT 0 AS d UNION ALL SELECT 1 UNION ALL SELECT 2
        UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
        UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9
    )
    SELECT 1 + a.d + 10*b.d + 100*c.d + 1000*d.d + 10000*e.d
    FROM digits a CROSS JOIN digits b CROSS JOIN digits c
    CROSS JOIN digits d CROSS JOIN digits e;

    SET v_first = p_first;
    WHILE v_first <= 100000 DO
        SET v_last = LEAST(v_first + 4999, 100000);
        SET v_now = UTC_TIMESTAMP(6);
        START TRANSACTION;

        INSERT INTO customer
            (id, full_name, birth_date, address, occupation, contact, created_at)
        SELECT CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('PERF_CUSTOMER_', LPAD(n,6,'0')),
               DATE_ADD('1980-01-01', INTERVAL MOD(n, 10958) DAY),
               'Synthetic performance test data', 'Test occupation', NULL, v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO verified_document
            (id, customer_id, document_type, normalized_number,
             verification_ref, verified_at, created_at)
        SELECT CONCAT('a6000002-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               'CCCD', CONCAT('990000', LPAD(n,6,'0')),
               CONCAT('PERF-SEED-V1-', LPAD(n,6,'0')), v_now, v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO phone_number_inventory
            (id, msisdn, status, random_key, created_at, assigned_at)
        SELECT CONCAT('a6000003-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('0998', LPAD(n,6,'0')), 'ASSIGNED', RAND(), v_now, v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO subscriber
            (id, customer_id, phone_number_id, status, activated_at)
        SELECT CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000001-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000003-0000-4000-8000-', LPAD(n,12,'0')),
               'ACTIVE', v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO service_account
            (id, subscriber_id, account_type, balance_vnd, expires_at,
             status, version, created_at)
        SELECT CONCAT('a6000005-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               'MAIN', 100000, NULL, 'ACTIVE', 0, v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        INSERT INTO service_account
            (id, subscriber_id, account_type, balance_vnd, expires_at,
             status, version, created_at)
        SELECT CONCAT('a6000006-0000-4000-8000-', LPAD(n,12,'0')),
               CONCAT('a6000004-0000-4000-8000-', LPAD(n,12,'0')),
               'BONUS', 100000, NULL, 'ACTIVE', 0, v_now
        FROM tmp_perf_seed_seq_v1 WHERE n BETWEEN v_first AND v_last;

        COMMIT;
        SELECT v_first AS committed_from, v_last AS committed_to,
               (v_last-v_first+1)*6 AS rows_inserted;
        SET v_first = v_last + 1;
    END WHILE;
    DROP TEMPORARY TABLE tmp_perf_seed_seq_v1;
END$$
DELIMITER ;

CALL seed_perf_credit_v1(@seed_first);
DROP PROCEDURE seed_perf_credit_v1;

-- Run 02_verify_seed_data.sql next. Do not benchmark before verification.
