# Nhóm E: Admission Control (Semaphore), BlockingQueue, Backpressure HTTP 503, shutdown/restart Worker Pool.
# Đây là kiểm thử chức năng/chịu lỗi, KHÔNG phải benchmark hiệu năng.
# Hằng số đọc từ source: Semaphore(4) ClaimAdmissionControl; MAX_CREDIT_BACKLOG=1000 MoneyService; QUEUE_CAPACITY=500 MoneyQueue; WORKER_COUNT=4 MoneyQueueWorker.

function Start-CreditAsync {
    param([string]$AccountId, $Body, [string]$Caller)
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$($script:Cfg.BaseUrl)/api/v1/accounts/$AccountId/credits")
    $req.Content = [System.Net.Http.StringContent]::new((ConvertTo-LowerJson $Body), [Text.Encoding]::UTF8, 'application/json')
    $req.Headers.TryAddWithoutValidation('X-Caller-Id', $Caller) | Out-Null
    return [pscustomobject]@{ RequestId = $Body.requestId; Body = $Body; Task = $script:HttpClient.SendAsync($req); Started = Get-Date }
}
function Get-AsyncResult {
    param($Item)
    $r = $Item.Task.GetAwaiter().GetResult()
    $text = $r.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $j = $null; try { $j = $text | ConvertFrom-Json } catch {}
    return [pscustomobject]@{ RequestId = $Item.RequestId; Status = [int]$r.StatusCode; Body = $text; Json = $j }
}

