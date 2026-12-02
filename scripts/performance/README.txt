TELECOM SQL SEED / MySQL 8.0 / telecom_dev

Extract these files into scripts/performance. Stop Spring Boot and all test clients; keep Docker MySQL running. Run from project root in PowerShell. Flyway V1 must already be successful.

Use docker cp, then run MySQL in batch mode (no --force). Each command prompts for the telecom password. Run commands individually; stop if $LASTEXITCODE is nonzero.
$cid = docker compose ps -q mysql
docker compose exec mysql mkdir -p /tmp/telecom-seed
Get-ChildItem .\scripts\performance\*.sql | ForEach-Object { docker cp $_.FullName "${cid}:/tmp/telecom-seed/$($_.Name)" }

docker compose exec mysql sh -c 'mysql -u telecom -p telecom_dev < /tmp/telecom-seed/01_seed_functional_data.sql'
docker compose exec mysql sh -c 'mysql -u telecom -p telecom_dev < /tmp/telecom-seed/02_seed_performance_data.sql'
docker compose exec mysql sh -c 'mysql -u telecom -p telecom_dev < /tmp/telecom-seed/03_verify_seed_data.sql'

Later, only when needed, restore functional fixtures:
docker compose exec mysql sh -c 'mysql -u telecom -p telecom_dev < /tmp/telecom-seed/04_reset_functional_data.sql'

If mysql reports an error, stop. Do not run the next seed. A failed batch is rolled back; earlier successful batches remain. Only resume 02 by editing @seed_first to the next confirmed missing batch, then copy the file again. Do not blindly rerun. The scripts create/drop uniquely named stored procedures; CREATE ROUTINE, ALTER ROUTINE and EXECUTE privileges are needed. No FK disabling.

Expected total 900105 business rows (900010 performance + 95 functional), excludes Flyway. 03 is a baseline check, run before API calls. All anomaly counts should be 0. Data is synthetic and dates are relative to DB UTC; functional and performance validity is time-limited. Run 04 only to restore functional fixtures; never as part of first import. All functional CREDIT/DEBIT calls must use X-Caller-Id starting IT-; reserve it for those tests. Do not use it in performance tests. 04 deletes these operation records and fixture ledger, then rebuilds the 12 fixtures atomically. Performance rows are not reset. Stop all app/test processes first.

This bundle was statically checked against the supplied V1 migration; not executed against a MySQL server here. The 95 fixtures include intentional invalid business states. Do not use on production. All files are UTF-8.
