# Nhóm C: Transaction B, rollback, Row Lock Timeout (1205), Deadlock (1213) và retry.
# Phân biệt rõ: (1) tạo được lỗi MySQL  vs  (2) chứng minh logic retry của ứng dụng thực sự chạy:
#   - đếm lỗi phía server qua performance_schema.events_errors_summary_global_by_error (delta 1205/1213),
#   - attempt_count/fence của operation_request (retry nội bộ KHÔNG tăng attempt_count; recovery mới tăng),
#   - thời gian hoàn tất (> innodb_lock_wait_timeout) và log của worker.

function New-FailTrigger {
    param([string]$Name, [string]$Table, [string]$Event, [string]$Condition)
    $sql = "DROP TRIGGER IF EXISTS $Name;`nDELIMITER //`nCREATE TRIGGER $Name BEFORE $Event ON $Table FOR EACH ROW BEGIN IF $Condition THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='IT forced failure'; END IF; END//`nDELIMITER ;"
    Invoke-MySql -Sql $sql -Raw | Out-Null
    Add-Note "Tạo trigger test $Name (chỉ trong DB test, điều kiện: $Condition) để ép Transaction B lỗi tại điểm xác định."
}
function Remove-FailTrigger { param([string]$Name) Invoke-MySql -Sql "DROP TRIGGER IF EXISTS $Name" -Raw -AllowError | Out-Null }

function Wait-OpSucceeded {
    param([string]$Caller, [string]$ReqId, [int]$TimeoutSec = 30)
    return (Wait-Until -TimeoutSec $TimeoutSec -IntervalMs 400 -Condition { (Get-OpRow -Caller $Caller -RequestId $ReqId -NoLog).status -eq 'SUCCEEDED' })
}

