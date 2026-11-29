<#
.SYNOPSIS
  Chạy toàn bộ bộ kiểm thử tự động module CREDIT bằng MỘT lệnh.

.DESCRIPTION
  * Dùng DB riêng telecom_credit_it (cùng container MySQL, KHÔNG đụng telecom_dev) và instance riêng ở cổng 18080
    (KHÔNG đụng ứng dụng đang chạy ở 8080 / IntelliJ).
  * Build từ bản sao source trong %TEMP%\telecom-credit-it\ws (không ghi vào target/ của repo).
  * Không sửa production source; không docker compose down -v; không DROP DATABASE.
  * Không chạy benchmark/TPS/500K bản ghi.
  * Bằng chứng ghi vào Testing-Evidence/<nhóm>/<TestId>_*.{json,txt,log}; kết quả tổng hợp:
      Testing-Evidence/CREDIT_TEST_RESULTS.csv, CREDIT_TEST_DETAILS.md, _results.json.

.PARAMETER Groups
  Nhóm cần chạy: JUNIT (white-box), A (validation/idempotency), B (concurrency), C (transaction/retry),
  D (recovery), E (admission/backpressure), Z (bất biến toàn cục). Mặc định: tất cả.

.PARAMETER SkipBuild
  Bỏ qua bước mvn package (dùng jar đã có trong workspace).

.EXAMPLE
  pwsh -File scripts/testing/run-credit-integration-tests.ps1
  pwsh -File scripts/testing/run-credit-integration-tests.ps1 -Groups A,B -SkipBuild
