# Chạy JUnit integration test (MySQL thật) bằng Maven trong workspace sao chép, rồi chuyển kết quả surefire thành Test Case.
# Chạy khi instance test ĐANG TẮT (để scheduler của app không nhặt các operation do test dựng).

$script:JUnitMeta = [ordered]@{
    'RC03'  = @{ Group = 'RETRY'; Title = 'Hai Worker không cùng giành được một lease còn hiệu lực (40 vòng, 2 thread/2 connection)'
        Objective = 'Chứng minh UPDATE điều kiện trong tryAcquireRecoveyLease là nguyên tử: đúng một worker thắng.'
        Pre = 'DB telecom_credit_it; mỗi vòng một operation PROCESSING mới (retry_at<=now, chưa có lease).'
        Input = 'W1 và W2 gọi OperationRequestDAO.tryAcquireRecoveyLease đồng thời qua CyclicBarrier (40 vòng).'
        Steps = '1) Tạo operation. 2) Hai thread cùng giành lease. 3) Đọc attempt_count/fence/lease_owner.'
        Expected = 'Mỗi vòng đúng 1 worker nhận fence=1, attempt_count=1, lease_owner = worker thắng; không vòng nào cả hai thắng hoặc không ai thắng.' }
    'RC03b' = @{ Group = 'RETRY'; Title = 'Lease hết hạn thì Worker khác giành được (fence tăng), lease còn hạn thì không'
        Objective = 'Chứng minh quyền thực thi chuyển giao đúng sau khi lease hết hạn.'
        Pre = 'Operation PROCESSING đã được W1 giành lease (fence=1).'
        Input = 'W2 giành khi lease còn hạn; mô phỏng hết hạn bằng SQL; W2 giành lại.'
        Steps = '1) W1 giành. 2) W2 giành (kỳ vọng null). 3) UPDATE lease_until/retry_at về quá khứ (MÔ PHỎNG thời gian). 4) W2 giành.'
        Expected = 'Bước 2: null. Bước 4: fence=2, attempt_count=2, lease_owner=W2.' }
    'RC04a' = @{ Group = 'RETRY'; Title = 'Fencing: Worker cũ (khác owner, fence cũ) không được cập nhật tiền'
        Objective = 'MoneyService.recoverCredit với fence cũ phải bị từ chối, không đổi số dư/ledger; worker hợp lệ vẫn hoàn tất đúng một lần.'
        Pre = 'Account ACTIVE 5.000; W1 giành lease (fence=1), hết hạn (mô phỏng), W2 giành lại (fence=2).'
        Input = 'recoverCredit(op, W1, fence=1) rồi recoverCredit(op, W2, fence=2); amount=1.000.'
        Steps = '1) Gọi bằng W1/fence 1. 2) Kiểm DB. 3) Gọi bằng W2/fence 2. 4) Kiểm DB.'
        Expected = 'Bước 1: IllegalStateException "Worker has lost execution right"; balance=5.000, ledger=0. Bước 3: SUCCEEDED, balance=6.000, ledger=1, lease_owner/lease_until/retry_at = NULL.' }
    'RC04b' = @{ Group = 'RETRY'; Title = 'Fencing: cùng workerId nhưng fence cũ cũng bị từ chối'
        Objective = 'Fence token (không chỉ lease_owner) quyết định quyền ghi tiền.'
        Pre = 'Account 5.000; WX giành lease (fence=1), hết hạn, WX giành lại (fence=2).'
        Input = 'recoverCredit(op, WX, 1) rồi recoverCredit(op, WX, 2).'
        Steps = '1) Gọi fence 1. 2) Kiểm DB. 3) Gọi fence 2. 4) Kiểm DB.'
        Expected = 'Fence 1 bị từ chối, không đổi tiền; fence 2 hoàn tất đúng một lần (balance=6.000, ledger=1).' }
    'RC04c' = @{ Group = 'RETRY'; Title = 'Fencing: Worker có lease đã hết hạn (chưa ai giành lại) không được ghi tiền'
        Objective = 'hasExecutionRight yêu cầu lease_until > now.'
        Pre = 'Account 5.000; W1 giành lease rồi lease hết hạn (mô phỏng).'
        Input = 'recoverCredit(op, W1, 1).'
        Steps = '1) Gọi recoverCredit. 2) Kiểm DB.'
        Expected = 'IllegalStateException "Worker has lost execution right"; balance=5.000; ledger=0; operation vẫn PROCESSING.' }
    'RC05'  = @{ Group = 'RETRY'; Title = 'attempt_count, Exponential Backoff (60/120/240/480/900s), ngân sách 8 lần và RECOVERY_EXHAUSTED'
        Objective = 'Kiểm chứng SQL backoff, giới hạn recovery và đánh dấu RECOVERY_EXHAUSTED + xoá retry_at/lease.'
        Pre = 'Operation PROCESSING mới; thời gian trôi được mô phỏng bằng SQL trước mỗi lần giành lease.'
        Input = '8 lần giành lease liên tiếp, sau đó lần thứ 9 và markExhaustedCredits.'
        Steps = '1) Lặp i=1..8: mô phỏng hết hạn, giành lease, đọc attempt_count/fence/retry_at. 2) Lần 9. 3) findRecoverableCredits. 4) markExhaustedCredits. 5) hasExecutionRight(fence=8).'
        Expected = 'attempt_count=i, fence=i, retry_at ≈ now+{60,120,240,480,900,900,900,900}s; lần 9 trả null; không còn trong recoverable; sau mark: result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until=NULL, fence=9; worker fence 8 mất quyền; không đổi tiền.' }
    'AD06'  = @{ Group = 'BACK'; Title = 'MoneyQueue có dung lượng giới hạn 500 và từ chối phần tử thứ 501'
        Objective = 'BlockingQueue giới hạn (ArrayBlockingQueue 500).'
        Pre = 'MoneyQueue mới (không DB).' ; Input = '501 UUID khác nhau.'
        Steps = 'offer 500 phần tử rồi phần tử thứ 501; đọc size/remainingCapacity.'
        Expected = '500 offer đầu true; remainingCapacity=0; offer thứ 501 false; size vẫn 500.' }
    'AD06b' = @{ Group = 'BACK'; Title = 'Queue đầy: sau khi có chỗ trống, operation từng bị từ chối được nhận lại (FIFO)'
        Objective = 'Operation bị từ chối vì đầy không bị loại vĩnh viễn trong cấu trúc dữ liệu.'
        Pre = 'Queue đã đầy 500.'; Input = '1 UUID overflow.' ; Steps = 'offer overflow (false), take 1 (FIFO), finish, offer overflow lại.'
        Expected = 'Lần đầu false; take trả phần tử đầu tiên; sau đó offer lại true.' }
    'AD07'  = @{ Group = 'BACK'; Title = 'Chống enqueue trùng: cùng operationId chỉ vào queue một lần (kể cả khi đang xử lý)'
        Objective = 'scheduledOperations ngăn trùng cho tới khi finish().'
        Pre = 'MoneyQueue mới.'; Input = 'Cùng một UUID.'
        Steps = 'offer 3 lần; take (đang xử lý); offer lại; finish; offer lại.'
        Expected = 'size=1 sau 3 offer; offer khi đang xử lý không tăng size; sau finish() được vào queue lại (size=1).' }
    'AD07b' = @{ Group = 'BACK'; Title = 'Chống enqueue trùng dưới đồng thời: 64 thread cùng offer một operationId'
        Objective = 'offer synchronized không để lọt bản trùng.'
        Pre = 'MoneyQueue mới.'; Input = '64 thread, CyclicBarrier, cùng UUID.'; Steps = 'Cho 64 thread offer đồng thời; đọc size.'
        Expected = 'size=1.' }
    'AD09'  = @{ Group = 'BACK'; Title = 'ClaimAdmissionControl (Semaphore) cấp đúng 4 permit, permit thứ 5 bị từ chối ngay'
        Objective = 'Giới hạn Claim đồng thời = 4, tryAcquire không chờ.'
        Pre = 'ClaimAdmissionControl mới.'; Input = '5 lần tryAcquire rồi release.'; Steps = 'tryAcquire x4, x1, release, tryAcquire.'
        Expected = '4 true, lần 5 false, sau release lại true.' }
    'AD09b' = @{ Group = 'BACK'; Title = 'Semaphore không bao giờ có quá 4 holder đồng thời (64 thread x 200 vòng) và không rò permit'
        Objective = 'Kiểm chứng giới hạn đồng thời dưới tranh chấp.'
        Pre = 'ClaimAdmissionControl mới.'; Input = '64 thread x 200 lần tryAcquire/release.'; Steps = 'Đo số holder đồng thời tối đa; sau cùng kiểm đủ 4 permit.'
        Expected = 'maxConcurrent <= 4; inside=0; sau cùng đúng 4 permit khả dụng.' }
}