function Get-SchedulerErrorCounts {
    # Phân loại lỗi của scheduler (CreditRecoveryScheduler) theo dòng exception ngay sau dòng ERROR "Failed to ... credits" - xem DEF-005.
    $t = @{ Timeout = 0; Deadlock = 0; Other = 0 }
    if (-not $script:App) { return $t }
    $lines = (Get-AppLogText -File $script:App.LogFile) -split "`r?`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'Failed to (mark exhausted|find recoverable) credits') {
            $n = ($lines[($i + 1)..([Math]::Min($i + 4, $lines.Count - 1))] -join ' ')   # có dòng trống giữa message và exception
            if ($n -match 'Lock wait timeout') { $t.Timeout++ } elseif ($n -match 'Deadlock found') { $t.Deadlock++ } else { $t.Other++ }
        }
    }
    return $t
}
function Get-SchedulerLockTimeouts {
    $c = Get-SchedulerErrorCounts
    return ($c.Timeout + $c.Deadlock + $c.Other)
}
function Get-WorkerLockTimeouts {
    # 1205 phía MySQL trừ các 1205 do scheduler => chỉ còn 1205 của Transaction B/worker.
    return (Get-ErrCounter 1205) - (Get-SchedulerErrorCounts).Timeout
}
function Get-WorkerDeadlocks {
    return (Get-ErrCounter 1213) - (Get-SchedulerErrorCounts).Deadlock
}
function Invoke-GroupC {
    foreach ($t in @(
            @{ Id = 'TX-01'; Table = 'financial_transaction'; Cond = { param($fx, $c) "NEW.account_id='$($fx.AccountId)'" }; Event = 'INSERT'; Where = 'INSERT financial_transaction (sau khi UPDATE balance)' },
            @{ Id = 'TX-02'; Table = 'operation_request'; Cond = { param($fx, $c) "NEW.status='SUCCEEDED' AND NEW.caller_id='$c'" }; Event = 'UPDATE'; Where = 'UPDATE operation_request -> SUCCEEDED (sau UPDATE balance + INSERT ledger)' })) {
        $tc = $t
        Invoke-TestCase -Id $tc.Id -Group RETRY -Title "Rollback toàn bộ Transaction B khi lỗi tại: $($tc.Where)" `
            -Objective 'Không có partial commit giữa service_account, financial_transaction, operation_request; lỗi không phải 1205/1213 thì không retry nội bộ; Worker vẫn sống và operation recover được sau khi gỡ lỗi.' `
            -Preconditions 'Account ACTIVE số dư 5.000; trigger BEFORE ... SIGNAL SQLSTATE 45000 ép lỗi đúng điểm cần kiểm.' -InputData 'amountVnd=1.000' `
            -Steps '1) Tạo trigger. 2) POST (202). 3) Chờ log worker lỗi. 4) Kiểm DB (balance/version/ledger/operation). 5) Kiểm Worker vẫn xử lý account khác. 6) Gỡ trigger, mô phỏng hết lease, chờ recovery.' `
            -Expected 'Sau lỗi: balance=5.000, version=0, ledger=0, operation PROCESSING (chưa có response/result_code), không có lỗi 1205/1213 mới. Worker tiếp tục xử lý request khác. Sau gỡ trigger + recovery: SUCCEEDED, balance=6.000, ledger=1, version=1, attempt_count=2, fence=2.' -Body {
            $fx = New-Fixture -Balance 5000 -Tag $tc.Id; $caller = Get-CallerFor $tc.Id; $req = Get-ReqId $tc.Id
            $trg = "trg_it_" + ($tc.Id -replace '-', '').ToLower()
            New-FailTrigger -Name $trg -Table $tc.Table -Event $tc.Event -Condition (& $tc.Cond $fx $caller)
            try {
                $before = Get-AccountState -AccountId $fx.AccountId -Label before
                $e1205 = Get-WorkerLockTimeouts; $e1213 = Get-WorkerDeadlocks
                $first = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'submit'
                Assert-Equal $first.Status 202 'HTTP 202 khi nhận'
                $opId = $first.Json.correlationId
                $failed = Wait-Until -TimeoutSec 20 -Condition { (Get-LogMatches "Money worker failed. operationId=$opId").Count -ge 1 }
                Assert-True $failed 'Worker ghi log "Money worker failed" cho operation này'
                Start-Sleep -Milliseconds 500
                Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before -Prefix 'sau-lỗi'
                $op = Get-OpRow -Caller $caller -RequestId $req
                Assert-Equal $op.status 'PROCESSING' 'operation vẫn PROCESSING (không partial complete)'
                Assert-True ($null -eq $op.result_code) 'result_code chưa được ghi (completeOperation đã rollback)'
                Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE id='$opId' AND response_payload IS NOT NULL") 0 'response_payload chưa được ghi'
                Assert-Equal $op.attempt_count 1 'attempt_count=1 (một lần lease)'
                Assert-Equal ((Get-WorkerLockTimeouts) - $e1205) 0 'không có lỗi 1205 mới (lỗi 1644 không được retry như lock timeout)'
                Assert-Equal ((Get-WorkerDeadlocks) - $e1213) 0 'không có lỗi 1213 mới'
                # Worker vẫn sống: account khác vẫn hoàn tất bình thường
                $fx2 = New-Fixture -Balance 0 -Tag "$($tc.Id)b"; $req2 = Get-ReqId $tc.Id 'other'
                $r2 = Invoke-CreditAndAwait -AccountId $fx2.AccountId -Body (New-CreditBody $fx2 $req2 700) -Caller ($caller + 'o') -Label 'request khác sau lỗi (caller khác để không dính trigger)' -TimeoutSec 20
                Assert-Equal $r2.Final.Json.status 'SUCCEEDED' 'Worker tiếp tục hoạt động sau khi một operation lỗi'
            }
            finally { Remove-FailTrigger $trg }
            # Recovery sau khi gỡ nguyên nhân lỗi (MÔ PHỎNG hết lease 60s)
            Expire-Lease -OperationId $opId
            Assert-True (Wait-OpSucceeded -Caller $caller -ReqId $req -TimeoutSec 40) 'recovery hoàn tất operation sau khi gỡ lỗi'
            $op = Get-OpRow -Caller $caller -RequestId $req
            Assert-Equal $op.attempt_count 2 'attempt_count=2'
            Assert-Equal $op.fence 2 'fence=2'
            Assert-True ($null -eq $op.lease_owner -and $null -eq $op.lease_until -and $null -eq $op.retry_at) 'lease_owner/lease_until/retry_at đã xoá sau khi hoàn tất'
            Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 5000 -ExpectedSuccessCount 1 -Prefix $tc.Id
        }
    }

    Invoke-TestCase -Id 'TX-03' -Group RETRY -Title 'Row Lock Timeout (1205) lần 1 => retry nội bộ thành công (không cần recovery)' `
        -Objective 'Chứng minh logic retry 1205 của processCreditWithRety thực sự chạy: lỗi 1205 xảy ra phía MySQL, operation vẫn SUCCEEDED trong CÙNG một lease (attempt_count=1).' `
        -Preconditions 'innodb_lock_wait_timeout của instance test = 2s; session độc lập giữ row lock account ~2,8s sau khi worker bắt đầu chờ.' -InputData 'amountVnd=1.000' `
        -Steps '1) Giữ row lock. 2) POST. 3) Chờ worker bị chặn. 4) Giữ thêm 2,8s (> timeout 2s) rồi nhả. 5) Chờ SUCCEEDED. 6) Đối chiếu counter lỗi 1205 và attempt_count.' `
        -Expected 'Counter lỗi 1205 tăng đúng 1; operation SUCCEEDED với attempt_count=1, fence=1; thời gian hoàn tất > 2s; balance +1.000 đúng một lần; không có lỗi 1213.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag tx03; $caller = Get-CallerFor 'TX-03'; $req = Get-ReqId 'TX-03'
        $e1205 = Get-WorkerLockTimeouts; $e1213 = Get-WorkerDeadlocks
        $lock = Start-AccountLock -AccountId $fx.AccountId -Name 'tx03'
        try {
            $swPost = [Diagnostics.Stopwatch]::StartNew()
            $first = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'submit'
            Assert-Equal $first.Status 202 'HTTP 202'
            Assert-True (Wait-Until -TimeoutSec 10 -IntervalMs 100 -Condition { (Get-RowLockWaiters) -ge 1 }) 'worker đang chờ row lock (performance_schema.data_lock_waits)'
            Start-Sleep -Milliseconds 2800
        }
        finally { Stop-AccountLock $lock }
        Assert-True (Wait-OpSucceeded -Caller $caller -ReqId $req -TimeoutSec 20) 'operation SUCCEEDED'
        $d1205 = (Get-WorkerLockTimeouts) - $e1205
        Add-Note "performance_schema ER_LOCK_WAIT_TIMEOUT(1205): delta = $d1205"
        Assert-Equal $d1205 1 'MySQL đã raise đúng 1 lỗi 1205 (lần chờ đầu hết hạn)'
        Assert-Equal ((Get-WorkerDeadlocks) - $e1213) 0 'không có 1213'
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-Equal $op.attempt_count 1 'attempt_count=1 => hoàn tất trong CÙNG lease, tức retry nội bộ (không phải recovery)'
        Assert-Equal $op.fence 1 'fence=1'
        $elapsedS = [math]::Round($swPost.Elapsed.TotalSeconds, 1)
        Add-Note "Thời gian client đo từ lúc POST tới lúc thấy SUCCEEDED = $elapsedS s (lưu ý: KHÔNG dùng received_at - xem DEF-007: lệch 7 giờ theo múi giờ JVM)."
        Assert-True ($swPost.Elapsed.TotalSeconds -gt 2.0) "thời gian hoàn tất ($elapsedS s) > innodb_lock_wait_timeout (2s) => đã qua ít nhất một lần timeout"
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 1000 -ExpectedSuccessCount 1 -Prefix 'TX-03'
    }

    Invoke-TestCase -Id 'TX-04' -Group RETRY -Title '1205 trên cả 3 lần retry nội bộ => operation giữ PROCESSING, không partial commit, recovery hoàn tất sau' `
        -Objective 'Hết maxAttempts=3 thì lỗi được ném ra, worker ghi log và đi tiếp; dữ liệu không đổi; recovery xử lý khi hết lease.' `
        -Preconditions 'Row lock giữ liên tục tới khi worker bỏ cuộc (~6,3s); lock-wait-timeout=2s.' -InputData 'amountVnd=1.000' `
        -Steps '1) Giữ row lock. 2) POST. 3) Chờ log worker lỗi. 4) Kiểm DB khi vẫn giữ lock. 5) Nhả lock, mô phỏng hết lease, chờ recovery.' `
        -Expected 'Counter 1205 tăng đúng 3 (3 attempt); khi lỗi: PROCESSING, attempt_count=1, balance/version/ledger không đổi; sau recovery: SUCCEEDED, attempt_count=2, fence=2, balance +1.000 một lần.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag tx04; $caller = Get-CallerFor 'TX-04'; $req = Get-ReqId 'TX-04'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $e1205 = Get-WorkerLockTimeouts
        $lock = Start-AccountLock -AccountId $fx.AccountId -Name 'tx04'
        try {
            $first = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'submit'
            Assert-Equal $first.Status 202 'HTTP 202'
            $opId = $first.Json.correlationId
            Assert-True (Wait-Until -TimeoutSec 25 -Condition { (Get-LogMatches "Money worker failed. operationId=$opId").Count -ge 1 }) 'worker bỏ cuộc sau 3 lần retry và ghi log lỗi'
            $d = (Get-WorkerLockTimeouts) - $e1205
            Add-Note "performance_schema ER_LOCK_WAIT_TIMEOUT(1205): delta = $d (kỳ vọng 3 = maxAttempts)"
            Assert-Equal $d 3 'MySQL raise đúng 3 lỗi 1205 tương ứng 3 attempt của processCreditWithRety'
            $op = Get-OpRow -Caller $caller -RequestId $req
            Assert-Equal $op.status 'PROCESSING' 'operation vẫn PROCESSING'
            Assert-Equal $op.attempt_count 1 'attempt_count=1'
            Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before -Prefix 'sau-3-lần-lỗi'
            $stack = Get-LogMatches 'Lock wait timeout|1205'
            Add-Note "Log có $($stack.Count) dòng nhắc Lock wait timeout/1205"
        }
        finally { Stop-AccountLock $lock }
        Expire-Lease -OperationId $opId
        Assert-True (Wait-OpSucceeded -Caller $caller -ReqId $req -TimeoutSec 40) 'recovery hoàn tất sau khi nhả lock'
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-Equal $op.attempt_count 2 'attempt_count=2 sau recovery'
        Assert-Equal $op.fence 2 'fence=2 sau recovery'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 1000 -ExpectedSuccessCount 1 -Prefix 'TX-04'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'TX-04'
    }

    Invoke-TestCase -Id 'TX-05' -Group RETRY -Title 'Deadlock có kiểm soát (1213) => retry nội bộ thành công' `
        -Objective 'Tạo deadlock thật giữa Transaction B của ứng dụng và một session độc lập, ứng dụng là victim, retry 1213 chạy và hoàn tất đúng một lần.' `
        -Preconditions 'Session S1 sửa 40 dòng bảng scratch (để "nặng" hơn) + giữ lock account; worker giữ lock operation_request và chờ account; S1 lại xin lock operation_request => chu trình.' `
        -InputData 'amountVnd=1.000' -Steps '1) S1 giữ account. 2) POST. 3) Chờ worker bị chặn. 4) S1 SELECT operation_request FOR UPDATE => deadlock. 5) Xác định victim. 6) S1 ROLLBACK. 7) Chờ SUCCEEDED.' `
        -Expected 'Counter 1213 tăng đúng 1; victim là ứng dụng (S1 không bị 1213); operation SUCCEEDED với attempt_count=1 (retry nội bộ); balance +1.000 đúng một lần; INNODB STATUS có LATEST DETECTED DEADLOCK.' -Body {
        Invoke-MySql -Sql "CREATE TABLE IF NOT EXISTS it_deadlock_scratch (id INT PRIMARY KEY, v INT NOT NULL DEFAULT 0); INSERT IGNORE INTO it_deadlock_scratch (id) WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<40) SELECT n FROM s;" -Raw | Out-Null
        $fx = New-Fixture -Balance 1000 -Tag tx05; $caller = Get-CallerFor 'TX-05'; $req = Get-ReqId 'TX-05'
        $e1213 = Get-WorkerDeadlocks
        $s1 = New-SqlSession -Name 'tx05'
        $s1.Run("BEGIN; UPDATE it_deadlock_scratch SET v=v+1; SELECT id FROM service_account WHERE id='$($fx.AccountId)' FOR UPDATE;", 20000) | Out-Null
        $s1Victim = $false
        try {
            $first = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'submit'
            Assert-Equal $first.Status 202 'HTTP 202'
            $opId = $first.Json.correlationId
            Assert-True (Wait-Until -TimeoutSec 10 -IntervalMs 100 -Condition { (Get-RowLockWaiters) -ge 1 }) 'worker đang giữ lock operation_request và chờ account'
            $out = $s1.Run("SELECT id FROM operation_request WHERE id='$opId' FOR UPDATE;", 20000)
            $s1Victim = ($out -join "`n") -match 'ERROR 1213'
            Add-Note "Output S1 sau khi xin lock operation_request: $($out -join ' | ')"
            $s1.Run('ROLLBACK;', 20000) | Out-Null
        }
        finally { Log-Session $s1 'toàn bộ output'; $s1.Close() }
        $ds = Get-WorkerDeadlocks
        Add-Note "performance_schema ER_LOCK_DEADLOCK(1213): delta = $($ds - $e1213)"
        $st = (Invoke-MySql -Sql 'SHOW ENGINE INNODB STATUS' -Raw -NoLog) -replace '\\n', "`n"
        $dl = [regex]::Match($st, '(?s)LATEST DETECTED DEADLOCK.*?(?=\n-{5,}\s*\nTRANSACTIONS)').Value
        if (-not $dl) { $dl = [regex]::Match($st, '(?s)LATEST DETECTED DEADLOCK.{0,6000}').Value }
        $script:Ctx.Sql.Add("-- SHOW ENGINE INNODB STATUS (đoạn LATEST DETECTED DEADLOCK)`n$dl`n") | Out-Null
        Assert-Equal ($ds - $e1213) 1 'MySQL phát hiện đúng 1 deadlock (1213)'
        if ($s1Victim) { throw 'BLOCKED: deadlock được tạo nhưng session test bị chọn làm victim, KHÔNG phải ứng dụng => retry 1213 của ứng dụng chưa được kích hoạt.' }
        Assert-True $true 'victim là Transaction B của ứng dụng (S1 không nhận ERROR 1213)'
        Assert-True (Wait-OpSucceeded -Caller $caller -ReqId $req -TimeoutSec 25) 'operation SUCCEEDED sau retry 1213'
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-Equal $op.attempt_count 1 'attempt_count=1 => retry 1213 nội bộ trong cùng lease'
        Assert-Equal $op.fence 1 'fence=1'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 1000 -ExpectedSuccessCount 1 -Prefix 'TX-05'
    }
}