#>
param(
    [string[]]$Groups = @('JUNIT', 'A', 'B', 'C', 'D', 'E', 'Z'),
    [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'
$Groups = @($Groups | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ })   # hỗ trợ -Groups A,B qua pwsh -File
$script:MergeExisting = (@('JUNIT','A','B','C','D','E','Z') | Where-Object { $Groups -notcontains $_ }).Count -gt 0   # chạy một phần => trộn kết quả cũ
$here = $PSScriptRoot
. (Join-Path $here 'lib\CreditTestLib.ps1')
. (Join-Path $here 'lib\JUnitPhase.ps1')
foreach ($f in 'A-Functional', 'B-Concurrency', 'C-TxRetry', 'D-Recovery', 'E-Admission', 'Z-Global') {
    $p = Join-Path $here "tests\$f.ps1"; if (Test-Path $p) { . $p }
}

$overall = [Diagnostics.Stopwatch]::StartNew()
try {
    Import-DotEnv
    Write-Host "== CREDIT integration tests · run $($script:Cfg.RunId) ==" -ForegroundColor Cyan

    # ---- Preflight
    $health = (& docker inspect -f '{{.State.Health.Status}}' $script:Cfg.Container 2>&1)
    if ("$health".Trim() -ne 'healthy') { throw "BLOCKED: container MySQL '$($script:Cfg.Container)' không healthy ($health)" }
    $env:MYSQL_PWD = $script:Secrets.MYSQL_ROOT_PASSWORD
    try {
        "CREATE DATABASE IF NOT EXISTS $($script:Cfg.Db) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci; GRANT ALL PRIVILEGES ON $($script:Cfg.Db).* TO '$($script:Secrets.DB_USERNAME)'@'%';" |
            & docker exec -i -e MYSQL_PWD $script:Cfg.Container mysql -uroot 2>&1 | Where-Object { $_ -notmatch 'Warning' } | Out-Null
    }
    finally { $env:MYSQL_PWD = $null }
    $sess = (Invoke-MySql -NoLog -Raw -Sql "SELECT @@transaction_isolation AS iso, @@version AS ver, @@innodb_lock_wait_timeout AS lock_wait;" -Database '')
    Write-Host "MySQL: $($sess -replace "`n", ' | ')"
    if (Test-NetConnection -ComputerName 127.0.0.1 -Port $script:Cfg.AppPort -InformationLevel Quiet -WarningAction SilentlyContinue) { throw "BLOCKED: cổng $($script:Cfg.AppPort) đang bị chiếm; không phải instance test của bộ này." }

    if (-not $SkipBuild) { Write-Host 'Build jar trong workspace...'; $jar = Build-TestJar; Write-Host "  -> $jar" }
    else { Initialize-Workspace }

    # Dọn operation PROCESSING còn sót từ lần chạy trước (chỉ DB test)
    $stale = Close-OpenTestOps -Where 'retry_at IS NOT NULL'
    if ($stale) { Write-Host "  (đóng $stale operation PROCESSING còn sót từ lần chạy trước trong DB test)" -ForegroundColor DarkGray }

    # ---- JUnit (white-box) khi app tắt
    if ($Groups -contains 'JUNIT') { Invoke-JUnitPhase }

    # ---- Black-box trên instance test
    $needApp = @('A', 'B', 'C', 'D', 'E', 'Z') | Where-Object { $Groups -contains $_ }
    if ($needApp) {
        Write-Host '--- Khởi động instance test (cổng 18080, lock-wait-timeout=2s) ---' -ForegroundColor Cyan
        $null = Start-TestApp -Tag 'main'
        Write-Host "  instance PID=$($script:App.Process.Id); log: $($script:App.LogFile)"
        $workers = Get-LogMatches 'Started \d+ money workers'
        Write-Host "  $($workers -join '')" -ForegroundColor DarkGray
        if ($Groups -contains 'A') { Write-Host '--- Nhóm A: Validation / Business / Idempotency ---' -ForegroundColor Cyan; Invoke-GroupA }
        if ($Groups -contains 'B') { Write-Host '--- Nhóm B: Concurrency ---' -ForegroundColor Cyan; Invoke-GroupB }
        if ($Groups -contains 'C') { Write-Host '--- Nhóm C: Transaction / Timeout / Retry ---' -ForegroundColor Cyan; Invoke-GroupC }
        if ($Groups -contains 'E') { Write-Host '--- Nhóm E: Admission control / Backpressure ---' -ForegroundColor Cyan; Invoke-GroupE }
        if ($Groups -contains 'D') { Write-Host '--- Nhóm D: Recovery (có restart/crash instance test) ---' -ForegroundColor Cyan; Invoke-GroupD }
        if ($Groups -contains 'C') { Invoke-SchedulerBlockingCheck; Invoke-ConnectionReleaseCheck }
        if ($Groups -contains 'Z') { Write-Host '--- Bất biến toàn cục ---' -ForegroundColor Cyan; Invoke-GroupZ }
    }
}
catch {
    Write-Host "LỖI HẠ TẦNG: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkRed
    $script:InfraError = $_.Exception.Message
}
finally {
    Close-AllSqlSessions
    try { if ($script:App -and -not $script:App.Process.HasExited) { $null = Stop-TestAppGraceful -TimeoutSec 40; if (-not $script:App.Process.HasExited) { Stop-TestApp } } } catch {}
    # Đảm bảo không còn transaction/lock của test
    try {
        $left = Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM information_schema.INNODB_TRX"
        Write-Host "INNODB_TRX còn mở khi kết thúc: $left" -ForegroundColor DarkGray
    } catch {}
    if ($script:Results.Count) { Write-Results }
    $overall.Stop()
    $by = $script:Results | Group-Object Status
    Write-Host ''
    Write-Host ("== TỔNG KẾT: {0} test case · {1} · {2:N0}s ==" -f $script:Results.Count, (($by | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' '), $overall.Elapsed.TotalSeconds) -ForegroundColor Cyan
    Write-Host "CSV: $($script:Cfg.Evidence)\CREDIT_TEST_RESULTS.csv"
}
$fail = @($script:Results | Where-Object { $_.Status -in 'FAIL', 'BLOCKED' }).Count
if ($script:InfraError) { exit 2 } elseif ($fail) { exit 1 } else { exit 0 }

