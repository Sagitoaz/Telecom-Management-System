# Nhóm D: Recovery - crash/restart thật, lease/backoff/exhausted quan sát qua scheduler thật.
# (Phần white-box lease contention / fencing / backoff nằm ở JUnit CreditLeaseIT: RC03..RC05.)

function Get-Sha256Hex { param([string]$Text) return ([BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))) -replace '-', '').ToLower() }

function Get-MdlWaitersByInfo {
    param([string]$InfoLike)
    return [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE user='$($script:Secrets.DB_USERNAME)' AND db='$($script:Cfg.Db)' AND state LIKE 'Waiting for table metadata lock%' AND info LIKE '$InfoLike'")
}

function New-SeedOperation {
    # Chèn một operation CREDIT hợp lệ (đúng canonical payload + fingerprint như MoneyService) bằng SQL.
    param($Fx, [string]$Caller, [string]$ReqId, [long]$Amount, [int]$AttemptCount, [long]$Fence, [string]$LeaseOwner = $null, [string]$LeaseSql = 'NULL', [string]$RetrySql = 'UTC_TIMESTAMP(6) - INTERVAL 5 SECOND')
    $canon = '{"accountId":"' + $Fx.AccountId + '","amountVnd":' + $Amount + ',"subscriberId":"' + $Fx.SubscriberId + '"}'
    $fp = Get-Sha256Hex $canon
    $id = Get-Scalar -NoLog 'SELECT UUID()'
    $owner = if ($LeaseOwner) { "'$LeaseOwner'" } else { 'NULL' }
    Invoke-MySql -Raw -Sql "INSERT INTO operation_request (id,caller_id,request_id,operation,fingerprint,canonical_payload,status,received_at,retry_at,lease_owner,lease_until,fence,attempt_count) VALUES ('$id','$Caller','$ReqId','CREDIT','$fp',CAST('$canon' AS JSON),'PROCESSING',UTC_TIMESTAMP(6),$RetrySql,$owner,$LeaseSql,$Fence,$AttemptCount)" | Out-Null
    return $id
}

function Invoke-GroupD {
    Invoke-TestCase -Id 'RC-01' -Group RETRY -Title 'Crash (kill -9) sau Transaction A / trước hoàn tất B: restart tự recovery, mỗi operation đúng MỘT lần' `
        -Objective 'Operation đã Claim không bị mất khi BlockingQueue trong RAM bị mất; sau restart được xử lý đúng một lần; operation chưa lease được nhặt ngay, operation đã lease phải chờ hết lease thật (~60s).' `
        -Preconditions 'Account ACTIVE 10.000; LOCK TABLES service_account WRITE giữ bởi session độc lập để 4 worker bị chặn ở bước khoá account (không phát sinh timeout), 2 operation còn nằm trong queue RAM.' `
        -InputData '6 request credit, amount = 100*k (k=1..6); tổng 2.100.' `
        -Steps '1) Giữ table lock. 2) POST 6 request. 3) Xác nhận đúng 4 worker bị chặn. 4) Kill -9 tiến trình instance test, dọn kết nối MySQL mồ côi, nhả lock. 5) Kiểm DB (không partial commit). 6) Khởi động lại instance. 7) Chờ recovery THẬT (không mô phỏng thời gian). 8) Đối soát và replay.' `
        -Expected 'Trước restart: 6 operation PROCESSING, 4 đã lease (attempt_count=1), 2 chưa lease (attempt_count=0), balance/version/ledger không đổi. Sau restart: cả 6 SUCCEEDED đúng một lần (ledger=6, balance=12.100, version=6); 2 operation chưa lease xong sớm (attempt 1/fence 1), 4 operation đã lease xong sau khi hết lease (attempt 2/fence 2); lease_owner/lease_until/retry_at đã xoá; replay trả 200 cùng correlationId.' -Body {
        $fx = New-Fixture -Balance 10000 -Tag rc01; $caller = Get-CallerFor 'RC-01'
        $before = Get-AccountState -AccountId $fx.AccountId -Label 'before'
        $lock = Start-TableLock -Table 'service_account' -Name 'rc01'
        $corr = @{}
        try {
            foreach ($k in 1..6) {
                $r = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'RC-01' $k) (100 * $k)) -Caller $caller -Label "submit#$k"
                Assert-Equal $r.Status 202 "submit#$k HTTP 202"
                $corr[$k] = $r.Json.correlationId
            }
            Assert-True (Wait-Until -TimeoutSec 20 -IntervalMs 200 -Condition { (Get-MdlWaitersByInfo '%service_account%') -ge 4 }) 'worker bị chặn ở bước khoá account'
            Start-Sleep -Milliseconds 800
            Assert-Equal (Get-MdlWaitersByInfo '%service_account%') 4 'đúng 4 worker (WORKER_COUNT=4) bị chặn dù có 6 operation => pool worker giới hạn 4'
            $rows = Invoke-MySql -Sql "SELECT id, request_id, attempt_count, fence, lease_owner FROM operation_request WHERE caller_id='$caller' ORDER BY request_id"
            $script:rc01Leased = @($rows | Where-Object { [int]$_.attempt_count -eq 1 })
            $script:rc01Unleased = @($rows | Where-Object { [int]$_.attempt_count -eq 0 })
            Add-Note "Trước crash: đã lease=$($script:rc01Leased.Count), chưa lease (chỉ nằm trong queue RAM)=$($script:rc01Unleased.Count)"
            Assert-Equal $script:rc01Leased.Count 4 '4 operation đã được worker lease (attempt_count=1)'
            Assert-Equal $script:rc01Unleased.Count 2 '2 operation chỉ nằm trong queue RAM (attempt_count=0)'
            $oldPid = $script:App.Process.Id
            Stop-TestApp
            Assert-True $script:App.Process.HasExited "tiến trình instance test (PID $oldPid) đã bị kill"
            $mq = Stop-AppDbConnections
            Add-Note "Đã dọn $mq kết nối MySQL mồ côi của tiến trình bị kill."
        }
        finally { Stop-TableLock $lock }
        Assert-True (Wait-Until -TimeoutSec 20 -Condition { (Get-AppOpenTrx) -eq 0 }) 'không còn transaction mở của app cũ'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before -Prefix 'sau-crash'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='PROCESSING'") 6 'cả 6 operation vẫn PROCESSING sau crash (không mất)'

        # --- Khởi động lại instance, KHÔNG mô phỏng thời gian
        $null = Start-TestApp -Tag 'after-crash'
        $t0 = Get-Date
        Add-Note "Instance khởi động lại lúc $($t0.ToString('HH:mm:ss')) (log mới: $($script:App.LogFile))"
        $unleasedReqs = @($script:rc01Unleased | ForEach-Object { $_.request_id })
        $fast = Wait-Until -TimeoutSec 40 -Condition { (@($unleasedReqs | Where-Object { (Get-OpRow -Caller $caller -RequestId $_ -NoLog).status -eq 'SUCCEEDED' })).Count -eq $unleasedReqs.Count }
        $tFast = [int]((Get-Date) - $t0).TotalSeconds
        Assert-True $fast "2 operation chưa lease được recovery nhặt ngay sau restart (mất ${tFast}s kể từ khi app sẵn sàng)"
        $slowDone = Wait-Until -TimeoutSec 150 -IntervalMs 1500 -Condition { [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'") -eq 6 }
        $tAll = [int]((Get-Date) - $t0).TotalSeconds
        Add-Note "Tất cả 6 operation hoàn tất sau ${tAll}s kể từ khi app khởi động lại (4 operation đã lease phải chờ lease/retry 60s thật)."
        Assert-True $slowDone 'cả 6 operation SUCCEEDED sau restart (recovery thật)'
        foreach ($k in 1..6) {
            $op = Get-OpRow -Caller $caller -RequestId (Get-ReqId 'RC-01' $k)
            $expectLeased = @($script:rc01Leased | Where-Object { $_.request_id -eq (Get-ReqId 'RC-01' $k) }).Count -gt 0
            $expAttempt = if ($expectLeased) { 2 } else { 1 }
            Assert-Equal "$($op.status)/$($op.attempt_count)/$($op.fence)" "SUCCEEDED/$expAttempt/$expAttempt" "op#$k (đã lease trước crash=$expectLeased) status/attempt_count/fence"
            Assert-True ($null -eq $op.lease_owner -and $null -eq $op.lease_until -and $null -eq $op.retry_at) "op#$k lease_owner/lease_until/retry_at đã xoá"
            $rp = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'RC-01' $k) (100 * $k)) -Caller $caller -Label "replay#$k"
            Assert-True ($rp.Status -eq 200 -and $rp.Json.status -eq 'SUCCEEDED' -and $rp.Json.correlationId -eq $corr[$k]) "op#$k replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần)"
        }
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 10000 -ExpectedSuccessCount 6 -Prefix 'RC-01'
        Assert-Equal (Get-Scalar "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 2100 'tổng ledger = 2.100 (không cộng hai lần, không thiếu)'
    }

    Invoke-TestCase -Id 'RC-07' -Group RETRY -Title 'Operation hết ngân sách recovery bị scheduler thật đánh dấu RECOVERY_EXHAUSTED và dọn lease/retry' `
        -Objective 'Quan sát scheduler thật (không gọi DAO trực tiếp): attempt_count>=8 và hết hạn => result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until=NULL, fence+1, không xử lý tiền.' `
        -Preconditions 'Operation PROCESSING dựng bằng SQL: attempt_count=8, fence=8, lease/retry đã quá hạn; account ACTIVE 1.000.' -InputData 'amountVnd=1.000' `
        -Steps '1) Seed operation. 2) Chờ scheduler (chu kỳ 5s). 3) Đọc operation. 4) Kiểm tiền. 5) Replay cùng requestId/payload để ghi nhận hành vi phía client.' `
        -Expected 'Trong <=30s: result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until NULL, fence=9, attempt_count=8; balance/ledger không đổi.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag rc07; $caller = Get-CallerFor 'RC-07'; $req = Get-ReqId 'RC-07'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $id = New-SeedOperation -Fx $fx -Caller $caller -ReqId $req -Amount 1000 -AttemptCount 8 -Fence 8 -LeaseOwner 'dead-worker' -LeaseSql 'UTC_TIMESTAMP(6) - INTERVAL 1 HOUR' -RetrySql 'UTC_TIMESTAMP(6) - INTERVAL 1 HOUR'
        $ok = Wait-Until -TimeoutSec 30 -IntervalMs 700 -Condition { (Get-OpRow -Caller $caller -RequestId $req -NoLog).result_code -eq 'RECOVERY_EXHAUSTED' }
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-True $ok 'scheduler thật đánh dấu RECOVERY_EXHAUSTED'
        Assert-Equal $op.fence 9 'fence tăng thêm 1 (vô hiệu hoá worker cũ)'
        Assert-Equal $op.attempt_count 8 'attempt_count giữ nguyên 8'
        Assert-True ($null -eq $op.retry_at -and $null -eq $op.lease_owner -and $null -eq $op.lease_until) 'retry_at/lease_owner/lease_until đã xoá'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
        $rp = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'replay sau RECOVERY_EXHAUSTED'
        Add-Note "OBS-02: sau RECOVERY_EXHAUSTED operation vẫn status=$($op.status); replay trả HTTP $($rp.Status) body.status=$($rp.Json.status) (client không bao giờ nhận kết quả cuối)."
        $null = Close-OpenTestOps -Where "caller_id='$caller'"
    }

    Invoke-TestCase -Id 'RC-08' -Group RETRY -Title 'Operation đã Claim nhưng không nằm trong queue RAM được scheduler nhặt và xử lý đúng một lần' `
        -Objective 'Mô phỏng queue RAM bị mất/đầy: operation chỉ có trong DB (attempt_count=0, chưa lease) vẫn được xử lý.' `
        -Preconditions 'Operation PROCESSING dựng bằng SQL (đúng payload/fingerprint), retry_at đã tới hạn, không ai enqueue.' -InputData 'amountVnd=1.000, account ACTIVE 1.000' `
        -Steps '1) Seed operation. 2) Chờ scheduler nhặt. 3) Replay bằng HTTP đúng requestId/payload.' `
        -Expected 'SUCCEEDED với attempt_count=1, fence=1; balance=2.000; 1 ledger; replay 200 cùng correlationId; lease/retry đã xoá.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag rc08; $caller = Get-CallerFor 'RC-08'; $req = Get-ReqId 'RC-08'
        $id = New-SeedOperation -Fx $fx -Caller $caller -ReqId $req -Amount 1000 -AttemptCount 0 -Fence 0
        Assert-True (Wait-OpSucceeded -Caller $caller -ReqId $req -TimeoutSec 40) 'scheduler nhặt và hoàn tất operation chỉ có trong DB'
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-Equal "$($op.attempt_count)/$($op.fence)" '1/1' 'attempt_count/fence'
        Assert-True ($null -eq $op.lease_owner -and $null -eq $op.lease_until -and $null -eq $op.retry_at) 'lease/retry đã xoá'
        $rp = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller -Label 'replay'
        Assert-True ($rp.Status -eq 200 -and $rp.Json.status -eq 'SUCCEEDED' -and $rp.Json.correlationId -eq $id) 'replay: 200/SUCCEEDED/đúng correlationId'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 1000 -ExpectedSuccessCount 1 -Prefix 'RC-08'
    }
}