function Invoke-JUnitPhase {
    Write-Host '--- JUnit integration tests (MySQL thật, instance test tắt) ---' -ForegroundColor Cyan
    Initialize-Workspace
    $env:CREDIT_IT_JDBC_URL = "jdbc:mysql://127.0.0.1:$($script:Cfg.HostDbPort)/$($script:Cfg.Db)?connectionTimeZone=UTC"
    $env:CREDIT_IT_DB_USER = $script:Secrets.DB_USERNAME
    $env:CREDIT_IT_DB_PASSWORD = $script:Secrets.DB_PASSWORD
    Push-Location $script:Cfg.Workspace
    try {
        Remove-Item (Join-Path $script:Cfg.Workspace 'target\surefire-reports') -Recurse -Force -ErrorAction SilentlyContinue
        $out = & $script:Cfg.Mvn -o test '-Dtest=MoneyQueueIT,CreditLeaseIT' '-Dsurefire.failIfNoSpecifiedTests=false' '-DargLine=-Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8' 2>&1
        $code = $LASTEXITCODE
    }
    finally { Pop-Location; $env:CREDIT_IT_DB_PASSWORD = $null }
    $logDir = $script:Cfg.LogDir; New-Item -ItemType Directory -Force $logDir | Out-Null
    $mvnLog = Join-Path $logDir "junit-maven-$($script:Cfg.RunId).log"
    ($out | ForEach-Object { "$_" }) | Set-Content $mvnLog -Encoding UTF8
    $reports = Join-Path $script:Cfg.Workspace 'target\surefire-reports'
    $xmls = Get-ChildItem $reports -Filter 'TEST-*.xml' -ErrorAction SilentlyContinue
    $mvnRel = ($mvnLog.Substring($script:Cfg.RepoRoot.Length + 1)).Replace([string][char]92, '/')
    if (-not $xmls) {
        foreach ($k in $script:JUnitMeta.Keys) {
            $m = $script:JUnitMeta[$k]
            $script:Results.Add([pscustomobject][ordered]@{ TestCaseId = $k; Group = $script:GroupFolder[$m.Group]; Title = $m.Title; Objective = $m.Objective; Preconditions = $m.Pre; Input = $m.Input; Steps = $m.Steps; Expected = $m.Expected; Actual = "BLOCKED: Maven không tạo báo cáo surefire (exit=$code). Xem $mvnLog"; Status = 'BLOCKED'; DurationMs = 0; Evidence = $mvnRel }) | Out-Null
        }
        return
    }
    foreach ($x in $xmls) {
        [xml]$doc = Get-Content $x.FullName -Raw -Encoding UTF8
        $suite = $doc.testsuite
        $suiteOut = ''
        if ($suite.'system-out') { $suiteOut = if ($suite.'system-out'.'#cdata-section') { $suite.'system-out'.'#cdata-section' } else { "$($suite.'system-out')" } }
        foreach ($tcase in @($suite.testcase)) {
            $id = ($tcase.name -split '_')[0]
            if (-not $script:JUnitMeta.Contains($id)) { continue }
            $m = $script:JUnitMeta[$id]
            $status = 'PASS'; $msg = ''
            if ($tcase.failure) { $status = 'FAIL'; $msg = "$($tcase.failure.message)" }
            elseif ($tcase.error) { $status = 'FAIL'; $msg = "$($tcase.error.message)" }
            elseif ($tcase.skipped -ne $null) { $status = 'SKIPPED'; $msg = "$($tcase.skipped.message)" }
            # surefire ghi system-out theo từng <testcase> (bản mới) hoặc theo <testsuite> (bản cũ)
            $tcOut = ''
            if ($tcase.'system-out') { $tcOut = if ($tcase.'system-out'.'#cdata-section') { $tcase.'system-out'.'#cdata-section' } else { "$($tcase.'system-out')" } }
            $evLines = ($tcOut + "`n" + $suiteOut) -split "`r?`n" | Where-Object { $_ -like 'EVIDENCE:*' }
            $mine = $evLines | Where-Object { $_ -match "^EVIDENCE: $id(\s|$)" } | ForEach-Object { $_ -replace '^EVIDENCE: ', '' } | Select-Object -Unique
            $folder = Join-Path $script:Cfg.Evidence $script:GroupFolder[$m.Group]; New-Item -ItemType Directory -Force $folder | Out-Null
            $evFile = Join-Path $folder "${id}_junit.txt"
            @("Test: $id - $($m.Title)", "Class: $($tcase.classname)", "Method: $($tcase.name)", "Status: $status", "Time: $($tcase.time)s", '', 'Dòng bằng chứng (EVIDENCE) do test in ra:', ($mine -join "`n"), '', $(if ($msg) { "Thông báo: $msg" })) | Set-Content $evFile -Encoding UTF8
            Copy-Item $x.FullName (Join-Path $folder "JUNIT_$($tcase.classname.Split('.')[-1]).xml") -Force
            $actual = if ($status -eq 'PASS') { "Tất cả assertion JUnit đạt. $($mine -join ' || ')" } else { "$status $msg $($mine -join ' || ')" }
            $rel = @($evFile, (Join-Path $folder "JUNIT_$($tcase.classname.Split('.')[-1]).xml")) | ForEach-Object { $_.Substring($script:Cfg.RepoRoot.Length + 1) -replace '\\', '/' }
            $script:Results.Add([pscustomobject][ordered]@{ TestCaseId = $id; Group = $script:GroupFolder[$m.Group]; Title = $m.Title; Objective = $m.Objective; Preconditions = $m.Pre; Input = $m.Input; Steps = $m.Steps; Expected = $m.Expected; Actual = $actual; Status = $status; DurationMs = [int]([double]$tcase.time * 1000); Evidence = ($rel -join '; ') }) | Out-Null
            $color = switch ($status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } default { 'Yellow' } }
            Write-Host ("[{0}] {1} {2}" -f $id, $m.Title, $status) -ForegroundColor $color
        }
    }
    # Dọn operation PROCESSING do JUnit dựng (retry_at còn trong tương lai) để không ảnh hưởng backlog/scheduler của các test sau.
    $closed = Close-OpenTestOps -Where "caller_id LIKE 'junit-%'"
    Write-Host "    (đã đóng $closed operation PROCESSING do JUnit dựng: TEST_CLOSED)" -ForegroundColor DarkGray
}