function Invoke-ConnectionReleaseCheck {
    Invoke-TestCase -Id 'TX-06' -Group RETRY -Title 'Connection được giải phóng đúng cách sau mọi kịch bản lỗi (không rò connection/transaction)' `
        -Objective 'Sau các kịch bản rollback/timeout/deadlock/recovery, pool không cạn, không còn transaction mở, không có cảnh báo Hikari leak.' `
        -Preconditions 'Đã chạy các test TX-01..TX-05 và nhóm CC trên cùng instance; leak-detection-threshold=20000ms.' -InputData '60 request tuần tự + 10 song song sau khi chạy các kịch bản lỗi' `
        -Steps '1) Gửi 60 credit tuần tự và 10 song song. 2) Chờ hoàn tất. 3) Đếm INNODB_TRX của app, kết nối MySQL của app, log "Apparent connection leak".' `
        -Expected 'Mọi request hoàn tất SUCCEEDED trong thời gian ngắn; INNODB_TRX của app = 0 khi rảnh; số kết nối app <= maximum-pool-size(10); log không có "Apparent connection leak".' -Body {
        $fx = New-Fixture -Balance 0 -Tag tx06; $caller = Get-CallerFor 'TX-06'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        1..60 | ForEach-Object { $r = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'TX-06' "s$_") 10) -Caller $caller -NoLog; if ($r.Status -notin 202, 503) { Add-Note "request $_ => $($r.Status)" } }
        $items = 1..10 | ForEach-Object { [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = (Get-ReqId 'TX-06' "p$_"); Amount = 10; Caller = $caller } }
        $null = Invoke-CreditParallel -Items $items -Throttle 10
        Assert-True (Wait-NoProcessing -CallerLike $caller -TimeoutSec 90) 'toàn bộ request hoàn tất (pool không cạn)'
        Add-Note "Tổng thời gian cho 70 request: $([int]$sw.Elapsed.TotalSeconds)s"
        $done = [int](Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'")
        Assert-True ($done -ge 60) "số operation SUCCEEDED = $done (>= 60; request tuần tự bị 503 có thể không được gửi lại trong test này)"
        Start-Sleep -Seconds 2
        Assert-Equal (Get-AppOpenTrx) 0 'INNODB_TRX của kết nối app = 0 khi rảnh (không treo transaction)'
        $threads = Get-AppDbThreads
        Add-Note "Số kết nối MySQL của app hiện tại: $threads (maximum-pool-size=10)"
        Assert-True ($threads -le 10) 'số kết nối app <= 10'
        Assert-Equal (Get-LogMatches 'Apparent connection leak').Count 0 'không có cảnh báo "Apparent connection leak" của HikariCP'
        Assert-Equal (Get-LogMatches 'Connection is not available|request timed out').Count 0 'không có "Connection is not available" (pool không cạn)'
    }
}

