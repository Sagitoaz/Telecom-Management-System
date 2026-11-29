# Nhóm B: Concurrency và tính toàn vẹn dữ liệu (không phải benchmark - chỉ đủ request để chứng minh consistency).
# Mọi request bị 503 (Semaphore/Backpressure) được gửi lại ĐÚNG requestId + payload cũ.

function Wait-NoProcessing {
    param([string]$CallerLike, [int]$TimeoutSec = 90)
    return (Wait-Until -TimeoutSec $TimeoutSec -IntervalMs 500 -What 'hết PROCESSING' -Condition {
            [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM operation_request WHERE status='PROCESSING' AND caller_id LIKE '$CallerLike'") -eq 0
        })
}

function Save-ParallelSummary {
    param($Results, [string]$Label)
    $by = $Results | Group-Object Status | ForEach-Object { "HTTP $($_.Name) x$($_.Count)" }
    $c503 = ($Results | Measure-Object Count503 -Sum).Sum
    Add-Note "$Label - phản hồi cuối cùng của client: $($by -join ', '); tổng số lần bị 503 rồi gửi lại cùng requestId/payload: $c503; tối đa $(($Results | Measure-Object Tries -Maximum).Maximum) lần thử/request."
    if ($script:Ctx) {
        $script:Ctx.Http.Add([ordered]@{ step = "$Label (tóm tắt từng request)"; response = @($Results | Select-Object RequestId, AccountId, Amount, Status, Count503, Tries, Ms) }) | Out-Null
    }
    return $c503
}

function Invoke-GroupB {
    Invoke-TestCase -Id 'CC-01' -Group CONC -Title '40 request requestId khác nhau cộng tiền đồng thời trên CÙNG một account' `
        -Objective 'Không Lost Update, không cộng hai lần; balance_after = balance_before + amount; chuỗi ledger liền mạch; version tăng đúng số lần; 202 != SUCCEEDED.' `
        -Preconditions 'Account ACTIVE số dư 1.000.000; instance test (Semaphore 4, 4 worker, queue 500).' `
        -InputData '40 request, amount = 100*(1..7), ThrottleLimit=20 client song song; 503 thì gửi lại đúng requestId/payload.' `
        -Steps '1) Gửi song song. 2) Chờ không còn PROCESSING. 3) Đối soát SQL (ledger, chuỗi số dư, version).' `
        -Expected 'Mọi phản hồi cuối là 202/PROCESSING; sau đó 40 operation SUCCEEDED, 40 ledger, version=40, balance = 1.000.000 + tổng amount; chuỗi liền mạch; attempt_count tối đa 1.' -Body {
        $fx = New-Fixture -Balance 1000000 -Tag cc01; $caller = Get-CallerFor 'CC-01'
        Get-AccountState -AccountId $fx.AccountId -Label before | Out-Null
        $items = 1..40 | ForEach-Object { [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = (Get-ReqId 'CC-01' $_); Amount = (100 * (1 + ($_ % 7))); Caller = $caller } }
        $res = Invoke-CreditParallel -Items $items -Throttle 20
        Save-ParallelSummary -Results $res -Label 'CC-01' | Out-Null
        Assert-Equal @($res | Where-Object { $_.Status -eq 202 }).Count 40 'mọi request cuối cùng được nhận với HTTP 202'
        $notProc = @($res | Where-Object { ($_.Body | ConvertFrom-Json).status -ne 'PROCESSING' }).Count
        Assert-Equal $notProc 0 'body của mọi 202 là PROCESSING (không phải SUCCEEDED)'
        Assert-True (Wait-NoProcessing -CallerLike $caller) 'tất cả operation rời trạng thái PROCESSING trong thời gian chờ'
        $succ = [int](Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'")
        Assert-Equal $succ 40 'số operation SUCCEEDED'
        $expectedSum = ($items | Measure-Object Amount -Sum).Sum
        Assert-Equal (Get-Scalar "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") $expectedSum 'tổng ledger == tổng amount đã gửi'
        Assert-Equal (Get-Scalar "SELECT MAX(attempt_count) FROM operation_request WHERE caller_id='$caller'") 1 'không operation nào phải lease/retry lần 2'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 1000000 -ExpectedSuccessCount 40 -Prefix 'CC-01'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'CC-01'
    }

    Invoke-TestCase -Id 'CC-02' -Group CONC -Title '50 giao dịch đồng thời trên 10 account khác nhau (5 giao dịch/account)' `
        -Objective 'Các account độc lập không ảnh hưởng nhau; mỗi account đối soát đúng riêng.' -Preconditions '10 account ACTIVE, số dư đầu khác nhau.' `
        -InputData '50 request xáo trộn thứ tự giữa 10 account, ThrottleLimit=20.' -Steps '1) Gửi song song. 2) Chờ hoàn tất. 3) Đối soát từng account.' `
        -Expected 'Mỗi account: 5 ledger, version=5, balance = đầu + tổng amount của riêng nó, chuỗi liền mạch.' -Body {
        $caller = Get-CallerFor 'CC-02'
        $fxs = 1..10 | ForEach-Object { New-Fixture -Balance (1000 * $_) -Tag "cc02-$_" }
        $items = @()
        for ($a = 0; $a -lt 10; $a++) { for ($k = 1; $k -le 5; $k++) { $items += [pscustomobject]@{ AccountId = $fxs[$a].AccountId; SubscriberId = $fxs[$a].SubscriberId; RequestId = (Get-ReqId 'CC-02' "$a-$k"); Amount = (50 * $k + $a); Caller = $caller } } }
        $items = $items | Sort-Object { Get-Random }
        $res = Invoke-CreditParallel -Items $items -Throttle 20
        Save-ParallelSummary -Results $res -Label 'CC-02' | Out-Null
        Assert-Equal @($res | Where-Object { $_.Status -eq 202 }).Count 50 'mọi request cuối cùng được nhận với HTTP 202'
        Assert-True (Wait-NoProcessing -CallerLike $caller) 'tất cả operation hoàn tất'
        for ($a = 0; $a -lt 10; $a++) {
            Assert-LedgerInvariants -AccountId $fxs[$a].AccountId -InitialBalance (1000 * ($a + 1)) -ExpectedSuccessCount 5 -Prefix "CC-02/acc$a"
        }
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'") 50 'tổng operation SUCCEEDED'
    }

    Invoke-TestCase -Id 'CC-03' -Group CONC -Title 'Request trùng khi operation đang PROCESSING: không tạo thêm, không cộng hai lần, 202 != SUCCEEDED' `
        -Objective 'Trong lúc worker bị chặn (row lock), 20 request trùng requestId đều nhận PROCESSING cùng correlationId; chỉ 1 operation; tiền chưa đổi; sau khi nhả lock chỉ cộng đúng một lần.' `
        -Preconditions 'Account ACTIVE số dư 10.000; một session MySQL độc lập giữ row lock account.' `
        -InputData '20 request song song cùng (caller, requestId, payload), amount=2.500.' `
        -Steps '1) Giữ row lock. 2) Gửi 20 request trùng. 3) Kiểm DB khi còn bị chặn. 4) Nhả lock. 5) Chờ SUCCEEDED, replay, đối soát.' `
        -Expected '20 phản hồi 202/PROCESSING cùng correlationId; 1 operation_request; trong lúc chặn balance/ledger không đổi; sau nhả lock: SUCCEEDED, 1 ledger, balance=12.500, version=1; replay trả 200.' -Body {
        $fx = New-Fixture -Balance 10000 -Tag cc03; $caller = Get-CallerFor 'CC-03'; $req = Get-ReqId 'CC-03'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $lock = Start-AccountLock -AccountId $fx.AccountId -Name 'cc03'
        try {
            $items = 1..20 | ForEach-Object { [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = $req; Amount = 2500; Caller = $caller } }
            $res = Invoke-CreditParallel -Items $items -Throttle 20
            Save-ParallelSummary -Results $res -Label 'CC-03' | Out-Null
            Assert-Equal @($res | Where-Object { $_.Status -eq 202 }).Count 20 '20 phản hồi 202 (kể cả bản trùng)'
            $corr = @($res | ForEach-Object { ($_.Body | ConvertFrom-Json).correlationId } | Sort-Object -Unique)
            Assert-Equal $corr.Count 1 'tất cả trả cùng một correlationId (cùng một operation)'
            $stat = @($res | ForEach-Object { ($_.Body | ConvertFrom-Json).status } | Sort-Object -Unique)
            Assert-Equal ($stat -join ',') 'PROCESSING' 'mọi body là PROCESSING (202 chưa phải SUCCEEDED)'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND request_id='$req'") 1 'đúng 1 operation_request'
            Assert-Equal (Get-OpRow -Caller $caller -RequestId $req).status 'PROCESSING' 'DB: operation vẫn PROCESSING khi bị chặn'
            Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before -Prefix 'khi-còn-bị-chặn'
        }
        finally { Stop-AccountLock $lock }
        $body = New-CreditBody $fx $req 2500
        $ok = Wait-Until -TimeoutSec 15 -Condition { (Get-OpRow -Caller $caller -RequestId $req -NoLog).status -eq 'SUCCEEDED' }
        if (-not $ok) {
            Add-Note 'Worker đã hết 3 lần retry nội bộ trong lúc bị chặn; dùng mô phỏng thời gian để recovery chạy ngay.'
            Expire-Lease -OperationId (Get-OpRow -Caller $caller -RequestId $req).id
            $ok = Wait-Until -TimeoutSec 30 -Condition { (Get-OpRow -Caller $caller -RequestId $req -NoLog).status -eq 'SUCCEEDED' }
        }
        Assert-True $ok 'operation hoàn tất SUCCEEDED sau khi nhả lock'
        $rp = Invoke-Credit -AccountId $fx.AccountId -Body $body -Caller $caller -Label 'replay sau khi xong'
        Assert-Equal $rp.Status 200 'replay trả 200'
        Assert-Equal $rp.Json.status 'SUCCEEDED' 'replay status'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 10000 -ExpectedSuccessCount 1 -Prefix 'CC-03'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'CC-03'
    }

    Invoke-TestCase -Id 'CC-04' -Group CONC -Title 'Thành công và thất bại nghiệp vụ trộn lẫn đồng thời trên cùng account' `
        -Objective 'Chỉ giao dịch thành công mới đổi balance/version/ledger; thất bại không để lại dấu vết tài chính.' `
        -Preconditions 'Account ACTIVE số dư 500.000 và một account khác để lấy subscriberId sai.' `
        -InputData '20 hợp lệ + 10 SUBSCRIBER_MISMATCH + 10 vượt max-credit-amount, 40 request song song.' -Steps '1) Gửi song song. 2) Chờ hoàn tất. 3) Đối soát.' `
        -Expected '20 SUCCEEDED + 20 FAILED; ledger=20; version=20; balance = 500.000 + tổng amount hợp lệ.' -Body {
        $fx = New-Fixture -Balance 500000 -Tag cc04; $other = New-Fixture -Balance 0 -Tag cc04o; $caller = Get-CallerFor 'CC-04'
        $items = @()
        1..20 | ForEach-Object { $items += [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = (Get-ReqId 'CC-04' "ok$_"); Amount = (200 + $_); Caller = $caller } }
        1..10 | ForEach-Object { $items += [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $other.SubscriberId; RequestId = (Get-ReqId 'CC-04' "mm$_"); Amount = 300; Caller = $caller } }
        1..10 | ForEach-Object { $items += [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = (Get-ReqId 'CC-04' "big$_"); Amount = 10000001; Caller = $caller } }
        $items = $items | Sort-Object { Get-Random }
        $res = Invoke-CreditParallel -Items $items -Throttle 20
        Save-ParallelSummary -Results $res -Label 'CC-04' | Out-Null
        Assert-True (Wait-NoProcessing -CallerLike $caller) 'tất cả operation hoàn tất'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'") 20 'số SUCCEEDED'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND result_code='SUBSCRIBER_MISMATCH'") 10 'số SUBSCRIBER_MISMATCH'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND result_code='CREDIT_REJECTED'") 10 'số CREDIT_REJECTED'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 500000 -ExpectedSuccessCount 20 -Prefix 'CC-04'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction WHERE account_id='$($other.AccountId)'") 0 'account khác không bị ghi sổ'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'CC-04'
    }
}