function Invoke-GroupE {
    # ---------------------------------------------------------------- AD-01 Semaphore
    Invoke-TestCase -Id 'AD-01' -Group BACK -Title 'Semaphore giới hạn đúng 4 Claim đồng thời; request thứ 5 trở đi nhận HTTP 503 ngay' `
        -Objective 'Kiểm chứng ClaimAdmissionControl ở mức hệ thống: chỉ 4 request được vào vùng Claim cùng lúc, phần còn lại bị từ chối ngay (không xếp hàng); gửi lại đúng requestId/payload sau đó được nhận.' `
        -Preconditions 'LOCK TABLES operation_request WRITE giữ bởi session độc lập => 4 request đầu bị kẹt ở bước kiểm backlog (metadata lock); account ACTIVE 0.' `
        -InputData '12 request đồng thời (requestId khác nhau, amount=100*k).' `
        -Steps '1) Giữ table lock. 2) Bắn 12 request bất đồng bộ. 3) Sau 3s đếm request đã trả lời / đang kẹt và số truy vấn đang chờ metadata lock. 4) Nhả lock. 5) Kiểm DB. 6) Gửi lại 8 request bị 503 với đúng requestId/payload.' `
        -Expected 'Đúng 8 request trả 503 ngay; đúng 4 request đang kẹt (4 truy vấn COUNT(*) chờ metadata lock); sau nhả lock 4 request này trả 202; DB chỉ có 4 operation (8 request bị 503 không để lại bản ghi); gửi lại 8 request được 202; tổng 12 ledger đúng.' -Body {
        $fx = New-Fixture -Balance 0 -Tag ad01; $caller = Get-CallerFor 'AD-01'
        $items = 1..12 | ForEach-Object { @{ requestId = (Get-ReqId 'AD-01' $_); subscriberId = $fx.SubscriberId; amountVnd = [long](100 * $_) } }
        $lock = Start-TableLock -Table 'operation_request' -Name 'ad01'
        $async = @()
        try {
            foreach ($b in $items) { $async += Start-CreditAsync -AccountId $fx.AccountId -Body $b -Caller $caller }
            Start-Sleep -Seconds 3
            $done = @($async | Where-Object { $_.Task.IsCompleted })
            $pending = @($async | Where-Object { -not $_.Task.IsCompleted })
            $stuckQueries = Get-MdlWaitersByInfo '%SELECT COUNT(*)%'
            Add-Note "Sau 3s: đã trả lời=$($done.Count), đang kẹt=$($pending.Count), truy vấn COUNT(*) chờ metadata lock=$stuckQueries"
            Assert-Equal $done.Count 8 '8 request bị từ chối ngay'
            Assert-Equal $pending.Count 4 'đúng 4 request vào được vùng Claim (kẹt ở table lock) => Semaphore = 4'
            Assert-Equal $stuckQueries 4 'đúng 4 kết nối DB đang chờ metadata lock cho bước kiểm backlog'
            $rej = @($done | ForEach-Object { Get-AsyncResult $_ })
            Assert-Equal (@($rej | Where-Object { $_.Status -eq 503 }).Count) 8 'cả 8 phản hồi sớm đều HTTP 503'
            $script:Ctx.Http.Add([ordered]@{ step = '8 request bị từ chối ngay (503)'; response = @($rej | Select-Object RequestId, Status, Body) }) | Out-Null
            $script:ad01Rejected = @($rej | ForEach-Object { $_.RequestId })
        }
        finally { Stop-TableLock $lock }
        $acc = @($pending | ForEach-Object { Get-AsyncResult $_ })
        $script:Ctx.Http.Add([ordered]@{ step = '4 request từng bị kẹt, hoàn tất sau khi nhả lock'; response = @($acc | Select-Object RequestId, Status) }) | Out-Null
        Assert-Equal (@($acc | Where-Object { $_.Status -eq 202 }).Count) 4 '4 request bị kẹt trả HTTP 202 sau khi nhả lock'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller'") 4 'DB chỉ có 4 operation (503 không để lại bản ghi)'
        $rejItems = $items | Where-Object { $script:ad01Rejected -contains $_.requestId } | ForEach-Object { [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = $_.requestId; Amount = $_.amountVnd; Caller = $caller } }
        $retry = Invoke-CreditParallel -Items @($rejItems) -Throttle 2
        Assert-Equal (@($retry | Where-Object { $_.Status -eq 202 }).Count) 8 'gửi lại đúng requestId/payload cũ => 8 request được nhận (202)'
        Assert-True (Wait-NoProcessing -CallerLike $caller) 'tất cả hoàn tất'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 12 -Prefix 'AD-01'
        Assert-Equal (Get-Scalar "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 7800 'tổng ledger = 100*(1+..+12) = 7.800 (mỗi request đúng một lần)'
    }

    # ---------------------------------------------------------------- AD-02 Backpressure
    Invoke-TestCase -Id 'AD-02' -Group BACK -Title 'Backpressure: backlog PROCESSING >= 1000 => HTTP 503; không mất operation đã nhận; nhận lại khi backlog giảm' `
        -Objective 'Kiểm chứng MAX_CREDIT_BACKLOG=1000 (OperationRequestDAO.isCreditBacklogFull): 503 khi đầy, biên 999/1000, gửi lại cùng requestId được nhận, operation đã nhận trước đó còn nguyên.' `
        -Preconditions 'Seed bằng SQL các operation PROCESSING giả (caller bp-seed-<run>, retry_at +1 ngày để recovery không đụng) cho tới khi backlog = 1000; có sẵn 1 operation SUCCEEDED trước khi seed.' `
        -InputData 'Request R1 (khi backlog=1000), retry R1 (khi backlog=999), request R2 (khi backlog=1000 trở lại).' `
        -Steps '1) Tạo operation hoàn tất D. 2) Seed tới 1000. 3) POST R1 => 503. 4) Replay D khi đầy (ghi nhận). 5) Đóng 1 seed (999) rồi gửi lại R1. 6) Seed lại tới 1000, POST R2 => 503. 7) Đóng toàn bộ seed.' `
        -Expected 'R1 lần 1: 503 và không có bản ghi; sau khi backlog=999 gửi lại R1: 202 rồi SUCCEEDED đúng 1 ledger; R2 khi 1000: 503; mọi seed vẫn PROCESSING nguyên vẹn cho tới khi test đóng; D không bị ảnh hưởng.' -Body {
        $fx = New-Fixture -Balance 0 -Tag ad02; $caller = Get-CallerFor 'AD-02'; $seedCaller = "bp-seed-$($script:Cfg.RunId)"
        $backlogSql = "SELECT COUNT(*) FROM operation_request WHERE operation='CREDIT' AND status='PROCESSING' AND retry_at IS NOT NULL"
        try {
            $dBody = New-CreditBody $fx (Get-ReqId 'AD-02' 'D') 100
            $d = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $dBody -Caller $caller -Label 'D (trước khi seed)'
            Assert-Equal $d.Final.Json.status 'SUCCEEDED' 'operation D hoàn tất trước khi seed'
            $existing = [int](Get-Scalar $backlogSql)
            $need = 1000 - $existing
            Add-Note "Backlog hiện có = $existing; seed thêm $need operation để chạm ngưỡng 1000."
            Invoke-MySql -Raw -Sql "INSERT INTO operation_request (id,caller_id,request_id,operation,fingerprint,canonical_payload,status,received_at,retry_at,fence,attempt_count) WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<$need) SELECT UUID(),'$seedCaller',CONCAT('seed-',n),'CREDIT',SHA2(CONCAT('seed-',n),256),JSON_OBJECT('seed',n),'PROCESSING',UTC_TIMESTAMP(6),UTC_TIMESTAMP(6)+INTERVAL 1 DAY,0,0 FROM s" | Out-Null
            Assert-Equal (Get-Scalar $backlogSql) 1000 'backlog = 1000 sau khi seed'

            $r1Body = New-CreditBody $fx (Get-ReqId 'AD-02' 'R1') 200
            $r1 = Invoke-Credit -AccountId $fx.AccountId -Body $r1Body -Caller $caller -Label 'R1 khi backlog=1000'
            Assert-Equal $r1.Status 503 'R1 bị Backpressure HTTP 503 (khác 202)'
            Add-Note "Body 503: $($r1.Body)"
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND request_id='$(Get-ReqId 'AD-02' 'R1')'") 0 'R1 không để lại operation_request'

            $rp = Invoke-Credit -AccountId $fx.AccountId -Body $dBody -Caller $caller -Label 'replay D khi backlog đầy'
            Add-Note "OBS-03: replay của operation đã SUCCEEDED khi backlog đầy trả HTTP $($rp.Status) (kỳ vọng thiết kế: replay là đọc lại kết quả đã có)."
            Assert-Equal (Get-Scalar "SELECT status FROM operation_request WHERE caller_id='$caller' AND request_id='$(Get-ReqId 'AD-02' 'D')'") 'SUCCEEDED' 'operation D vẫn SUCCEEDED, không bị ảnh hưởng'

            # backlog giảm xuống 999
            Invoke-MySql -Raw -Sql "UPDATE operation_request SET status='FAILED', result_code='TEST_CLOSED', retry_at=NULL, completed_at=UTC_TIMESTAMP(6) WHERE caller_id='$seedCaller' AND request_id='seed-1'" | Out-Null
            Assert-Equal (Get-Scalar $backlogSql) 999 'backlog = 999 sau khi đóng 1 seed'
            $r1b = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $r1Body -Caller $caller -Label 'R1 gửi lại khi backlog=999 (cùng requestId/payload)'
            Assert-Equal $r1b.Final.Json.status 'SUCCEEDED' 'R1 gửi lại được xử lý SUCCEEDED (hệ thống tiếp nhận trở lại)'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 2 'đúng 2 ledger (D và R1), R1 không bị ghi hai lần'

            # chạm ngưỡng lần nữa
            Invoke-MySql -Raw -Sql "UPDATE operation_request SET status='PROCESSING', result_code=NULL, retry_at=UTC_TIMESTAMP(6)+INTERVAL 1 DAY, completed_at=NULL WHERE caller_id='$seedCaller' AND request_id='seed-1'" | Out-Null
            Assert-Equal (Get-Scalar $backlogSql) 1000 'backlog = 1000 trở lại'
            $r2 = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'AD-02' 'R2') 300) -Caller $caller -Label 'R2 khi backlog=1000'
            Assert-Equal $r2.Status 503 'R2 bị 503 khi backlog = 1000'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$seedCaller' AND status='PROCESSING' AND attempt_count=0 AND fence=0") $need 'mọi operation seed vẫn PROCESSING nguyên vẹn (không bị xử lý/mất)'
        }
        finally {
            $closed = Close-OpenTestOps -Where "caller_id='$seedCaller'"
            Add-Note "Đã đóng $closed operation seed (FAILED/TEST_CLOSED) để dọn môi trường."
        }
        Assert-Equal (Get-Scalar $backlogSql) 0 'backlog về 0 sau khi dọn seed'
        $r3 = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'AD-02' 'R3') 400) -Caller $caller -Label 'R3 sau khi backlog giảm hẳn'
        Assert-Equal $r3.Final.Json.status 'SUCCEEDED' 'hệ thống nhận request bình thường trở lại'
    }

    # ---------------------------------------------------------------- AD-03 Queue đầy, không mất operation
    Invoke-TestCase -Id 'AD-03' -Group BACK -Title '700 operation khi toàn bộ worker bị chặn (queue RAM 500 bị vượt): không mất operation, xử lý đúng một lần sau khi nhả' `
        -Objective 'Operation đã được tiếp nhận (202) nhưng không vào được queue RAM vẫn nằm trong DB và được recovery xử lý; chỉ 4 worker chạy đồng thời; kết quả đối soát đúng.' `
        -Preconditions 'LOCK TABLES service_account WRITE chặn cả 4 worker; backlog 700 < 1000 (không kích hoạt Backpressure).' `
        -InputData '700 request, amount=10, ThrottleLimit=16; 503 (Semaphore) thì gửi lại đúng requestId/payload.' `
        -Steps '1) Giữ table lock. 2) Gửi 700 request. 3) Kiểm: 700 PROCESSING, đúng 4 worker bị chặn. 4) Nhả lock. 5) Chờ tất cả SUCCEEDED (scheduler nạp phần vượt queue). 6) Đối soát. 7) Gửi thêm một request.' `
        -Expected 'Mọi request cuối cùng nhận 202; trong khi chặn: 700 operation PROCESSING, 4 worker chờ lock, balance/ledger chưa đổi; sau nhả lock: 700 SUCCEEDED, 700 ledger, balance=7.000, version=700, chuỗi liền mạch; request mới vẫn được nhận.' -Body {
        $fx = New-Fixture -Balance 0 -Tag ad03; $caller = Get-CallerFor 'AD-03'
        $before = Get-AccountState -AccountId $fx.AccountId -Label 'before'
        $lock = Start-TableLock -Table 'service_account' -Name 'ad03'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $items = 1..700 | ForEach-Object { [pscustomobject]@{ AccountId = $fx.AccountId; SubscriberId = $fx.SubscriberId; RequestId = (Get-ReqId 'AD-03' $_); Amount = 10; Caller = $caller } }
            $res = Invoke-CreditParallel -Items $items -Throttle 16
            Add-Note "Gửi 700 request mất $([int]$sw.Elapsed.TotalSeconds)s"
            Save-ParallelSummary -Results $res -Label 'AD-03' | Out-Null
            Assert-Equal (@($res | Where-Object { $_.Status -eq 202 }).Count) 700 'cả 700 request cuối cùng được nhận với HTTP 202'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='PROCESSING'") 700 '700 operation ở trạng thái PROCESSING (202 chưa phải SUCCEEDED)'
            Assert-Equal (Get-MdlWaitersByInfo '%service_account%') 4 'đúng 4 worker bị chặn (WORKER_COUNT=4)'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND attempt_count=1") 4 'đúng 4 operation đã được lease'
            Add-Note "Queue RAM giới hạn 500; 700 - 4 (đang xử lý) = 696 operation chờ => ít nhất 196 operation không thể nằm trong queue RAM."
        }
        finally { Stop-TableLock $lock }
        $sw.Restart()
        $ok = Wait-NoProcessing -CallerLike $caller -TimeoutSec 240
        Add-Note "Drain 700 operation sau khi nhả lock mất $([int]$sw.Elapsed.TotalSeconds)s"
        Assert-True $ok 'cả 700 operation rời PROCESSING (không mất operation nào)'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'") 700 '700 operation SUCCEEDED'
        Add-Note "attempt_count tối đa = $(Get-Scalar "SELECT MAX(attempt_count) FROM operation_request WHERE caller_id='$caller'"); số operation phải lease >1 lần = $(Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND attempt_count>1")"
        Assert-Equal (Get-Scalar "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 7000 'tổng ledger = 7.000'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 700 -Prefix 'AD-03'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'AD-03'
        $again = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'AD-03' 'after') 10) -Caller $caller -Label 'request mới sau khi drain'
        Assert-Equal $again.Final.Json.status 'SUCCEEDED' 'hệ thống tiếp nhận request trở lại sau khi backlog giảm'
    }

    # ---------------------------------------------------------------- AD-05 shutdown / restart worker pool
    Invoke-TestCase -Id 'AD-05' -Group BACK -Title 'Shutdown graceful (Ctrl+C) khi worker đang bận, restart: Worker Pool dừng/khởi động đúng, operation đang xử lý được recovery đúng một lần' `
        -Objective 'Kiểm chứng @PreDestroy MoneyQueueWorker, tiến trình thoát được khi worker kẹt trong JDBC, instance mới khởi động lại đủ 4 worker và hoàn tất mọi operation.' `
        -Preconditions 'Table lock service_account chặn 4 worker; 6 operation đã Claim (4 đã lease, 2 chỉ trong queue RAM).' -InputData '6 request amount=100*k (tổng 2.100).' `
        -Steps '1) Giữ table lock, POST 6 request. 2) Gửi Ctrl+C tới đúng tiến trình instance test. 3) Đo thời gian thoát, đọc log shutdown. 4) Dọn kết nối mồ côi, nhả lock. 5) Khởi động lại. 6) MÔ PHỎNG hết lease (SQL) cho các operation đã lease. 7) Chờ SUCCEEDED, đối soát.' `
        -Expected 'Tiến trình thoát trong 60s; log có "Money workers shutdown requested"; không partial commit; instance mới log "Started 4 money workers"; 6 operation SUCCEEDED đúng một lần (ledger=6, balance=2.100).' -Body {
        $fx = New-Fixture -Balance 0 -Tag ad05; $caller = Get-CallerFor 'AD-05'
        $before = Get-AccountState -AccountId $fx.AccountId -Label 'before'
        $lock = Start-TableLock -Table 'service_account' -Name 'ad05'
        $oldLog = $script:App.LogFile
        try {
            foreach ($k in 1..6) {
                $r = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx (Get-ReqId 'AD-05' $k) (100 * $k)) -Caller $caller -Label "submit#$k"
                Assert-Equal $r.Status 202 "submit#$k HTTP 202"
            }
            Assert-True (Wait-Until -TimeoutSec 20 -IntervalMs 200 -Condition { (Get-MdlWaitersByInfo '%service_account%') -ge 4 }) 'worker bị chặn'
            $t0 = Get-Date
            $exited = Stop-TestAppGraceful -TimeoutSec 60
            $sec = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
            Add-Note "Gửi Ctrl+C; tiến trình thoát=$exited sau $sec s."
            if (-not $exited) { Stop-TestApp }
            Assert-True $exited 'tiến trình thoát graceful trong 60s (không treo vì worker kẹt JDBC)'
            $oldText = Get-AppLogText -File $oldLog
            Assert-True ($oldText -match 'Money workers shutdown requested') 'log có "Money workers shutdown requested" (@PreDestroy chạy)'
            $null = Stop-AppDbConnections
        }
        finally { Stop-TableLock $lock }
        Assert-True (Wait-Until -TimeoutSec 20 -Condition { (Get-AppOpenTrx) -eq 0 }) 'không còn transaction mở của app đã tắt'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before -Prefix 'sau-shutdown'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='PROCESSING'") 6 'cả 6 operation vẫn PROCESSING (không mất)'
        $null = Start-TestApp -Tag 'after-graceful'
        Assert-Equal (@(Get-LogMatches 'Started 4 money workers').Count) 1 'instance mới khởi động đủ 4 worker'
        $leased = Invoke-MySql -Sql "SELECT id FROM operation_request WHERE caller_id='$caller' AND attempt_count>=1"
        Add-Note "$(@($leased).Count) operation đã lease trước shutdown; MÔ PHỎNG hết lease cho chúng (SQL) để recovery chạy ngay."
        foreach ($o in $leased) { Expire-Lease -OperationId $o.id }
        Assert-True (Wait-NoProcessing -CallerLike $caller -TimeoutSec 90) 'cả 6 operation hoàn tất sau restart'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND status='SUCCEEDED'") 6 '6 operation SUCCEEDED'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 6 -Prefix 'AD-05'
        Assert-Equal (Get-Scalar "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 2100 'tổng ledger = 2.100'
        Assert-NoLeftoverLeaseOnCompleted -Where "caller_id='$caller'" -Prefix 'AD-05'
    }
}