function Invoke-SchedulerBlockingCheck {
    Invoke-TestCase -Id 'TX-07' -Group RETRY -Title 'Scheduler (markExhaustedCredits) không được bị chặn bởi một operation đang bị worker giữ row lock' `
        -Objective 'Vòng recovery phải tiếp tục chạy khi một worker đang xử lý/chờ lock; UPDATE ... ORDER BY retry_at,id LIMIT không được chờ lock của hàng không thuộc đối tượng cần đánh dấu.' `
        -Preconditions 'Một operation PROCESSING (attempt_count=1, retry_at/lease_until +60s - đúng trạng thái sau khi worker giành lease) bị session độc lập giữ FOR UPDATE, mô phỏng worker đang ở Transaction B.' `
        -InputData 'Câu UPDATE của CreditRecoveryScheduler.handleExhaustedCredits (OperationRequestDAO.markExhaustedCredits) chạy 2 cách: do scheduler thật (theo dõi log 13s) và chạy trực tiếp với innodb_lock_wait_timeout=2s.' `
        -Steps '1) Seed operation + giữ FOR UPDATE. 2) EXPLAIN câu UPDATE. 3) Chạy UPDATE trực tiếp, đo thời gian. 4) Quan sát log scheduler 13s (>=2 chu kỳ). 5) Nhả lock, đóng seed.' `
        -Expected 'UPDATE hoàn tất < 1s (không chờ lock vì không có hàng nào khớp điều kiện); log scheduler không có "Failed to mark exhausted credits".' -Body {
        $id = Get-Scalar -NoLog "SELECT UUID()"
        $seedCaller = "tx07-seed-$($script:Cfg.RunId)"
        Invoke-MySql -Raw -Sql "INSERT INTO operation_request (id,caller_id,request_id,operation,fingerprint,canonical_payload,status,received_at,retry_at,lease_owner,lease_until,fence,attempt_count) VALUES ('$id','$seedCaller','tx07-1','CREDIT',SHA2('tx07',256),JSON_OBJECT('seed',7),'PROCESSING',UTC_TIMESTAMP(6),UTC_TIMESTAMP(6)+INTERVAL 60 SECOND,'seed-worker',UTC_TIMESTAMP(6)+INTERVAL 60 SECOND,1,1)" | Out-Null
        $upd = "UPDATE operation_request SET result_code='RECOVERY_EXHAUSTED', retry_at=NULL, lease_owner=NULL, lease_until=NULL, fence=fence+1 WHERE status='PROCESSING' AND operation='CREDIT' AND attempt_count >= 8 AND retry_at <= UTC_TIMESTAMP(6) AND (lease_until IS NULL OR lease_until <= UTC_TIMESTAMP(6)) ORDER BY retry_at, id LIMIT 50"
        $s1 = New-SqlSession -Name 'tx07'
        try {
            $s1.Run("BEGIN; SELECT id FROM operation_request WHERE id='$id' FOR UPDATE;", 15000) | Out-Null
            Add-Note "Session 'tx07' giữ FOR UPDATE trên operation $id (không khớp điều kiện attempt_count>=8)."
            $null = Invoke-MySql -Raw -Sql "EXPLAIN $upd"
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $out = Invoke-MySql -Raw -AllowError -Sql "SET SESSION innodb_lock_wait_timeout=2; $upd; SELECT ROW_COUNT();"
            $ms = [int]$sw.Elapsed.TotalMilliseconds
            Add-Note "UPDATE của scheduler chạy trực tiếp: $ms ms; kết quả: $out"
            $before = Get-SchedulerLockTimeouts
            Start-Sleep -Seconds 13
            $d = (Get-SchedulerLockTimeouts) - $before
            Add-Note "Trong 13s quan sát, scheduler thật ghi $d lần 'Failed to mark exhausted credits' (lock wait timeout)."
            Assert-True ($ms -lt 1000) "UPDATE không bị chặn bởi hàng không khớp điều kiện (thực tế $ms ms; DEF-005)"
            Assert-Equal $d 0 'scheduler thật không bị lỗi 1205 khi một worker đang giữ lock operation (DEF-005)'
        }
        finally {
            try { $s1.Run('ROLLBACK;', 15000) | Out-Null } catch {}
            $s1.Close()
            $null = Close-OpenTestOps -Where "caller_id='$seedCaller'"
        }
    }
}


