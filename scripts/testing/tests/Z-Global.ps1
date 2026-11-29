# Nhóm Z: bất biến toàn cục - chạy cuối cùng, đối soát toàn bộ DB test sau mọi kịch bản.

function Invoke-GroupZ {
    Invoke-TestCase -Id 'GLOBAL-01' -Group CONC -Title 'Đối soát toàn cục DB test sau mọi kịch bản (ledger, số dư, lease, transaction mở)' `
        -Objective 'Các bất biến tài chính/ vận hành đúng trên TOÀN BỘ dữ liệu do bộ test tạo (không chỉ từng test).' `
        -Preconditions 'Đã chạy các nhóm A-E trên cùng DB telecom_credit_it.' -InputData 'Toàn bộ operation_request / financial_transaction / service_account trong DB test.' `
        -Steps 'Chạy các truy vấn đối soát toàn cục; kiểm INNODB_TRX, kết nối app, log HikariCP.' `
        -Expected 'Không ledger sai số học; mỗi operation CREDIT SUCCEEDED có đúng 1 ledger và ngược lại; số dư account = balance_after cao nhất của ledger (credit-only); operation hoàn tất không còn lease/retry; không transaction mở; không rò connection.' -Body {
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction WHERE balance_after <> balance_before + amount_vnd OR amount_vnd <= 0") 0 'không ledger sai số học'
        $succNoLedger = Get-Scalar "SELECT COUNT(*) FROM operation_request o WHERE o.operation='CREDIT' AND o.status='SUCCEEDED' AND o.caller_id NOT LIKE 'junit-%' AND NOT EXISTS (SELECT 1 FROM financial_transaction f WHERE f.operation_request_id=o.id)"
        # Operation SUCCEEDED nhưng không có ledger: loại trừ dòng seed/ dọn (TEST_CLOSED có status FAILED nên không rơi vào đây)
        Assert-Equal $succNoLedger 0 'mọi operation CREDIT SUCCEEDED đều có ledger'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM financial_transaction f JOIN operation_request o ON o.id=f.operation_request_id WHERE o.status <> 'SUCCEEDED'") 0 'mọi ledger đều thuộc operation SUCCEEDED (không ledger mồ côi / partial commit)'
        Assert-Equal (Get-Scalar "SELECT COUNT(*) FROM (SELECT operation_request_id FROM financial_transaction GROUP BY operation_request_id HAVING COUNT(*)>1) d") 0 'không operation nào có >1 ledger'
        $drift = Get-Scalar @"
SELECT COUNT(*) FROM service_account a JOIN (SELECT account_id, MAX(balance_after) AS mx, SUM(amount_vnd) AS s, COUNT(*) AS c FROM financial_transaction GROUP BY account_id) l ON l.account_id=a.id
WHERE a.version <> l.c OR a.balance_vnd < l.mx
"@
        Assert-Equal $drift 0 'account có ledger: version == số ledger và balance >= balance_after lớn nhất (credit-only)'
        Assert-NoLeftoverLeaseOnCompleted -Prefix 'GLOBAL'
        Assert-Equal (Get-AppOpenTrx) 0 'không còn transaction mở của app'
        Assert-True ((Get-AppDbThreads) -le 10) 'kết nối của app <= maximum-pool-size(10)'
        Assert-Equal (@(Get-LogMatches 'Apparent connection leak').Count) 0 'không có cảnh báo rò connection của HikariCP (instance hiện tại)'
        $stats = Invoke-MySql -Sql "SELECT status, COALESCE(result_code,'-') AS result_code, COUNT(*) AS n FROM operation_request GROUP BY status, result_code ORDER BY status, result_code"
        Add-Note ("Thống kê operation_request toàn DB test: " + (($stats | ForEach-Object { "$($_.status)/$($_.result_code)=$($_.n)" }) -join ', '))
        $tot = Invoke-MySql -Sql "SELECT (SELECT COUNT(*) FROM operation_request) AS operations, (SELECT COUNT(*) FROM financial_transaction) AS ledgers, (SELECT COUNT(*) FROM service_account) AS accounts"
        Add-Note "Tổng: operations=$($tot[0].operations) ledgers=$($tot[0].ledgers) accounts=$($tot[0].accounts)"
        $errs = @(Get-LogMatches '\sERROR\s')
        Add-Note "Số dòng ERROR trong log instance hiện tại: $($errs.Count) (phần lớn là lỗi có chủ đích do test inject; xem log)"
    }
}
