# Nhóm A: Validation, Business Logic (Transaction B) và Idempotency mở rộng.
# Giá trị giới hạn thực tế đọc từ source/application.yaml: max-credit-amount=10_000_000, max-balance=100_000_000.

function Invoke-GroupA {
    $maxCredit = 10000000L
    $maxBalance = 100000000L

    # ============================================================ Validation (trước Transaction A)
    foreach ($t in @(
            @{ Id = 'CR-02'; Amount = 0; Title = 'amountVnd = 0 bị từ chối bởi Bean Validation' },
            @{ Id = 'CR-03'; Amount = -1000; Title = 'amountVnd âm bị từ chối bởi Bean Validation' })) {
        $tc = $t
        Invoke-TestCase -Id $tc.Id -Group FUNC -Title $tc.Title `
            -Objective 'Lỗi validation phải bị chặn TRƯỚC Transaction A: HTTP 400, không tạo operation_request, không đổi số dư.' `
            -Preconditions 'Account ACTIVE số dư 1.000; instance test chạy.' `
            -InputData "POST /api/v1/accounts/{accountId}/credits, amountVnd=$($tc.Amount)" `
            -Steps '1) Tạo fixture. 2) POST credit. 3) Đếm operation_request theo (caller, requestId). 4) So sánh số dư/version/ledger.' `
            -Expected 'HTTP 400; 0 dòng operation_request; balance/version/ledger không đổi.' -Body {
            $fx = New-Fixture -Balance 1000 -Tag $tc.Id; $caller = Get-CallerFor $tc.Id; $req = Get-ReqId $tc.Id
            $before = Get-AccountState -AccountId $fx.AccountId -Label before
            $r = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req $tc.Amount) -Caller $caller -Label "amount=$($tc.Amount)"
            Assert-Equal $r.Status 400 'HTTP status'
            Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND request_id='$req'") 0 'không tạo operation_request (validation chạy trước Transaction A)'
            Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
        }
    }

    Invoke-TestCase -Id 'CR-04' -Group FUNC -Title 'amountVnd vượt max-credit-amount (10.000.000) => FAILED trong Transaction B' `
        -Objective 'Phân biệt lỗi nghiệp vụ (đã Claim, kết quả cuối FAILED/CREDIT_REJECTED) với lỗi validation.' `
        -Preconditions "Account ACTIVE số dư 1.000; telecom.money.max-credit-amount=$maxCredit." `
        -InputData "amountVnd=$($maxCredit + 1)" `
        -Steps '1) POST (kỳ vọng 202). 2) Chờ kết quả cuối bằng replay. 3) Kiểm operation_request + ledger.' `
        -Expected '202 PROCESSING rồi 200 FAILED code CREDIT_REJECTED; operation_request FAILED; balance/version/ledger không đổi; lease/retry đã xoá.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag cr04; $caller = Get-CallerFor 'CR-04'; $req = Get-ReqId 'CR-04'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $body = New-CreditBody $fx $req ($maxCredit + 1)
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $body -Caller $caller
        Assert-Equal $res.Final.Status 200 'HTTP của kết quả cuối (replay)'
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Assert-Equal $res.Final.Json.code 'CREDIT_REJECTED' 'result code'
        $op = Get-OpRow -Caller $caller -RequestId $req
        Assert-Equal $op.status 'FAILED' 'operation_request.status'
        Assert-Equal $op.result_code 'CREDIT_REJECTED' 'operation_request.result_code'
        Assert-True ($null -eq $op.lease_until -and $null -eq $op.retry_at -and $null -eq $op.lease_owner) 'retry_at/lease_owner/lease_until đã xoá'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
    }

    Invoke-TestCase -Id 'CR-05' -Group FUNC -Title 'Biên: amountVnd = max-credit-amount (10.000.000) được chấp nhận' `
        -Objective 'Xác nhận biên trên của một lần cộng là inclusive.' -Preconditions 'Account ACTIVE số dư 0.' -InputData "amountVnd=$maxCredit" `
        -Steps '1) POST. 2) Chờ SUCCEEDED. 3) Đối soát ledger.' -Expected 'SUCCEEDED; balance=10.000.000; version=1; 1 ledger với balance_before=0, balance_after=10.000.000.' -Body {
        $fx = New-Fixture -Balance 0 -Tag cr05; $caller = Get-CallerFor 'CR-05'; $req = Get-ReqId 'CR-05'
        Get-AccountState -AccountId $fx.AccountId -Label before | Out-Null
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req $maxCredit) -Caller $caller
        Assert-Equal $res.Final.Json.status 'SUCCEEDED' 'operation status'
        Assert-Equal $res.Final.Json.financial.balanceBefore 0 'financial.balanceBefore'
        Assert-Equal $res.Final.Json.financial.balanceAfter $maxCredit 'financial.balanceAfter'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 1 -Prefix 'CR-05'
    }

    Invoke-TestCase -Id 'CR-06' -Group FUNC -Title 'Account không tồn tại => FAILED/ACCOUNT_NOT_FOUND' `
        -Objective 'Lỗi nghiệp vụ trong Transaction B khi accountId không có trong DB.' -Preconditions 'accountId ngẫu nhiên, không tồn tại.' `
        -InputData 'accountId/subscriberId = GUID ngẫu nhiên' -Steps '1) POST. 2) Chờ kết quả cuối. 3) Kiểm operation_request.' `
        -Expected '202 rồi FAILED code ACCOUNT_NOT_FOUND; không có ledger nào cho account đó.' -Body {
        $acc = [guid]::NewGuid().ToString(); $sub = [guid]::NewGuid().ToString(); $caller = Get-CallerFor 'CR-06'; $req = Get-ReqId 'CR-06'
        $body = [ordered]@{ requestId = $req; subscriberId = $sub; amountVnd = 1000 }
        $res = Invoke-CreditAndAwait -AccountId $acc -Body $body -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Assert-Equal $res.Final.Json.code 'ACCOUNT_NOT_FOUND' 'result code'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction WHERE account_id='$acc'") 0 'không có ledger'
        Assert-Equal (Get-OpRow -Caller $caller -RequestId $req).status 'FAILED' 'operation_request.status'
    }

    Invoke-TestCase -Id 'CR-07' -Group FUNC -Title 'Subscriber không khớp Account => FAILED/SUBSCRIBER_MISMATCH' `
        -Objective 'Không cho cộng tiền khi subscriberId trong body không sở hữu account.' -Preconditions 'Hai fixture A và B; credit gửi accountId của A với subscriberId của B.' `
        -InputData 'accountId=A, subscriberId=B' -Steps '1) POST. 2) Chờ kết quả cuối. 3) Kiểm số dư A và B.' `
        -Expected 'FAILED/SUBSCRIBER_MISMATCH; số dư & version của A và B không đổi; không ledger.' -Body {
        $a = New-Fixture -Balance 1000 -Tag cr07a; $b = New-Fixture -Balance 2000 -Tag cr07b
        $caller = Get-CallerFor 'CR-07'; $req = Get-ReqId 'CR-07'
        $ba = Get-AccountState -AccountId $a.AccountId -Label A-before; $bb = Get-AccountState -AccountId $b.AccountId -Label B-before
        $body = [ordered]@{ requestId = $req; subscriberId = $b.SubscriberId; amountVnd = 500 }
        $res = Invoke-CreditAndAwait -AccountId $a.AccountId -Body $body -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Assert-Equal $res.Final.Json.code 'SUBSCRIBER_MISMATCH' 'result code'
        Assert-AccountUnchanged -AccountId $a.AccountId -Before $ba -Prefix 'A'
        Assert-AccountUnchanged -AccountId $b.AccountId -Before $bb -Prefix 'B'
    }

    Invoke-TestCase -Id 'CR-08' -Group FUNC -Title 'Account không ACTIVE (EXPIRED) => FAILED/ACCOUNT_NOT_ACTIVE' `
        -Objective 'Account trạng thái EXPIRED không được cộng tiền.' -Preconditions 'Account status=EXPIRED, số dư 1.000.' -InputData 'amountVnd=500' `
        -Steps '1) POST. 2) Chờ kết quả cuối. 3) Đối soát.' -Expected 'FAILED/ACCOUNT_NOT_ACTIVE; balance/version/ledger không đổi.' -Body {
        $fx = New-Fixture -Balance 1000 -AccountStatus 'EXPIRED' -Tag cr08; $caller = Get-CallerFor 'CR-08'; $req = Get-ReqId 'CR-08'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 500) -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Assert-Equal $res.Final.Json.code 'ACCOUNT_NOT_ACTIVE' 'result code'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
    }

    Invoke-TestCase -Id 'CR-09' -Group FUNC -Title 'Số dư sau khi cộng vượt max-balance (100.000.000) => FAILED, không đổi tiền' `
        -Objective 'Hành vi: giao dịch bị từ chối an toàn khi vượt trần số dư.' -Preconditions "Account ACTIVE số dư 95.000.000; max-balance=$maxBalance." -InputData 'amountVnd=6.000.000 (95M + 6M = 101M)' `
        -Steps '1) POST. 2) Chờ kết quả cuối. 3) Đối soát.' -Expected 'operation FAILED; balance=95.000.000, version=0, không ledger.' -Body {
        $fx = New-Fixture -Balance 95000000 -Tag cr09; $caller = Get-CallerFor 'CR-09'; $req = Get-ReqId 'CR-09'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 6000000) -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Add-Note "result code thực tế = $($res.Final.Json.code); message = $($res.Final.Json.message)"
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
    }

    Invoke-TestCase -Id 'CR-09B' -Group FUNC -Title 'Mã lỗi khi vượt trần số dư phải là BALANCE_LIMIT_EXCEEDED (theo api-contract)' `
        -Objective 'Đối chiếu mã lỗi với docs/04-design/api-contract.md (ma trận lỗi 422 liệt kê BALANCE_LIMIT_EXCEEDED) và nhánh failCredit("BALANCE_LIMIT_EXCEEDED") trong MoneyService.' `
        -Preconditions "Account ACTIVE số dư 95.000.000." -InputData 'amountVnd=6.000.000' -Steps '1) POST. 2) Đọc result code của kết quả cuối.' `
        -Expected 'code = BALANCE_LIMIT_EXCEEDED.' -Body {
        $fx = New-Fixture -Balance 95000000 -Tag cr09b; $caller = Get-CallerFor 'CR-09B'; $req = Get-ReqId 'CR-09B'
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 6000000) -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'operation status'
        Assert-Equal $res.Final.Json.code 'BALANCE_LIMIT_EXCEEDED' 'result code phải phân biệt trần số dư (DEF-002)'
    }

    Invoke-TestCase -Id 'CR-10' -Group FUNC -Title 'Biên: số dư sau cộng = max-balance (100.000.000) được chấp nhận' `
        -Objective 'Xác nhận biên trần số dư là inclusive.' -Preconditions 'Account ACTIVE số dư 90.000.000.' -InputData 'amountVnd=10.000.000' `
        -Steps '1) POST. 2) Chờ SUCCEEDED. 3) Đối soát.' -Expected 'SUCCEEDED; balance=100.000.000; 1 ledger đúng số học.' -Body {
        $fx = New-Fixture -Balance 90000000 -Tag cr10; $caller = Get-CallerFor 'CR-10'; $req = Get-ReqId 'CR-10'
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 10000000) -Caller $caller
        Assert-Equal $res.Final.Json.status 'SUCCEEDED' 'operation status'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 90000000 -ExpectedSuccessCount 1 -Prefix 'CR-10'
    }

    Invoke-TestCase -Id 'CR-11' -Group FUNC -Title 'Thiếu / rỗng X-Caller-Id phải trả HTTP 400' `
        -Objective 'Lỗi xác thực danh tính caller phải là lỗi client 4xx, không phải 500; không tạo operation.' -Preconditions 'Body hợp lệ.' `
        -InputData 'Không gửi header; header rỗng; header chỉ có khoảng trắng' -Steps '1) POST không header. 2) POST header rỗng. 3) POST header "   ". 4) Đếm operation_request.' `
        -Expected 'Cả 3 trường hợp HTTP 400 (4xx); không có operation_request mới.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag cr11; $req = Get-ReqId 'CR-11'
        $before = Get-Scalar 'SELECT COUNT(*) FROM operation_request'
        $body = New-CreditBody $fx $req 100
        $r1 = Invoke-Credit -AccountId $fx.AccountId -Body $body -NoCaller -Label 'không có header'
        Assert-Equal $r1.Status 400 'thiếu header X-Caller-Id => HTTP (DEF-001: thực tế 500)'
        $r2 = Invoke-Credit -AccountId $fx.AccountId -Body $body -Caller '' -Label 'header rỗng'
        Assert-Equal $r2.Status 400 'header X-Caller-Id rỗng => HTTP'
        $r3 = Invoke-Credit -AccountId $fx.AccountId -Body $body -Caller '   ' -Label 'header khoảng trắng'
        Assert-Equal $r3.Status 400 'header X-Caller-Id chỉ có khoảng trắng => HTTP'
        Assert-Equal (Get-Scalar 'SELECT COUNT(*) FROM operation_request') $before 'không tạo operation_request nào'
        Assert-True ($r1.Status -lt 500) 'KHÔNG được trả 5xx cho lỗi do client (DEF-001)'
    }

    Invoke-TestCase -Id 'CR-12' -Group FUNC -Title 'X-Caller-Id sai định dạng bị từ chối HTTP 400' `
        -Objective 'HeaderIdentityResolver chỉ cho phép [A-Za-z0-9_-]{1,64}.' -Preconditions 'Body hợp lệ.' `
        -InputData '"bad id!", "a b", 65 ký tự, a;b, a/b (Unicode không thử được: .NET HttpClient không gửi header non-ASCII)' -Steps 'POST từng giá trị; đếm operation_request.' -Expected 'Mọi trường hợp HTTP 400; không tạo operation.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag cr12; $req = Get-ReqId 'CR-12'
        $before = Get-Scalar 'SELECT COUNT(*) FROM operation_request'
        foreach ($c in @('bad id!', 'a b', ('x' * 65), 'a;b', 'a/b')) {
            $r = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 100) -Caller $c -Label "caller='$c'"
            Assert-Equal $r.Status 400 "caller '$($c.Substring(0, [Math]::Min(12, $c.Length)))…' (len=$($c.Length))"
        }
        Assert-Equal (Get-Scalar 'SELECT COUNT(*) FROM operation_request') $before 'không tạo operation_request nào'
    }

    Invoke-TestCase -Id 'CR-13' -Group FUNC -Title 'Request body không hợp lệ bị từ chối trước Transaction A' `
        -Objective 'Malformed JSON, thiếu/null trường, UUID sai, requestId quá dài, kiểu dữ liệu sai, Content-Type sai.' -Preconditions 'Account hợp lệ.' `
        -InputData '13 body/header không hợp lệ (xem http.json)' -Steps 'POST từng body; đếm operation_request theo caller.' `
        -Expected 'HTTP 400 (hoặc 415 với Content-Type sai) cho mọi trường hợp; 0 operation_request.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag cr13; $caller = Get-CallerFor 'CR-13'; $sid = $fx.SubscriberId
        $cases = @(
            @{ n = 'JSON hỏng'; b = '{"requestId":'; e = 400 },
            @{ n = 'body rỗng'; b = ''; e = 400 },
            @{ n = 'mảng thay vì object'; b = '[]'; e = 400 },
            @{ n = 'thiếu amountVnd'; b = "{`"requestId`":`"r1`",`"subscriberId`":`"$sid`"}"; e = 400 },
            @{ n = 'amountVnd = null'; b = "{`"requestId`":`"r1`",`"subscriberId`":`"$sid`",`"amountVnd`":null}"; e = 400 },
            @{ n = 'amountVnd = "abc"'; b = "{`"requestId`":`"r1`",`"subscriberId`":`"$sid`",`"amountVnd`":`"abc`"}"; e = 400 },
            @{ n = 'amountVnd tràn long'; b = "{`"requestId`":`"r1`",`"subscriberId`":`"$sid`",`"amountVnd`":9223372036854775808}"; e = 400 },
            @{ n = 'thiếu requestId'; b = "{`"subscriberId`":`"$sid`",`"amountVnd`":100}"; e = 400 },
            @{ n = 'requestId toàn khoảng trắng'; b = "{`"requestId`":`"   `",`"subscriberId`":`"$sid`",`"amountVnd`":100}"; e = 400 },
            @{ n = 'requestId dài 129 ký tự'; b = "{`"requestId`":`"$('r' * 129)`",`"subscriberId`":`"$sid`",`"amountVnd`":100}"; e = 400 },
            @{ n = 'subscriberId = null'; b = '{"requestId":"r1","subscriberId":null,"amountVnd":100}'; e = 400 },
            @{ n = 'subscriberId không phải UUID'; b = '{"requestId":"r1","subscriberId":"not-a-uuid","amountVnd":100}'; e = 400 },
            @{ n = 'Content-Type text/plain'; b = "{`"requestId`":`"r1`",`"subscriberId`":`"$sid`",`"amountVnd`":100}"; e = 415; ct = 'text/plain' }
        )
        foreach ($c in $cases) {
            $ct = if ($c.ct) { $c.ct } else { 'application/json' }
            $r = Invoke-Credit -AccountId $fx.AccountId -RawBody $c.b -Caller $caller -ContentType $ct -Label $c.n
            Assert-Equal $r.Status $c.e $c.n
        }
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller'") 0 'không có operation_request nào được tạo'
    }

    Invoke-TestCase -Id 'CR-14' -Group FUNC -Title 'accountId trên đường dẫn không phải UUID => HTTP 400' `
        -Objective 'Path variable UUID không hợp lệ.' -Preconditions 'Không cần fixture.' -InputData 'accountId=not-a-uuid; accountId rỗng' `
        -Steps 'POST tới 2 đường dẫn sai.' -Expected 'HTTP 400 và không tạo operation_request.' -Body {
        $caller = Get-CallerFor 'CR-14'
        $body = '{"requestId":"r1","subscriberId":"00000000-0000-0000-0000-000000000001","amountVnd":100}'
        $r = Invoke-Credit -PathOverride '/api/v1/accounts/not-a-uuid/credits' -RawBody $body -Caller $caller -Label 'path=not-a-uuid'
        Assert-Equal $r.Status 400 'accountId không phải UUID'
        $r2 = Invoke-Credit -PathOverride '/api/v1/accounts//credits' -RawBody $body -Caller $caller -Label 'path rỗng'
        Assert-True ($r2.Status -ge 400 -and $r2.Status -lt 500) "accountId rỗng trả 4xx (thực tế $($r2.Status))"
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller'") 0 'không có operation_request'
    }

    Invoke-TestCase -Id 'CR-15' -Group FUNC -Title 'amountVnd thập phân (100.5) không được âm thầm cắt thành 100' `
        -Objective 'API tiền không được làm tròn/cắt phần thập phân âm thầm; số tiền VND là số nguyên.' -Preconditions 'Account ACTIVE số dư 1.000.' -InputData 'amountVnd=100.5' `
        -Steps '1) POST amountVnd=100.5. 2) Nếu được nhận, chờ kết quả và đọc số tiền thực cộng.' -Expected 'HTTP 400 (từ chối), không tạo operation.' -Body {
        $fx = New-Fixture -Balance 1000 -Tag cr15; $caller = Get-CallerFor 'CR-15'; $req = Get-ReqId 'CR-15'
        $raw = "{`"requestId`":`"$req`",`"subscriberId`":`"$($fx.SubscriberId)`",`"amountVnd`":100.5}"
        $r = Invoke-Credit -AccountId $fx.AccountId -RawBody $raw -Caller $caller -Label 'amountVnd=100.5'
        if ($r.Status -eq 202) {
            Start-Sleep -Seconds 4
            $st = Get-AccountState -AccountId $fx.AccountId -Label after-wait
            Add-Note "Server nhận 202; số dư sau khi xử lý = $($st.Balance) (ban đầu 1000) => số tiền thực cộng = $($st.Balance - 1000)"
        }
        Assert-Equal $r.Status 400 'amountVnd thập phân bị từ chối (DEF-003: thực tế bị chấp nhận và cắt phần thập phân)'
    }

    Invoke-TestCase -Id 'CR-16' -Group FUNC -Title 'Số dư lưu sẵn đã vượt max-balance => operation phải kết thúc FAILED, không treo PROCESSING' `
        -Objective 'Kiểm tra nhánh IllegalArgumentException("Invalid balance") trong MoneyService.processCreditOnce.' `
        -Preconditions 'Account ACTIVE số dư 100.000.001 (> max-balance, dựng bằng SQL).' -InputData 'amountVnd=1.000' `
        -Steps '1) POST. 2) Chờ tối đa 12s xem operation có về trạng thái cuối. 3) Đọc operation_request.' `
        -Expected 'operation FAILED với mã lỗi nghiệp vụ (số dư sau cộng chắc chắn vượt trần); không đổi tiền.' -Body {
        $fx = New-Fixture -Balance 100000001 -Tag cr16; $caller = Get-CallerFor 'CR-16'; $req = Get-ReqId 'CR-16'
        $before = Get-AccountState -AccountId $fx.AccountId -Label before
        $first = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller
        Assert-Equal $first.Status 202 'HTTP nhận operation'
        $done = Wait-Until -TimeoutSec 12 -What 'operation kết thúc' -Condition { (Get-OpRow -Caller $caller -RequestId $req -NoLog).status -ne 'PROCESSING' }
        $op = Get-OpRow -Caller $caller -RequestId $req
        Add-Note "Sau 12s: status=$($op.status) result_code=$($op.result_code) attempt_count=$($op.attempt_count) retry_in_s=$($op.retry_in_s); log worker: $((Get-LogMatches 'Money worker failed').Count) dòng lỗi"
        Assert-True $done 'operation đạt trạng thái cuối (DEF-004: thực tế treo PROCESSING, bị retry tới RECOVERY_EXHAUSTED)'
        Assert-Equal $op.status 'FAILED' 'operation_request.status'
        Assert-AccountUnchanged -AccountId $fx.AccountId -Before $before
        # Dọn operation treo do chính test tạo để không ảnh hưởng backlog/recovery các test sau
        $closed = Close-OpenTestOps -Where "caller_id='$caller'"
        if ($closed) { Add-Note "Đã đóng thủ công $closed operation treo của test này (TEST_CLOSED) để dọn môi trường." }
    }

    Invoke-TestCase -Id 'CR-17' -Group FUNC -Title 'Mốc thời gian received_at / eligibility_checked_at được lưu đúng UTC (không lệch theo múi giờ JVM)' `
        -Objective 'Các cột DATETIME(6) lưu UTC (theo cấu hình connectionTimeZone=UTC, DB +00:00); received_at phải gần completed_at (sinh bởi UTC_TIMESTAMP trong SQL) và eligibility_checked_at gần recorded_at.' `
        -Preconditions 'Account ACTIVE số dư 0; JVM của instance test chạy theo múi giờ máy (UTC+7 trên máy này).' -InputData 'amountVnd=1.000' `
        -Steps '1) POST và chờ SUCCEEDED. 2) Đọc received_at, completed_at, eligibility_checked_at, recorded_at. 3) So sánh chênh lệch.' `
        -Expected '|completed_at - received_at| <= 30s và |recorded_at - eligibility_checked_at| <= 30s.' -Body {
        $fx = New-Fixture -Balance 0 -Tag cr17; $caller = Get-CallerFor 'CR-17'; $req = Get-ReqId 'CR-17'
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 1000) -Caller $caller
        Assert-Equal $res.Final.Json.status 'SUCCEEDED' 'operation SUCCEEDED'
        $t = Invoke-MySql -Sql "SELECT DATE_FORMAT(o.received_at,'%Y-%m-%d %H:%i:%s') AS received_at, DATE_FORMAT(o.completed_at,'%Y-%m-%d %H:%i:%s') AS completed_at, TIMESTAMPDIFF(SECOND, o.received_at, o.completed_at) AS recv_to_done_s, DATE_FORMAT(f.eligibility_checked_at,'%Y-%m-%d %H:%i:%s') AS eligibility_checked_at, DATE_FORMAT(f.recorded_at,'%Y-%m-%d %H:%i:%s') AS recorded_at, TIMESTAMPDIFF(SECOND, f.eligibility_checked_at, f.recorded_at) AS elig_to_recorded_s FROM operation_request o JOIN financial_transaction f ON f.operation_request_id=o.id WHERE o.caller_id='$caller' AND o.request_id='$req'"
        Add-Note "received_at=$($t[0].received_at) completed_at=$($t[0].completed_at) (chênh $($t[0].recv_to_done_s)s); eligibility_checked_at=$($t[0].eligibility_checked_at) recorded_at=$($t[0].recorded_at) (chênh $($t[0].elig_to_recorded_s)s)"
        Assert-True ([math]::Abs([long]$t[0].recv_to_done_s) -le 30) "received_at lệch $($t[0].recv_to_done_s)s so với completed_at (DEF-007)"
        Assert-True ([math]::Abs([long]$t[0].elig_to_recorded_s) -le 30) "eligibility_checked_at lệch $($t[0].elig_to_recorded_s)s so với recorded_at (DEF-007)"
    }
    # ============================================================ Idempotency mở rộng
    Invoke-TestCase -Id 'ID-04' -Group IDEM -Title 'Replay operation đã FAILED trả lại đúng kết quả cũ' `
        -Objective 'Replay (cùng caller/requestId/payload) của operation FAILED phải trả HTTP 200 với cùng correlationId/code, không tạo thêm bản ghi.' `
        -Preconditions 'Account EXPIRED.' -InputData 'amountVnd=500, replay 3 lần' -Steps '1) POST -> FAILED. 2) Replay 3 lần. 3) Đếm operation_request/ledger.' `
        -Expected 'Mỗi replay: 200, status FAILED, code ACCOUNT_NOT_ACTIVE, cùng correlationId; đúng 1 operation_request; 0 ledger.' -Body {
        $fx = New-Fixture -Balance 1000 -AccountStatus 'EXPIRED' -Tag id04; $caller = Get-CallerFor 'ID-04'; $req = Get-ReqId 'ID-04'
        $body = New-CreditBody $fx $req 500
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $body -Caller $caller
        Assert-Equal $res.Final.Json.status 'FAILED' 'kết quả cuối'
        $corr = $res.Final.Json.correlationId
        for ($i = 1; $i -le 3; $i++) {
            $rp = Invoke-Credit -AccountId $fx.AccountId -Body $body -Caller $caller -Label "replay#$i"
            Assert-Equal $rp.Status 200 "replay#$i HTTP"
            Assert-Equal $rp.Json.status 'FAILED' "replay#$i status"
            Assert-Equal $rp.Json.code 'ACCOUNT_NOT_ACTIVE' "replay#$i code"
            Assert-Equal $rp.Json.correlationId $corr "replay#$i correlationId giữ nguyên"
        }
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND request_id='$req'") 1 'đúng 1 operation_request'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction WHERE account_id='$($fx.AccountId)'") 0 'không ledger'
    }

    Invoke-TestCase -Id 'ID-05' -Group IDEM -Title 'Cùng requestId nhưng khác caller là hai operation độc lập' `
        -Objective 'Khoá idempotency là (caller_id, operation, request_id).' -Preconditions 'Account ACTIVE số dư 0.' -InputData 'requestId giống nhau, caller A và B, amountVnd=1.000' `
        -Steps '1) POST với caller A. 2) POST với caller B cùng requestId/payload. 3) Chờ cả hai SUCCEEDED.' `
        -Expected 'Hai operation_request khác nhau, hai ledger, balance=2.000, version=2.' -Body {
        $fx = New-Fixture -Balance 0 -Tag id05; $cA = (Get-CallerFor 'ID-05') + '-a'; $cB = (Get-CallerFor 'ID-05') + '-b'; $req = Get-ReqId 'ID-05'
        $body = New-CreditBody $fx $req 1000
        $a = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $body -Caller $cA -Label 'callerA'
        $b = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $body -Caller $cB -Label 'callerB'
        Assert-Equal $a.Final.Json.status 'SUCCEEDED' 'caller A'
        Assert-Equal $b.Final.Json.status 'SUCCEEDED' 'caller B'
        Assert-True ($a.Final.Json.correlationId -ne $b.Final.Json.correlationId) 'hai operation khác nhau'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 2 -Prefix 'ID-05'
    }

    Invoke-TestCase -Id 'ID-06' -Group IDEM -Title 'Cùng requestId, khác accountId trên đường dẫn => 409 IDEMPOTENCY_CONFLICT' `
        -Objective 'Fingerprint phải bao gồm accountId.' -Preconditions 'Hai account A và B; operation đầu đã SUCCEEDED trên A.' `
        -InputData 'requestId trùng; lần 2 gửi tới accountId của B (cùng subscriberId/amount)' -Steps '1) POST A -> SUCCEEDED. 2) POST cùng requestId/body tới /accounts/{B}/credits.' `
        -Expected 'Lần 2 HTTP 409; B không đổi; A chỉ cộng một lần.' -Body {
        $a = New-Fixture -Balance 0 -Tag id06a; $b = New-Fixture -Balance 0 -Tag id06b; $caller = Get-CallerFor 'ID-06'; $req = Get-ReqId 'ID-06'
        $res = Invoke-CreditAndAwait -AccountId $a.AccountId -Body (New-CreditBody $a $req 1000) -Caller $caller
        Assert-Equal $res.Final.Json.status 'SUCCEEDED' 'lần 1'
        $bb = Get-AccountState -AccountId $b.AccountId -Label B-before
        $r2 = Invoke-Credit -AccountId $b.AccountId -Body (New-CreditBody $a $req 1000) -Caller $caller -Label 'cùng requestId, khác accountId'
        Assert-Equal $r2.Status 409 'HTTP 409'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM operation_request WHERE caller_id='$caller' AND request_id='$req'") 1 'vẫn đúng 1 operation_request'
        Assert-AccountUnchanged -AccountId $b.AccountId -Before $bb -Prefix 'B'
        Assert-LedgerInvariants -AccountId $a.AccountId -InitialBalance 0 -ExpectedSuccessCount 1 -Prefix 'A'
    }

    Invoke-TestCase -Id 'ID-07' -Group IDEM -Title 'Cùng requestId, khác subscriberId hoặc amount => 409; khác amount khi đang PROCESSING cũng 409' `
        -Objective 'Mọi sai khác trong payload (subscriberId, amountVnd) bị phát hiện, kể cả khi operation đầu chưa hoàn tất.' `
        -Preconditions 'Account ACTIVE số dư 0; session giữ row lock để operation đầu ở trạng thái PROCESSING.' -InputData 'amount 1.000 (gốc), 2.000, subscriberId khác' `
        -Steps '1) Giữ row lock. 2) POST gốc (202). 3) POST amount khác (409). 4) POST subscriberId khác (409). 5) Nhả lock, chờ SUCCEEDED.' `
        -Expected 'Hai lần sai khác đều 409; sau khi nhả lock chỉ có đúng 1 ledger với amount gốc 1.000.' -Body {
        $fx = New-Fixture -Balance 0 -Tag id07; $other = New-Fixture -Balance 0 -Tag id07o; $caller = Get-CallerFor 'ID-07'; $req = Get-ReqId 'ID-07'
        $orig = New-CreditBody $fx $req 1000
        $lock = Start-AccountLock -AccountId $fx.AccountId -Name 'id07'
        try {
            $r1 = Invoke-Credit -AccountId $fx.AccountId -Body $orig -Caller $caller -Label 'gốc (đang bị chặn)'
            Assert-Equal $r1.Status 202 'gốc 202'
            $r2 = Invoke-Credit -AccountId $fx.AccountId -Body (New-CreditBody $fx $req 2000) -Caller $caller -Label 'khác amount'
            Assert-Equal $r2.Status 409 'khác amount => 409'
            $diffSub = [ordered]@{ requestId = $req; subscriberId = $other.SubscriberId; amountVnd = 1000 }
            $r3 = Invoke-Credit -AccountId $fx.AccountId -Body $diffSub -Caller $caller -Label 'khác subscriberId'
            Assert-Equal $r3.Status 409 'khác subscriberId => 409'
        }
        finally { Stop-AccountLock $lock }
        $final = Wait-CreditFinal -AccountId $fx.AccountId -Body $orig -Caller $caller -TimeoutSec 30
        Assert-Equal $final.Json.status 'SUCCEEDED' 'operation gốc hoàn tất'
        Assert-Equal $final.Json.financial.amountVnd 1000 'amount ghi sổ là 1.000 (không phải 2.000)'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 1 -Prefix 'ID-07'
    }

    Invoke-TestCase -Id 'ID-08' -Group IDEM -Title 'Thứ tự khóa JSON/khoảng trắng/UUID hoa-thường không tạo operation mới' `
        -Objective 'Fingerprint dựa trên payload chuẩn hoá (accountId, subscriberId, amountVnd), không phụ thuộc cách viết JSON.' -Preconditions 'Account ACTIVE số dư 0.' `
        -InputData 'Body gốc; body đảo thứ tự khóa + thêm khoảng trắng; body với subscriberId viết HOA' -Steps '1) POST gốc, chờ SUCCEEDED. 2) Replay với 2 biến thể.' `
        -Expected 'Cả hai biến thể trả 200 với cùng correlationId; chỉ 1 ledger.' -Body {
        $fx = New-Fixture -Balance 0 -Tag id08; $caller = Get-CallerFor 'ID-08'; $req = Get-ReqId 'ID-08'
        $orig = New-CreditBody $fx $req 1000
        $res = Invoke-CreditAndAwait -AccountId $fx.AccountId -Body $orig -Caller $caller
        Assert-Equal $res.Final.Json.status 'SUCCEEDED' 'gốc'
        $v1 = "{  `"amountVnd`" : 1000 ,`n `"subscriberId`":`"$($fx.SubscriberId)`", `"requestId`":`"$req`" }"
        $r1 = Invoke-Credit -AccountId $fx.AccountId -RawBody $v1 -Caller $caller -Label 'đảo thứ tự khóa + khoảng trắng'
        Assert-Equal $r1.Status 200 'biến thể 1 HTTP'
        Assert-Equal $r1.Json.correlationId $res.Final.Json.correlationId 'biến thể 1 cùng correlationId'
        $v2 = "{`"requestId`":`"$req`",`"subscriberId`":`"$($fx.SubscriberId.ToUpper())`",`"amountVnd`":1000}"
        $r2 = Invoke-Credit -AccountId $fx.AccountId -RawBody $v2 -Caller $caller -Label 'subscriberId viết HOA'
        Assert-Equal $r2.Status 200 'biến thể 2 HTTP'
        Assert-Equal $r2.Json.correlationId $res.Final.Json.correlationId 'biến thể 2 cùng correlationId'
        Assert-LedgerInvariants -AccountId $fx.AccountId -InitialBalance 0 -ExpectedSuccessCount 1 -Prefix 'ID-08'
    }
}

