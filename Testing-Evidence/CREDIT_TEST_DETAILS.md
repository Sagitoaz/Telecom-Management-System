# CREDIT - Chi tiết từng Test Case (sinh tự động)

Run ID: `20261129231230` · Tổng: **53** · FAIL=6 · PASS=47

> File này do `scripts/testing/run-credit-integration-tests.ps1` tạo; xem báo cáo tổng hợp ở `CREDIT_TEST_REPORT.md`.

## RC03 — Hai Worker không cùng giành được một lease còn hiệu lực (40 vòng, 2 thread/2 connection) — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 21282 ms
- **Mục tiêu:** Chứng minh UPDATE điều kiện trong tryAcquireRecoveyLease là nguyên tử: đúng một worker thắng.
- **Điều kiện ban đầu:** DB telecom_credit_it; mỗi vòng một operation PROCESSING mới (retry_at<=now, chưa có lease).
- **Dữ liệu đầu vào:** W1 và W2 gọi OperationRequestDAO.tryAcquireRecoveyLease đồng thời qua CyclicBarrier (40 vòng).
- **Các bước:** 1) Tạo operation. 2) Hai thread cùng giành lease. 3) Đọc attempt_count/fence/lease_owner.
- **Expected:** Mỗi vòng đúng 1 worker nhận fence=1, attempt_count=1, lease_owner = worker thắng; không vòng nào cả hai thắng hoặc không ai thắng.
- **Actual:** Tất cả assertion JUnit đạt. RC03 rounds=40 exactlyOneWinner=40 bothWon=0 noneWon=0
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC03_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## RC03b — Lease hết hạn thì Worker khác giành được (fence tăng), lease còn hạn thì không — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 583 ms
- **Mục tiêu:** Chứng minh quyền thực thi chuyển giao đúng sau khi lease hết hạn.
- **Điều kiện ban đầu:** Operation PROCESSING đã được W1 giành lease (fence=1).
- **Dữ liệu đầu vào:** W2 giành khi lease còn hạn; mô phỏng hết hạn bằng SQL; W2 giành lại.
- **Các bước:** 1) W1 giành. 2) W2 giành (kỳ vọng null). 3) UPDATE lease_until/retry_at về quá khứ (MÔ PHỎNG thời gian). 4) W2 giành.
- **Expected:** Bước 2: null. Bước 4: fence=2, attempt_count=2, lease_owner=W2.
- **Actual:** Tất cả assertion JUnit đạt. RC03b W2 khi lease còn hiệu lực => null (đúng) <br>• RC03b sau hết hạn: W2 fence=2 attempt_count=2
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC03b_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## RC04a — Fencing: Worker cũ (khác owner, fence cũ) không được cập nhật tiền — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 1075 ms
- **Mục tiêu:** MoneyService.recoverCredit với fence cũ phải bị từ chối, không đổi số dư/ledger; worker hợp lệ vẫn hoàn tất đúng một lần.
- **Điều kiện ban đầu:** Account ACTIVE 5.000; W1 giành lease (fence=1), hết hạn (mô phỏng), W2 giành lại (fence=2).
- **Dữ liệu đầu vào:** recoverCredit(op, W1, fence=1) rồi recoverCredit(op, W2, fence=2); amount=1.000.
- **Các bước:** 1) Gọi bằng W1/fence 1. 2) Kiểm DB. 3) Gọi bằng W2/fence 2. 4) Kiểm DB.
- **Expected:** Bước 1: IllegalStateException "Worker has lost execution right"; balance=5.000, ledger=0. Bước 3: SUCCEEDED, balance=6.000, ledger=1, lease_owner/lease_until/retry_at = NULL.
- **Actual:** Tất cả assertion JUnit đạt. RC04a W1(fence=1) bị từ chối: Worker has lost execution right <br>• RC04a W2(fence=2) hoàn tất: balance=6000 ledger=1 lease/retry đã xoá
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC04a_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## RC04b — Fencing: cùng workerId nhưng fence cũ cũng bị từ chối — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 927 ms
- **Mục tiêu:** Fence token (không chỉ lease_owner) quyết định quyền ghi tiền.
- **Điều kiện ban đầu:** Account 5.000; WX giành lease (fence=1), hết hạn, WX giành lại (fence=2).
- **Dữ liệu đầu vào:** recoverCredit(op, WX, 1) rồi recoverCredit(op, WX, 2).
- **Các bước:** 1) Gọi fence 1. 2) Kiểm DB. 3) Gọi fence 2. 4) Kiểm DB.
- **Expected:** Fence 1 bị từ chối, không đổi tiền; fence 2 hoàn tất đúng một lần (balance=6.000, ledger=1).
- **Actual:** Tất cả assertion JUnit đạt. RC04b WX(fence=1) khi fence hiện tại=2 bị từ chối: Worker has lost execution right
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC04b_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## RC04c — Fencing: Worker có lease đã hết hạn (chưa ai giành lại) không được ghi tiền — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 634 ms
- **Mục tiêu:** hasExecutionRight yêu cầu lease_until > now.
- **Điều kiện ban đầu:** Account 5.000; W1 giành lease rồi lease hết hạn (mô phỏng).
- **Dữ liệu đầu vào:** recoverCredit(op, W1, 1).
- **Các bước:** 1) Gọi recoverCredit. 2) Kiểm DB.
- **Expected:** IllegalStateException "Worker has lost execution right"; balance=5.000; ledger=0; operation vẫn PROCESSING.
- **Actual:** Tất cả assertion JUnit đạt. RC04c W1 với lease đã hết hạn bị từ chối: Worker has lost execution right
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC04c_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## RC05 — attempt_count, Exponential Backoff (60/120/240/480/900s), ngân sách 8 lần và RECOVERY_EXHAUSTED — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 2145 ms
- **Mục tiêu:** Kiểm chứng SQL backoff, giới hạn recovery và đánh dấu RECOVERY_EXHAUSTED + xoá retry_at/lease.
- **Điều kiện ban đầu:** Operation PROCESSING mới; thời gian trôi được mô phỏng bằng SQL trước mỗi lần giành lease.
- **Dữ liệu đầu vào:** 8 lần giành lease liên tiếp, sau đó lần thứ 9 và markExhaustedCredits.
- **Các bước:** 1) Lặp i=1..8: mô phỏng hết hạn, giành lease, đọc attempt_count/fence/retry_at. 2) Lần 9. 3) findRecoverableCredits. 4) markExhaustedCredits. 5) hasExecutionRight(fence=8).
- **Expected:** attempt_count=i, fence=i, retry_at ≈ now+{60,120,240,480,900,900,900,900}s; lần 9 trả null; không còn trong recoverable; sau mark: result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until=NULL, fence=9; worker fence 8 mất quyền; không đổi tiền.
- **Actual:** Tất cả assertion JUnit đạt. RC05 attempt=1 fence=1 retry_in_s=59 expected~60 <br>• RC05 attempt=2 fence=2 retry_in_s=119 expected~120 <br>• RC05 attempt=3 fence=3 retry_in_s=239 expected~240 <br>• RC05 attempt=4 fence=4 retry_in_s=479 expected~480 <br>• RC05 attempt=5 fence=5 retry_in_s=899 expected~900 <br>• RC05 attempt=6 fence=6 retry_in_s=899 expected~900 <br>• RC05 attempt=7 fence=7 retry_in_s=899 expected~900 <br>• RC05 attempt=8 fence=8 retry_in_s=899 expected~900 <br>• RC05 markExhaustedCredits cập nhật 1 dòng <br>• RC05 sau exhausted: status=PROCESSING result_code=RECOVERY_EXHAUSTED fence=9 retry_at=null lease_owner=null lease_until=null <br>• RC05 OBS: status sau RECOVERY_EXHAUSTED = PROCESSING
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC05_junit.txt · Testing-Evidence/06-Retry-Recovery/JUNIT_CreditLeaseIT.xml

## AD06 — MoneyQueue có dung lượng giới hạn 500 và từ chối phần tử thứ 501 — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 6 ms
- **Mục tiêu:** BlockingQueue giới hạn (ArrayBlockingQueue 500).
- **Điều kiện ban đầu:** MoneyQueue mới (không DB).
- **Dữ liệu đầu vào:** 501 UUID khác nhau.
- **Các bước:** offer 500 phần tử rồi phần tử thứ 501; đọc size/remainingCapacity.
- **Expected:** 500 offer đầu true; remainingCapacity=0; offer thứ 501 false; size vẫn 500.
- **Actual:** Tất cả assertion JUnit đạt. AD06 accepted=500 size=500 remaining=0 <br>• AD06 offer#501 => false, size vẫn 500
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD06_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## AD06b — Queue đầy: sau khi có chỗ trống, operation từng bị từ chối được nhận lại (FIFO) — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 4 ms
- **Mục tiêu:** Operation bị từ chối vì đầy không bị loại vĩnh viễn trong cấu trúc dữ liệu.
- **Điều kiện ban đầu:** Queue đã đầy 500.
- **Dữ liệu đầu vào:** 1 UUID overflow.
- **Các bước:** offer overflow (false), take 1 (FIFO), finish, offer overflow lại.
- **Expected:** Lần đầu false; take trả phần tử đầu tiên; sau đó offer lại true.
- **Actual:** Tất cả assertion JUnit đạt. AD06b sau khi take 1 phần tử, offer lại operation từng bị từ chối => true
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD06b_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## AD07 — Chống enqueue trùng: cùng operationId chỉ vào queue một lần (kể cả khi đang xử lý) — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 5 ms
- **Mục tiêu:** scheduledOperations ngăn trùng cho tới khi finish().
- **Điều kiện ban đầu:** MoneyQueue mới.
- **Dữ liệu đầu vào:** Cùng một UUID.
- **Các bước:** offer 3 lần; take (đang xử lý); offer lại; finish; offer lại.
- **Expected:** size=1 sau 3 offer; offer khi đang xử lý không tăng size; sau finish() được vào queue lại (size=1).
- **Actual:** Tất cả assertion JUnit đạt. AD07 offer 3 lần cùng id => size=1 <br>• AD07 id đang xử lý (chưa finish): offer lại không tăng size => 0 <br>• AD07 sau finish(): offer lại => size=1
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD07_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## AD07b — Chống enqueue trùng dưới đồng thời: 64 thread cùng offer một operationId — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 43 ms
- **Mục tiêu:** offer synchronized không để lọt bản trùng.
- **Điều kiện ban đầu:** MoneyQueue mới.
- **Dữ liệu đầu vào:** 64 thread, CyclicBarrier, cùng UUID.
- **Các bước:** Cho 64 thread offer đồng thời; đọc size.
- **Expected:** size=1.
- **Actual:** Tất cả assertion JUnit đạt. AD07b 64 thread cùng offer 1 id => size=1
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD07b_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## AD09 — ClaimAdmissionControl (Semaphore) cấp đúng 4 permit, permit thứ 5 bị từ chối ngay — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 3 ms
- **Mục tiêu:** Giới hạn Claim đồng thời = 4, tryAcquire không chờ.
- **Điều kiện ban đầu:** ClaimAdmissionControl mới.
- **Dữ liệu đầu vào:** 5 lần tryAcquire rồi release.
- **Các bước:** tryAcquire x4, x1, release, tryAcquire.
- **Expected:** 4 true, lần 5 false, sau release lại true.
- **Actual:** Tất cả assertion JUnit đạt. AD09 4 permit đầu true, permit thứ 5 false, sau release() lại true
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD09_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## AD09b — Semaphore không bao giờ có quá 4 holder đồng thời (64 thread x 200 vòng) và không rò permit — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 62 ms
- **Mục tiêu:** Kiểm chứng giới hạn đồng thời dưới tranh chấp.
- **Điều kiện ban đầu:** ClaimAdmissionControl mới.
- **Dữ liệu đầu vào:** 64 thread x 200 lần tryAcquire/release.
- **Các bước:** Đo số holder đồng thời tối đa; sau cùng kiểm đủ 4 permit.
- **Expected:** maxConcurrent <= 4; inside=0; sau cùng đúng 4 permit khả dụng.
- **Actual:** Tất cả assertion JUnit đạt. AD09b maxConcurrent=4 granted=12787 denied=13
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD09b_junit.txt · Testing-Evidence/07-Backpressure/JUNIT_MoneyQueueIT.xml

## CR-02 — amountVnd = 0 bị từ chối bởi Bean Validation — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1464 ms
- **Mục tiêu:** Lỗi validation phải bị chặn TRƯỚC Transaction A: HTTP 400, không tạo operation_request, không đổi số dư.
- **Điều kiện ban đầu:** Account ACTIVE số dư 1.000; instance test chạy.
- **Dữ liệu đầu vào:** POST /api/v1/accounts/{accountId}/credits, amountVnd=0
- **Các bước:** 1) Tạo fixture. 2) POST credit. 3) Đếm operation_request theo (caller, requestId). 4) So sánh số dư/version/ledger.
- **Expected:** HTTP 400; 0 dòng operation_request; balance/version/ledger không đổi.
- **Actual:** [OK] HTTP status | expected=[400] actual=[400] <br>• [OK] không tạo operation_request (validation chạy trước Transaction A) | expected=[0] actual=[0] <br>• [OK]  balance không đổi | expected=[1000] actual=[1000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-02_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-02_http.json · Testing-Evidence/03-Credit-Functional/CR-02_sql.txt · Testing-Evidence/03-Credit-Functional/CR-02_app.log

## CR-03 — amountVnd âm bị từ chối bởi Bean Validation — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 851 ms
- **Mục tiêu:** Lỗi validation phải bị chặn TRƯỚC Transaction A: HTTP 400, không tạo operation_request, không đổi số dư.
- **Điều kiện ban đầu:** Account ACTIVE số dư 1.000; instance test chạy.
- **Dữ liệu đầu vào:** POST /api/v1/accounts/{accountId}/credits, amountVnd=-1000
- **Các bước:** 1) Tạo fixture. 2) POST credit. 3) Đếm operation_request theo (caller, requestId). 4) So sánh số dư/version/ledger.
- **Expected:** HTTP 400; 0 dòng operation_request; balance/version/ledger không đổi.
- **Actual:** [OK] HTTP status | expected=[400] actual=[400] <br>• [OK] không tạo operation_request (validation chạy trước Transaction A) | expected=[0] actual=[0] <br>• [OK]  balance không đổi | expected=[1000] actual=[1000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-03_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-03_http.json · Testing-Evidence/03-Credit-Functional/CR-03_sql.txt · Testing-Evidence/03-Credit-Functional/CR-03_app.log

## CR-04 — amountVnd vượt max-credit-amount (10.000.000) => FAILED trong Transaction B — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1491 ms
- **Mục tiêu:** Phân biệt lỗi nghiệp vụ (đã Claim, kết quả cuối FAILED/CREDIT_REJECTED) với lỗi validation.
- **Điều kiện ban đầu:** Account ACTIVE số dư 1.000; telecom.money.max-credit-amount=10000000.
- **Dữ liệu đầu vào:** amountVnd=10000001
- **Các bước:** 1) POST (kỳ vọng 202). 2) Chờ kết quả cuối bằng replay. 3) Kiểm operation_request + ledger.
- **Expected:** 202 PROCESSING rồi 200 FAILED code CREDIT_REJECTED; operation_request FAILED; balance/version/ledger không đổi; lease/retry đã xoá.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] HTTP của kết quả cuối (replay) | expected=[200] actual=[200] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [OK] result code | expected=[CREDIT_REJECTED] actual=[CREDIT_REJECTED] <br>• [OK] operation_request.status | expected=[FAILED] actual=[FAILED] <br>• [OK] operation_request.result_code | expected=[CREDIT_REJECTED] actual=[CREDIT_REJECTED] <br>• [OK] retry_at/lease_owner/lease_until đã xoá <br>• [OK]  balance không đổi | expected=[1000] actual=[1000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-04_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-04_http.json · Testing-Evidence/03-Credit-Functional/CR-04_sql.txt

## CR-05 — Biên: amountVnd = max-credit-amount (10.000.000) được chấp nhận — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1833 ms
- **Mục tiêu:** Xác nhận biên trên của một lần cộng là inclusive.
- **Điều kiện ban đầu:** Account ACTIVE số dư 0.
- **Dữ liệu đầu vào:** amountVnd=10000000
- **Các bước:** 1) POST. 2) Chờ SUCCEEDED. 3) Đối soát ledger.
- **Expected:** SUCCEEDED; balance=10.000.000; version=1; 1 ledger với balance_before=0, balance_after=10.000.000.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] financial.balanceBefore | expected=[0] actual=[0] <br>• [OK] financial.balanceAfter | expected=[10000000] actual=[10000000] <br>• [OK] CR-05 số financial_transaction | expected=[1] actual=[1] <br>• [OK] CR-05 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] CR-05 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[10000000] actual=[10000000] <br>• [OK] CR-05 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CR-05 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CR-05 balance_after của ledger cuối == balance hiện tại | expected=[10000000] actual=[10000000] <br>• [OK] CR-05 không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-05_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-05_http.json · Testing-Evidence/03-Credit-Functional/CR-05_sql.txt

## CR-06 — Account không tồn tại => FAILED/ACCOUNT_NOT_FOUND — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 823 ms
- **Mục tiêu:** Lỗi nghiệp vụ trong Transaction B khi accountId không có trong DB.
- **Điều kiện ban đầu:** accountId ngẫu nhiên, không tồn tại.
- **Dữ liệu đầu vào:** accountId/subscriberId = GUID ngẫu nhiên
- **Các bước:** 1) POST. 2) Chờ kết quả cuối. 3) Kiểm operation_request.
- **Expected:** 202 rồi FAILED code ACCOUNT_NOT_FOUND; không có ledger nào cho account đó.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [OK] result code | expected=[ACCOUNT_NOT_FOUND] actual=[ACCOUNT_NOT_FOUND] <br>• [OK] không có ledger | expected=[0] actual=[0] <br>• [OK] operation_request.status | expected=[FAILED] actual=[FAILED]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-06_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-06_http.json · Testing-Evidence/03-Credit-Functional/CR-06_sql.txt

## CR-07 — Subscriber không khớp Account => FAILED/SUBSCRIBER_MISMATCH — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1954 ms
- **Mục tiêu:** Không cho cộng tiền khi subscriberId trong body không sở hữu account.
- **Điều kiện ban đầu:** Hai fixture A và B; credit gửi accountId của A với subscriberId của B.
- **Dữ liệu đầu vào:** accountId=A, subscriberId=B
- **Các bước:** 1) POST. 2) Chờ kết quả cuối. 3) Kiểm số dư A và B.
- **Expected:** FAILED/SUBSCRIBER_MISMATCH; số dư & version của A và B không đổi; không ledger.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [OK] result code | expected=[SUBSCRIBER_MISMATCH] actual=[SUBSCRIBER_MISMATCH] <br>• [OK] A balance không đổi | expected=[1000] actual=[1000] <br>• [OK] A account.version không đổi | expected=[0] actual=[0] <br>• [OK] A không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] B balance không đổi | expected=[2000] actual=[2000] <br>• [OK] B account.version không đổi | expected=[0] actual=[0] <br>• [OK] B không có financial_transaction mới | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-07_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-07_http.json · Testing-Evidence/03-Credit-Functional/CR-07_sql.txt

## CR-08 — Account không ACTIVE (EXPIRED) => FAILED/ACCOUNT_NOT_ACTIVE — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1118 ms
- **Mục tiêu:** Account trạng thái EXPIRED không được cộng tiền.
- **Điều kiện ban đầu:** Account status=EXPIRED, số dư 1.000.
- **Dữ liệu đầu vào:** amountVnd=500
- **Các bước:** 1) POST. 2) Chờ kết quả cuối. 3) Đối soát.
- **Expected:** FAILED/ACCOUNT_NOT_ACTIVE; balance/version/ledger không đổi.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [OK] result code | expected=[ACCOUNT_NOT_ACTIVE] actual=[ACCOUNT_NOT_ACTIVE] <br>• [OK]  balance không đổi | expected=[1000] actual=[1000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-08_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-08_http.json · Testing-Evidence/03-Credit-Functional/CR-08_sql.txt

## CR-09 — Số dư sau khi cộng vượt max-balance (100.000.000) => FAILED, không đổi tiền — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1313 ms
- **Mục tiêu:** Hành vi: giao dịch bị từ chối an toàn khi vượt trần số dư.
- **Điều kiện ban đầu:** Account ACTIVE số dư 95.000.000; max-balance=100000000.
- **Dữ liệu đầu vào:** amountVnd=6.000.000 (95M + 6M = 101M)
- **Các bước:** 1) POST. 2) Chờ kết quả cuối. 3) Đối soát.
- **Expected:** operation FAILED; balance=95.000.000, version=0, không ledger.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [OK]  balance không đổi | expected=[95000000] actual=[95000000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0] <br>• NOTE: result code thực tế = CREDIT_REJECTED; message = Balance limit exceed
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-09_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-09_http.json · Testing-Evidence/03-Credit-Functional/CR-09_sql.txt

## CR-09B — Mã lỗi khi vượt trần số dư phải là BALANCE_LIMIT_EXCEEDED (theo api-contract) — **FAIL**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 866 ms
- **Mục tiêu:** Đối chiếu mã lỗi với docs/04-design/api-contract.md (ma trận lỗi 422 liệt kê BALANCE_LIMIT_EXCEEDED) và nhánh failCredit("BALANCE_LIMIT_EXCEEDED") trong MoneyService.
- **Điều kiện ban đầu:** Account ACTIVE số dư 95.000.000.
- **Dữ liệu đầu vào:** amountVnd=6.000.000
- **Các bước:** 1) POST. 2) Đọc result code của kết quả cuối.
- **Expected:** code = BALANCE_LIMIT_EXCEEDED.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[FAILED] actual=[FAILED] <br>• [XX] result code phải phân biệt trần số dư (DEF-002) | expected=[BALANCE_LIMIT_EXCEEDED] actual=[CREDIT_REJECTED]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-09B_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-09B_http.json · Testing-Evidence/03-Credit-Functional/CR-09B_sql.txt

## CR-10 — Biên: số dư sau cộng = max-balance (100.000.000) được chấp nhận — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 1659 ms
- **Mục tiêu:** Xác nhận biên trần số dư là inclusive.
- **Điều kiện ban đầu:** Account ACTIVE số dư 90.000.000.
- **Dữ liệu đầu vào:** amountVnd=10.000.000
- **Các bước:** 1) POST. 2) Chờ SUCCEEDED. 3) Đối soát.
- **Expected:** SUCCEEDED; balance=100.000.000; 1 ledger đúng số học.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation status | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] CR-10 số financial_transaction | expected=[1] actual=[1] <br>• [OK] CR-10 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] CR-10 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[100000000] actual=[100000000] <br>• [OK] CR-10 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CR-10 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CR-10 balance_after của ledger cuối == balance hiện tại | expected=[100000000] actual=[100000000] <br>• [OK] CR-10 không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-10_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-10_http.json · Testing-Evidence/03-Credit-Functional/CR-10_sql.txt

## CR-11 — Thiếu / rỗng X-Caller-Id phải trả HTTP 400 — **FAIL**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 716 ms
- **Mục tiêu:** Lỗi xác thực danh tính caller phải là lỗi client 4xx, không phải 500; không tạo operation.
- **Điều kiện ban đầu:** Body hợp lệ.
- **Dữ liệu đầu vào:** Không gửi header; header rỗng; header chỉ có khoảng trắng
- **Các bước:** 1) POST không header. 2) POST header rỗng. 3) POST header "   ". 4) Đếm operation_request.
- **Expected:** Cả 3 trường hợp HTTP 400 (4xx); không có operation_request mới.
- **Actual:** [XX] thiếu header X-Caller-Id => HTTP (DEF-001: thực tế 500) | expected=[400] actual=[500] <br>• [XX] header X-Caller-Id rỗng => HTTP | expected=[400] actual=[500] <br>• [XX] header X-Caller-Id chỉ có khoảng trắng => HTTP | expected=[400] actual=[500] <br>• [OK] không tạo operation_request nào | expected=[6096] actual=[6096] <br>• [XX] KHÔNG được trả 5xx cho lỗi do client (DEF-001)
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-11_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-11_http.json · Testing-Evidence/03-Credit-Functional/CR-11_sql.txt · Testing-Evidence/03-Credit-Functional/CR-11_app.log

## CR-12 — X-Caller-Id sai định dạng bị từ chối HTTP 400 — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 693 ms
- **Mục tiêu:** HeaderIdentityResolver chỉ cho phép [A-Za-z0-9_-]{1,64}.
- **Điều kiện ban đầu:** Body hợp lệ.
- **Dữ liệu đầu vào:** "bad id!", "a b", 65 ký tự, a;b, a/b (Unicode không thử được: .NET HttpClient không gửi header non-ASCII)
- **Các bước:** POST từng giá trị; đếm operation_request.
- **Expected:** Mọi trường hợp HTTP 400; không tạo operation.
- **Actual:** [OK] caller 'bad id!…' (len=7) | expected=[400] actual=[400] <br>• [OK] caller 'a b…' (len=3) | expected=[400] actual=[400] <br>• [OK] caller 'xxxxxxxxxxxx…' (len=65) | expected=[400] actual=[400] <br>• [OK] caller 'a;b…' (len=3) | expected=[400] actual=[400] <br>• [OK] caller 'a/b…' (len=3) | expected=[400] actual=[400] <br>• [OK] không tạo operation_request nào | expected=[6096] actual=[6096]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-12_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-12_http.json · Testing-Evidence/03-Credit-Functional/CR-12_sql.txt

## CR-13 — Request body không hợp lệ bị từ chối trước Transaction A — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 683 ms
- **Mục tiêu:** Malformed JSON, thiếu/null trường, UUID sai, requestId quá dài, kiểu dữ liệu sai, Content-Type sai.
- **Điều kiện ban đầu:** Account hợp lệ.
- **Dữ liệu đầu vào:** 13 body/header không hợp lệ (xem http.json)
- **Các bước:** POST từng body; đếm operation_request theo caller.
- **Expected:** HTTP 400 (hoặc 415 với Content-Type sai) cho mọi trường hợp; 0 operation_request.
- **Actual:** [OK] JSON hỏng | expected=[400] actual=[400] <br>• [OK] body rỗng | expected=[400] actual=[400] <br>• [OK] mảng thay vì object | expected=[400] actual=[400] <br>• [OK] thiếu amountVnd | expected=[400] actual=[400] <br>• [OK] amountVnd = null | expected=[400] actual=[400] <br>• [OK] amountVnd = "abc" | expected=[400] actual=[400] <br>• [OK] amountVnd tràn long | expected=[400] actual=[400] <br>• [OK] thiếu requestId | expected=[400] actual=[400] <br>• [OK] requestId toàn khoảng trắng | expected=[400] actual=[400] <br>• [OK] requestId dài 129 ký tự | expected=[400] actual=[400] <br>• [OK] subscriberId = null | expected=[400] actual=[400] <br>• [OK] subscriberId không phải UUID | expected=[400] actual=[400] <br>• [OK] Content-Type text/plain | expected=[415] actual=[415] <br>• [OK] không có operation_request nào được tạo | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-13_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-13_http.json · Testing-Evidence/03-Credit-Functional/CR-13_sql.txt · Testing-Evidence/03-Credit-Functional/CR-13_app.log

## CR-14 — accountId trên đường dẫn không phải UUID => HTTP 400 — **PASS**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 175 ms
- **Mục tiêu:** Path variable UUID không hợp lệ.
- **Điều kiện ban đầu:** Không cần fixture.
- **Dữ liệu đầu vào:** accountId=not-a-uuid; accountId rỗng
- **Các bước:** POST tới 2 đường dẫn sai.
- **Expected:** HTTP 400 và không tạo operation_request.
- **Actual:** [OK] accountId không phải UUID | expected=[400] actual=[400] <br>• [OK] accountId rỗng trả 4xx (thực tế 400) <br>• [OK] không có operation_request | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-14_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-14_http.json · Testing-Evidence/03-Credit-Functional/CR-14_sql.txt · Testing-Evidence/03-Credit-Functional/CR-14_app.log

## CR-15 — amountVnd thập phân (100.5) không được âm thầm cắt thành 100 — **FAIL**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 4569 ms
- **Mục tiêu:** API tiền không được làm tròn/cắt phần thập phân âm thầm; số tiền VND là số nguyên.
- **Điều kiện ban đầu:** Account ACTIVE số dư 1.000.
- **Dữ liệu đầu vào:** amountVnd=100.5
- **Các bước:** 1) POST amountVnd=100.5. 2) Nếu được nhận, chờ kết quả và đọc số tiền thực cộng.
- **Expected:** HTTP 400 (từ chối), không tạo operation.
- **Actual:** [XX] amountVnd thập phân bị từ chối (DEF-003: thực tế bị chấp nhận và cắt phần thập phân) | expected=[400] actual=[202] <br>• NOTE: Server nhận 202; số dư sau khi xử lý = 1100 (ban đầu 1000) => số tiền thực cộng = 100
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-15_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-15_http.json · Testing-Evidence/03-Credit-Functional/CR-15_sql.txt

## CR-16 — Số dư lưu sẵn đã vượt max-balance => operation phải kết thúc FAILED, không treo PROCESSING — **FAIL**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 13655 ms
- **Mục tiêu:** Kiểm tra nhánh IllegalArgumentException("Invalid balance") trong MoneyService.processCreditOnce.
- **Điều kiện ban đầu:** Account ACTIVE số dư 100.000.001 (> max-balance, dựng bằng SQL).
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) POST. 2) Chờ tối đa 12s xem operation có về trạng thái cuối. 3) Đọc operation_request.
- **Expected:** operation FAILED với mã lỗi nghiệp vụ (số dư sau cộng chắc chắn vượt trần); không đổi tiền.
- **Actual:** [OK] HTTP nhận operation | expected=[202] actual=[202] <br>• [XX] operation đạt trạng thái cuối (DEF-004: thực tế treo PROCESSING, bị retry tới RECOVERY_EXHAUSTED) <br>• [XX] operation_request.status | expected=[FAILED] actual=[PROCESSING] <br>• [OK]  balance không đổi | expected=[100000001] actual=[100000001] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0] <br>• NOTE: Sau 12s: status=PROCESSING result_code= attempt_count=1 retry_in_s=47; log worker: 1 dòng lỗi <br>• NOTE: Đã đóng thủ công 1 operation treo của test này (TEST_CLOSED) để dọn môi trường.
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-16_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-16_http.json · Testing-Evidence/03-Credit-Functional/CR-16_sql.txt · Testing-Evidence/03-Credit-Functional/CR-16_app.log

## CR-17 — Mốc thời gian received_at / eligibility_checked_at được lưu đúng UTC (không lệch theo múi giờ JVM) — **FAIL**
- **Nhóm:** 03-Credit-Functional · **Thời gian:** 960 ms
- **Mục tiêu:** Các cột DATETIME(6) lưu UTC (theo cấu hình connectionTimeZone=UTC, DB +00:00); received_at phải gần completed_at (sinh bởi UTC_TIMESTAMP trong SQL) và eligibility_checked_at gần recorded_at.
- **Điều kiện ban đầu:** Account ACTIVE số dư 0; JVM của instance test chạy theo múi giờ máy (UTC+7 trên máy này).
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) POST và chờ SUCCEEDED. 2) Đọc received_at, completed_at, eligibility_checked_at, recorded_at. 3) So sánh chênh lệch.
- **Expected:** |completed_at - received_at| <= 30s và |recorded_at - eligibility_checked_at| <= 30s.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation SUCCEEDED | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [XX] received_at lệch 25200s so với completed_at (DEF-007) <br>• [XX] eligibility_checked_at lệch 25200s so với recorded_at (DEF-007) <br>• NOTE: received_at=2026-11-29 09:14:04 completed_at=2026-11-29 16:14:04 (chênh 25200s); eligibility_checked_at=2026-11-29 09:14:04 recorded_at=2026-11-29 16:14:04 (chênh 25200s)
- **Bằng chứng:** Testing-Evidence/03-Credit-Functional/CR-17_assertions.txt · Testing-Evidence/03-Credit-Functional/CR-17_http.json · Testing-Evidence/03-Credit-Functional/CR-17_sql.txt

## ID-04 — Replay operation đã FAILED trả lại đúng kết quả cũ — **PASS**
- **Nhóm:** 04-Idempotency · **Thời gian:** 1610 ms
- **Mục tiêu:** Replay (cùng caller/requestId/payload) của operation FAILED phải trả HTTP 200 với cùng correlationId/code, không tạo thêm bản ghi.
- **Điều kiện ban đầu:** Account EXPIRED.
- **Dữ liệu đầu vào:** amountVnd=500, replay 3 lần
- **Các bước:** 1) POST -> FAILED. 2) Replay 3 lần. 3) Đếm operation_request/ledger.
- **Expected:** Mỗi replay: 200, status FAILED, code ACCOUNT_NOT_ACTIVE, cùng correlationId; đúng 1 operation_request; 0 ledger.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] kết quả cuối | expected=[FAILED] actual=[FAILED] <br>• [OK] replay#1 HTTP | expected=[200] actual=[200] <br>• [OK] replay#1 status | expected=[FAILED] actual=[FAILED] <br>• [OK] replay#1 code | expected=[ACCOUNT_NOT_ACTIVE] actual=[ACCOUNT_NOT_ACTIVE] <br>• [OK] replay#1 correlationId giữ nguyên | expected=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] actual=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] <br>• [OK] replay#2 HTTP | expected=[200] actual=[200] <br>• [OK] replay#2 status | expected=[FAILED] actual=[FAILED] <br>• [OK] replay#2 code | expected=[ACCOUNT_NOT_ACTIVE] actual=[ACCOUNT_NOT_ACTIVE] <br>• [OK] replay#2 correlationId giữ nguyên | expected=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] actual=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] <br>• [OK] replay#3 HTTP | expected=[200] actual=[200] <br>• [OK] replay#3 status | expected=[FAILED] actual=[FAILED] <br>• [OK] replay#3 code | expected=[ACCOUNT_NOT_ACTIVE] actual=[ACCOUNT_NOT_ACTIVE] <br>• [OK] replay#3 correlationId giữ nguyên | expected=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] actual=[74dbe5ab-6a2a-40be-928f-4c282bd40bd6] <br>• [OK] đúng 1 operation_request | expected=[1] actual=[1] <br>• [OK] không ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/04-Idempotency/ID-04_assertions.txt · Testing-Evidence/04-Idempotency/ID-04_http.json · Testing-Evidence/04-Idempotency/ID-04_sql.txt

## ID-05 — Cùng requestId nhưng khác caller là hai operation độc lập — **PASS**
- **Nhóm:** 04-Idempotency · **Thời gian:** 2274 ms
- **Mục tiêu:** Khoá idempotency là (caller_id, operation, request_id).
- **Điều kiện ban đầu:** Account ACTIVE số dư 0.
- **Dữ liệu đầu vào:** requestId giống nhau, caller A và B, amountVnd=1.000
- **Các bước:** 1) POST với caller A. 2) POST với caller B cùng requestId/payload. 3) Chờ cả hai SUCCEEDED.
- **Expected:** Hai operation_request khác nhau, hai ledger, balance=2.000, version=2.
- **Actual:** [OK] callerA: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] callerA: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] callerA: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] callerB: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] callerB: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] callerB: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] caller A | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] caller B | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] hai operation khác nhau <br>• [OK] ID-05 số financial_transaction | expected=[2] actual=[2] <br>• [OK] ID-05 account.version tăng đúng số lần cập nhật thành công | expected=[2] actual=[2] <br>• [OK] ID-05 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2000] actual=[2000] <br>• [OK] ID-05 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] ID-05 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] ID-05 balance_after của ledger cuối == balance hiện tại | expected=[2000] actual=[2000] <br>• [OK] ID-05 không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/04-Idempotency/ID-05_assertions.txt · Testing-Evidence/04-Idempotency/ID-05_http.json · Testing-Evidence/04-Idempotency/ID-05_sql.txt

## ID-06 — Cùng requestId, khác accountId trên đường dẫn => 409 IDEMPOTENCY_CONFLICT — **PASS**
- **Nhóm:** 04-Idempotency · **Thời gian:** 2371 ms
- **Mục tiêu:** Fingerprint phải bao gồm accountId.
- **Điều kiện ban đầu:** Hai account A và B; operation đầu đã SUCCEEDED trên A.
- **Dữ liệu đầu vào:** requestId trùng; lần 2 gửi tới accountId của B (cùng subscriberId/amount)
- **Các bước:** 1) POST A -> SUCCEEDED. 2) POST cùng requestId/body tới /accounts/{B}/credits.
- **Expected:** Lần 2 HTTP 409; B không đổi; A chỉ cộng một lần.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] lần 1 | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] HTTP 409 | expected=[409] actual=[409] <br>• [OK] vẫn đúng 1 operation_request | expected=[1] actual=[1] <br>• [OK] B balance không đổi | expected=[0] actual=[0] <br>• [OK] B account.version không đổi | expected=[0] actual=[0] <br>• [OK] B không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] A số financial_transaction | expected=[1] actual=[1] <br>• [OK] A account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] A balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[1000] actual=[1000] <br>• [OK] A balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] A chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] A balance_after của ledger cuối == balance hiện tại | expected=[1000] actual=[1000] <br>• [OK] A không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/04-Idempotency/ID-06_assertions.txt · Testing-Evidence/04-Idempotency/ID-06_http.json · Testing-Evidence/04-Idempotency/ID-06_sql.txt

## ID-07 — Cùng requestId, khác subscriberId hoặc amount => 409; khác amount khi đang PROCESSING cũng 409 — **PASS**
- **Nhóm:** 04-Idempotency · **Thời gian:** 2110 ms
- **Mục tiêu:** Mọi sai khác trong payload (subscriberId, amountVnd) bị phát hiện, kể cả khi operation đầu chưa hoàn tất.
- **Điều kiện ban đầu:** Account ACTIVE số dư 0; session giữ row lock để operation đầu ở trạng thái PROCESSING.
- **Dữ liệu đầu vào:** amount 1.000 (gốc), 2.000, subscriberId khác
- **Các bước:** 1) Giữ row lock. 2) POST gốc (202). 3) POST amount khác (409). 4) POST subscriberId khác (409). 5) Nhả lock, chờ SUCCEEDED.
- **Expected:** Hai lần sai khác đều 409; sau khi nhả lock chỉ có đúng 1 ledger với amount gốc 1.000.
- **Actual:** [OK] gốc 202 | expected=[202] actual=[202] <br>• [OK] khác amount => 409 | expected=[409] actual=[409] <br>• [OK] khác subscriberId => 409 | expected=[409] actual=[409] <br>• [OK] operation gốc hoàn tất | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] amount ghi sổ là 1.000 (không phải 2.000) | expected=[1000] actual=[1000] <br>• [OK] ID-07 số financial_transaction | expected=[1] actual=[1] <br>• [OK] ID-07 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] ID-07 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[1000] actual=[1000] <br>• [OK] ID-07 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] ID-07 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] ID-07 balance_after của ledger cuối == balance hiện tại | expected=[1000] actual=[1000] <br>• [OK] ID-07 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• NOTE: Session 'id07' giữ row lock service_account.id=e9868e08-ec0f-11f1-81c2-3a43708001fb (BEGIN; SELECT ... FOR UPDATE).
- **Bằng chứng:** Testing-Evidence/04-Idempotency/ID-07_assertions.txt · Testing-Evidence/04-Idempotency/ID-07_http.json · Testing-Evidence/04-Idempotency/ID-07_sql.txt

## ID-08 — Thứ tự khóa JSON/khoảng trắng/UUID hoa-thường không tạo operation mới — **PASS**
- **Nhóm:** 04-Idempotency · **Thời gian:** 1636 ms
- **Mục tiêu:** Fingerprint dựa trên payload chuẩn hoá (accountId, subscriberId, amountVnd), không phụ thuộc cách viết JSON.
- **Điều kiện ban đầu:** Account ACTIVE số dư 0.
- **Dữ liệu đầu vào:** Body gốc; body đảo thứ tự khóa + thêm khoảng trắng; body với subscriberId viết HOA
- **Các bước:** 1) POST gốc, chờ SUCCEEDED. 2) Replay với 2 biến thể.
- **Expected:** Cả hai biến thể trả 200 với cùng correlationId; chỉ 1 ledger.
- **Actual:** [OK] submit: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] submit: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] submit: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] gốc | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] biến thể 1 HTTP | expected=[200] actual=[200] <br>• [OK] biến thể 1 cùng correlationId | expected=[f7d15256-227b-48ad-978d-8f137b7190eb] actual=[f7d15256-227b-48ad-978d-8f137b7190eb] <br>• [OK] biến thể 2 HTTP | expected=[200] actual=[200] <br>• [OK] biến thể 2 cùng correlationId | expected=[f7d15256-227b-48ad-978d-8f137b7190eb] actual=[f7d15256-227b-48ad-978d-8f137b7190eb] <br>• [OK] ID-08 số financial_transaction | expected=[1] actual=[1] <br>• [OK] ID-08 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] ID-08 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[1000] actual=[1000] <br>• [OK] ID-08 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] ID-08 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] ID-08 balance_after của ledger cuối == balance hiện tại | expected=[1000] actual=[1000] <br>• [OK] ID-08 không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/04-Idempotency/ID-08_assertions.txt · Testing-Evidence/04-Idempotency/ID-08_http.json · Testing-Evidence/04-Idempotency/ID-08_sql.txt

## CC-01 — 40 request requestId khác nhau cộng tiền đồng thời trên CÙNG một account — **PASS**
- **Nhóm:** 05-Concurrency · **Thời gian:** 7553 ms
- **Mục tiêu:** Không Lost Update, không cộng hai lần; balance_after = balance_before + amount; chuỗi ledger liền mạch; version tăng đúng số lần; 202 != SUCCEEDED.
- **Điều kiện ban đầu:** Account ACTIVE số dư 1.000.000; instance test (Semaphore 4, 4 worker, queue 500).
- **Dữ liệu đầu vào:** 40 request, amount = 100*(1..7), ThrottleLimit=20 client song song; 503 thì gửi lại đúng requestId/payload.
- **Các bước:** 1) Gửi song song. 2) Chờ không còn PROCESSING. 3) Đối soát SQL (ledger, chuỗi số dư, version).
- **Expected:** Mọi phản hồi cuối là 202/PROCESSING; sau đó 40 operation SUCCEEDED, 40 ledger, version=40, balance = 1.000.000 + tổng amount; chuỗi liền mạch; attempt_count tối đa 1.
- **Actual:** [OK] mọi request cuối cùng được nhận với HTTP 202 | expected=[40] actual=[40] <br>• [OK] body của mọi 202 là PROCESSING (không phải SUCCEEDED) | expected=[0] actual=[0] <br>• [OK] tất cả operation rời trạng thái PROCESSING trong thời gian chờ <br>• [OK] số operation SUCCEEDED | expected=[40] actual=[40] <br>• [OK] tổng ledger == tổng amount đã gửi | expected=[16000] actual=[16000] <br>• [OK] không operation nào phải lease/retry lần 2 | expected=[1] actual=[1] <br>• [OK] CC-01 số financial_transaction | expected=[40] actual=[40] <br>• [OK] CC-01 account.version tăng đúng số lần cập nhật thành công | expected=[40] actual=[40] <br>• [OK] CC-01 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[1016000] actual=[1016000] <br>• [OK] CC-01 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-01 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-01 balance_after của ledger cuối == balance hiện tại | expected=[1016000] actual=[1016000] <br>• [OK] CC-01 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-01 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• NOTE: CC-01 - phản hồi cuối cùng của client: HTTP 202 x40; tổng số lần bị 503 rồi gửi lại cùng requestId/payload: 53; tối đa 9 lần thử/request.
- **Bằng chứng:** Testing-Evidence/05-Concurrency/CC-01_assertions.txt · Testing-Evidence/05-Concurrency/CC-01_http.json · Testing-Evidence/05-Concurrency/CC-01_sql.txt

## CC-02 — 50 giao dịch đồng thời trên 10 account khác nhau (5 giao dịch/account) — **PASS**
- **Nhóm:** 05-Concurrency · **Thời gian:** 17281 ms
- **Mục tiêu:** Các account độc lập không ảnh hưởng nhau; mỗi account đối soát đúng riêng.
- **Điều kiện ban đầu:** 10 account ACTIVE, số dư đầu khác nhau.
- **Dữ liệu đầu vào:** 50 request xáo trộn thứ tự giữa 10 account, ThrottleLimit=20.
- **Các bước:** 1) Gửi song song. 2) Chờ hoàn tất. 3) Đối soát từng account.
- **Expected:** Mỗi account: 5 ledger, version=5, balance = đầu + tổng amount của riêng nó, chuỗi liền mạch.
- **Actual:** [OK] mọi request cuối cùng được nhận với HTTP 202 | expected=[50] actual=[50] <br>• [OK] tất cả operation hoàn tất <br>• [OK] CC-02/acc0 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc0 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc0 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[1750] actual=[1750] <br>• [OK] CC-02/acc0 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc0 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc0 balance_after của ledger cuối == balance hiện tại | expected=[1750] actual=[1750] <br>• [OK] CC-02/acc0 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc1 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc1 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc1 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2755] actual=[2755] <br>• [OK] CC-02/acc1 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc1 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc1 balance_after của ledger cuối == balance hiện tại | expected=[2755] actual=[2755] <br>• [OK] CC-02/acc1 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc2 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc2 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc2 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[3760] actual=[3760] <br>• [OK] CC-02/acc2 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc2 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc2 balance_after của ledger cuối == balance hiện tại | expected=[3760] actual=[3760] <br>• [OK] CC-02/acc2 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc3 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc3 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc3 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[4765] actual=[4765] <br>• [OK] CC-02/acc3 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc3 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc3 balance_after của ledger cuối == balance hiện tại | expected=[4765] actual=[4765] <br>• [OK] CC-02/acc3 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc4 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc4 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc4 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[5770] actual=[5770] <br>• [OK] CC-02/acc4 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc4 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc4 balance_after của ledger cuối == balance hiện tại | expected=[5770] actual=[5770] <br>• [OK] CC-02/acc4 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc5 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc5 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc5 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[6775] actual=[6775] <br>• [OK] CC-02/acc5 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc5 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc5 balance_after của ledger cuối == balance hiện tại | expected=[6775] actual=[6775] <br>• [OK] CC-02/acc5 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc6 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc6 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc6 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[7780] actual=[7780] <br>• [OK] CC-02/acc6 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc6 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc6 balance_after của ledger cuối == balance hiện tại | expected=[7780] actual=[7780] <br>• [OK] CC-02/acc6 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc7 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc7 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc7 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[8785] actual=[8785] <br>• [OK] CC-02/acc7 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc7 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc7 balance_after của ledger cuối == balance hiện tại | expected=[8785] actual=[8785] <br>• [OK] CC-02/acc7 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc8 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc8 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc8 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[9790] actual=[9790] <br>• [OK] CC-02/acc8 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc8 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc8 balance_after của ledger cuối == balance hiện tại | expected=[9790] actual=[9790] <br>• [OK] CC-02/acc8 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc9 số financial_transaction | expected=[5] actual=[5] <br>• [OK] CC-02/acc9 account.version tăng đúng số lần cập nhật thành công | expected=[5] actual=[5] <br>• [OK] CC-02/acc9 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[10795] actual=[10795] <br>• [OK] CC-02/acc9 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-02/acc9 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-02/acc9 balance_after của ledger cuối == balance hiện tại | expected=[10795] actual=[10795] <br>• [OK] CC-02/acc9 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] tổng operation SUCCEEDED | expected=[50] actual=[50] <br>• NOTE: CC-02 - phản hồi cuối cùng của client: HTTP 202 x50; tổng số lần bị 503 rồi gửi lại cùng requestId/payload: 107; tối đa 10 lần thử/request.
- **Bằng chứng:** Testing-Evidence/05-Concurrency/CC-02_assertions.txt · Testing-Evidence/05-Concurrency/CC-02_http.json · Testing-Evidence/05-Concurrency/CC-02_sql.txt

## CC-03 — Request trùng khi operation đang PROCESSING: không tạo thêm, không cộng hai lần, 202 != SUCCEEDED — **PASS**
- **Nhóm:** 05-Concurrency · **Thời gian:** 3163 ms
- **Mục tiêu:** Trong lúc worker bị chặn (row lock), 20 request trùng requestId đều nhận PROCESSING cùng correlationId; chỉ 1 operation; tiền chưa đổi; sau khi nhả lock chỉ cộng đúng một lần.
- **Điều kiện ban đầu:** Account ACTIVE số dư 10.000; một session MySQL độc lập giữ row lock account.
- **Dữ liệu đầu vào:** 20 request song song cùng (caller, requestId, payload), amount=2.500.
- **Các bước:** 1) Giữ row lock. 2) Gửi 20 request trùng. 3) Kiểm DB khi còn bị chặn. 4) Nhả lock. 5) Chờ SUCCEEDED, replay, đối soát.
- **Expected:** 20 phản hồi 202/PROCESSING cùng correlationId; 1 operation_request; trong lúc chặn balance/ledger không đổi; sau nhả lock: SUCCEEDED, 1 ledger, balance=12.500, version=1; replay trả 200.
- **Actual:** [OK] 20 phản hồi 202 (kể cả bản trùng) | expected=[20] actual=[20] <br>• [OK] tất cả trả cùng một correlationId (cùng một operation) | expected=[1] actual=[1] <br>• [OK] mọi body là PROCESSING (202 chưa phải SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] đúng 1 operation_request | expected=[1] actual=[1] <br>• [OK] DB: operation vẫn PROCESSING khi bị chặn | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] khi-còn-bị-chặn balance không đổi | expected=[10000] actual=[10000] <br>• [OK] khi-còn-bị-chặn account.version không đổi | expected=[0] actual=[0] <br>• [OK] khi-còn-bị-chặn không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] operation hoàn tất SUCCEEDED sau khi nhả lock <br>• [OK] replay trả 200 | expected=[200] actual=[200] <br>• [OK] replay status | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] CC-03 số financial_transaction | expected=[1] actual=[1] <br>• [OK] CC-03 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] CC-03 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[12500] actual=[12500] <br>• [OK] CC-03 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-03 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-03 balance_after của ledger cuối == balance hiện tại | expected=[12500] actual=[12500] <br>• [OK] CC-03 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] CC-03 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• NOTE: Session 'cc03' giữ row lock service_account.id=fa9d4e3a-ec0f-11f1-81c2-3a43708001fb (BEGIN; SELECT ... FOR UPDATE). <br>• NOTE: CC-03 - phản hồi cuối cùng của client: HTTP 202 x20; tổng số lần bị 503 rồi gửi lại cùng requestId/payload: 17; tối đa 5 lần thử/request.
- **Bằng chứng:** Testing-Evidence/05-Concurrency/CC-03_assertions.txt · Testing-Evidence/05-Concurrency/CC-03_http.json · Testing-Evidence/05-Concurrency/CC-03_sql.txt

## CC-04 — Thành công và thất bại nghiệp vụ trộn lẫn đồng thời trên cùng account — **PASS**
- **Nhóm:** 05-Concurrency · **Thời gian:** 7076 ms
- **Mục tiêu:** Chỉ giao dịch thành công mới đổi balance/version/ledger; thất bại không để lại dấu vết tài chính.
- **Điều kiện ban đầu:** Account ACTIVE số dư 500.000 và một account khác để lấy subscriberId sai.
- **Dữ liệu đầu vào:** 20 hợp lệ + 10 SUBSCRIBER_MISMATCH + 10 vượt max-credit-amount, 40 request song song.
- **Các bước:** 1) Gửi song song. 2) Chờ hoàn tất. 3) Đối soát.
- **Expected:** 20 SUCCEEDED + 20 FAILED; ledger=20; version=20; balance = 500.000 + tổng amount hợp lệ.
- **Actual:** [OK] tất cả operation hoàn tất <br>• [OK] số SUCCEEDED | expected=[20] actual=[20] <br>• [OK] số SUBSCRIBER_MISMATCH | expected=[10] actual=[10] <br>• [OK] số CREDIT_REJECTED | expected=[10] actual=[10] <br>• [OK] CC-04 số financial_transaction | expected=[20] actual=[20] <br>• [OK] CC-04 account.version tăng đúng số lần cập nhật thành công | expected=[20] actual=[20] <br>• [OK] CC-04 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[504210] actual=[504210] <br>• [OK] CC-04 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] CC-04 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] CC-04 balance_after của ledger cuối == balance hiện tại | expected=[504210] actual=[504210] <br>• [OK] CC-04 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] account khác không bị ghi sổ | expected=[0] actual=[0] <br>• [OK] CC-04 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• NOTE: CC-04 - phản hồi cuối cùng của client: HTTP 202 x40; tổng số lần bị 503 rồi gửi lại cùng requestId/payload: 82; tối đa 10 lần thử/request.
- **Bằng chứng:** Testing-Evidence/05-Concurrency/CC-04_assertions.txt · Testing-Evidence/05-Concurrency/CC-04_http.json · Testing-Evidence/05-Concurrency/CC-04_sql.txt

## TX-01 — Rollback toàn bộ Transaction B khi lỗi tại: INSERT financial_transaction (sau khi UPDATE balance) — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 6058 ms
- **Mục tiêu:** Không có partial commit giữa service_account, financial_transaction, operation_request; lỗi không phải 1205/1213 thì không retry nội bộ; Worker vẫn sống và operation recover được sau khi gỡ lỗi.
- **Điều kiện ban đầu:** Account ACTIVE số dư 5.000; trigger BEFORE ... SIGNAL SQLSTATE 45000 ép lỗi đúng điểm cần kiểm.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) Tạo trigger. 2) POST (202). 3) Chờ log worker lỗi. 4) Kiểm DB (balance/version/ledger/operation). 5) Kiểm Worker vẫn xử lý account khác. 6) Gỡ trigger, mô phỏng hết lease, chờ recovery.
- **Expected:** Sau lỗi: balance=5.000, version=0, ledger=0, operation PROCESSING (chưa có response/result_code), không có lỗi 1205/1213 mới. Worker tiếp tục xử lý request khác. Sau gỡ trigger + recovery: SUCCEEDED, balance=6.000, ledger=1, version=1, attempt_count=2, fence=2.
- **Actual:** [OK] HTTP 202 khi nhận | expected=[202] actual=[202] <br>• [OK] Worker ghi log "Money worker failed" cho operation này <br>• [OK] sau-lỗi balance không đổi | expected=[5000] actual=[5000] <br>• [OK] sau-lỗi account.version không đổi | expected=[0] actual=[0] <br>• [OK] sau-lỗi không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] operation vẫn PROCESSING (không partial complete) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] result_code chưa được ghi (completeOperation đã rollback) <br>• [OK] response_payload chưa được ghi | expected=[0] actual=[0] <br>• [OK] attempt_count=1 (một lần lease) | expected=[1] actual=[1] <br>• [OK] không có lỗi 1205 mới (lỗi 1644 không được retry như lock timeout) | expected=[0] actual=[0] <br>• [OK] không có lỗi 1213 mới | expected=[0] actual=[0] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] Worker tiếp tục hoạt động sau khi một operation lỗi | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] recovery hoàn tất operation sau khi gỡ lỗi <br>• [OK] attempt_count=2 | expected=[2] actual=[2] <br>• [OK] fence=2 | expected=[2] actual=[2] <br>• [OK] lease_owner/lease_until/retry_at đã xoá sau khi hoàn tất <br>• [OK] TX-01 số financial_transaction | expected=[1] actual=[1] <br>• [OK] TX-01 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] TX-01 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[6000] actual=[6000] <br>• [OK] TX-01 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] TX-01 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] TX-01 balance_after của ledger cuối == balance hiện tại | expected=[6000] actual=[6000] <br>• [OK] TX-01 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• NOTE: Tạo trigger test trg_it_tx01 (chỉ trong DB test, điều kiện: NEW.account_id='00bc3fd6-ec10-11f1-81c2-3a43708001fb') để ép Transaction B lỗi tại điểm xác định. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation 8b323fab-fd17-4635-b1a5-65d7983e732a về quá khứ.
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-01_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-01_http.json · Testing-Evidence/06-Retry-Recovery/TX-01_sql.txt · Testing-Evidence/06-Retry-Recovery/TX-01_app.log

## TX-02 — Rollback toàn bộ Transaction B khi lỗi tại: UPDATE operation_request -> SUCCEEDED (sau UPDATE balance + INSERT ledger) — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 10171 ms
- **Mục tiêu:** Không có partial commit giữa service_account, financial_transaction, operation_request; lỗi không phải 1205/1213 thì không retry nội bộ; Worker vẫn sống và operation recover được sau khi gỡ lỗi.
- **Điều kiện ban đầu:** Account ACTIVE số dư 5.000; trigger BEFORE ... SIGNAL SQLSTATE 45000 ép lỗi đúng điểm cần kiểm.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) Tạo trigger. 2) POST (202). 3) Chờ log worker lỗi. 4) Kiểm DB (balance/version/ledger/operation). 5) Kiểm Worker vẫn xử lý account khác. 6) Gỡ trigger, mô phỏng hết lease, chờ recovery.
- **Expected:** Sau lỗi: balance=5.000, version=0, ledger=0, operation PROCESSING (chưa có response/result_code), không có lỗi 1205/1213 mới. Worker tiếp tục xử lý request khác. Sau gỡ trigger + recovery: SUCCEEDED, balance=6.000, ledger=1, version=1, attempt_count=2, fence=2.
- **Actual:** [OK] HTTP 202 khi nhận | expected=[202] actual=[202] <br>• [OK] Worker ghi log "Money worker failed" cho operation này <br>• [OK] sau-lỗi balance không đổi | expected=[5000] actual=[5000] <br>• [OK] sau-lỗi account.version không đổi | expected=[0] actual=[0] <br>• [OK] sau-lỗi không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] operation vẫn PROCESSING (không partial complete) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] result_code chưa được ghi (completeOperation đã rollback) <br>• [OK] response_payload chưa được ghi | expected=[0] actual=[0] <br>• [OK] attempt_count=1 (một lần lease) | expected=[1] actual=[1] <br>• [OK] không có lỗi 1205 mới (lỗi 1644 không được retry như lock timeout) | expected=[0] actual=[0] <br>• [OK] không có lỗi 1213 mới | expected=[0] actual=[0] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] request khác sau lỗi (caller khác để không dính trigger): code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] Worker tiếp tục hoạt động sau khi một operation lỗi | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] recovery hoàn tất operation sau khi gỡ lỗi <br>• [OK] attempt_count=2 | expected=[2] actual=[2] <br>• [OK] fence=2 | expected=[2] actual=[2] <br>• [OK] lease_owner/lease_until/retry_at đã xoá sau khi hoàn tất <br>• [OK] TX-02 số financial_transaction | expected=[1] actual=[1] <br>• [OK] TX-02 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] TX-02 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[6000] actual=[6000] <br>• [OK] TX-02 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] TX-02 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] TX-02 balance_after của ledger cuối == balance hiện tại | expected=[6000] actual=[6000] <br>• [OK] TX-02 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• NOTE: Tạo trigger test trg_it_tx02 (chỉ trong DB test, điều kiện: NEW.status='SUCCEEDED' AND NEW.caller_id='it-tx02-29231230') để ép Transaction B lỗi tại điểm xác định. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation cfb9c02d-ac4e-4ff0-a5c0-24937c963096 về quá khứ.
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-02_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-02_http.json · Testing-Evidence/06-Retry-Recovery/TX-02_sql.txt · Testing-Evidence/06-Retry-Recovery/TX-02_app.log

## TX-03 — Row Lock Timeout (1205) lần 1 => retry nội bộ thành công (không cần recovery) — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 5805 ms
- **Mục tiêu:** Chứng minh logic retry 1205 của processCreditWithRety thực sự chạy: lỗi 1205 xảy ra phía MySQL, operation vẫn SUCCEEDED trong CÙNG một lease (attempt_count=1).
- **Điều kiện ban đầu:** innodb_lock_wait_timeout của instance test = 2s; session độc lập giữ row lock account ~2,8s sau khi worker bắt đầu chờ.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) Giữ row lock. 2) POST. 3) Chờ worker bị chặn. 4) Giữ thêm 2,8s (> timeout 2s) rồi nhả. 5) Chờ SUCCEEDED. 6) Đối chiếu counter lỗi 1205 và attempt_count.
- **Expected:** Counter lỗi 1205 tăng đúng 1; operation SUCCEEDED với attempt_count=1, fence=1; thời gian hoàn tất > 2s; balance +1.000 đúng một lần; không có lỗi 1213.
- **Actual:** [OK] HTTP 202 | expected=[202] actual=[202] <br>• [OK] worker đang chờ row lock (performance_schema.data_lock_waits) <br>• [OK] operation SUCCEEDED <br>• [OK] MySQL đã raise đúng 1 lỗi 1205 (lần chờ đầu hết hạn) | expected=[1] actual=[1] <br>• [OK] không có 1213 | expected=[0] actual=[0] <br>• [OK] attempt_count=1 => hoàn tất trong CÙNG lease, tức retry nội bộ (không phải recovery) | expected=[1] actual=[1] <br>• [OK] fence=1 | expected=[1] actual=[1] <br>• [OK] thời gian hoàn tất (3.8 s) > innodb_lock_wait_timeout (2s) => đã qua ít nhất một lần timeout <br>• [OK] TX-03 số financial_transaction | expected=[1] actual=[1] <br>• [OK] TX-03 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] TX-03 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2000] actual=[2000] <br>• [OK] TX-03 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] TX-03 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] TX-03 balance_after của ledger cuối == balance hiện tại | expected=[2000] actual=[2000] <br>• [OK] TX-03 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• NOTE: Session 'tx03' giữ row lock service_account.id=0a7fa398-ec10-11f1-81c2-3a43708001fb (BEGIN; SELECT ... FOR UPDATE). <br>• NOTE: performance_schema ER_LOCK_WAIT_TIMEOUT(1205): delta = 1 <br>• NOTE: Thời gian client đo từ lúc POST tới lúc thấy SUCCEEDED = 3.8 s (lưu ý: KHÔNG dùng received_at - xem DEF-007: lệch 7 giờ theo múi giờ JVM).
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-03_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-03_http.json · Testing-Evidence/06-Retry-Recovery/TX-03_sql.txt

## TX-04 — 1205 trên cả 3 lần retry nội bộ => operation giữ PROCESSING, không partial commit, recovery hoàn tất sau — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 15545 ms
- **Mục tiêu:** Hết maxAttempts=3 thì lỗi được ném ra, worker ghi log và đi tiếp; dữ liệu không đổi; recovery xử lý khi hết lease.
- **Điều kiện ban đầu:** Row lock giữ liên tục tới khi worker bỏ cuộc (~6,3s); lock-wait-timeout=2s.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) Giữ row lock. 2) POST. 3) Chờ log worker lỗi. 4) Kiểm DB khi vẫn giữ lock. 5) Nhả lock, mô phỏng hết lease, chờ recovery.
- **Expected:** Counter 1205 tăng đúng 3 (3 attempt); khi lỗi: PROCESSING, attempt_count=1, balance/version/ledger không đổi; sau recovery: SUCCEEDED, attempt_count=2, fence=2, balance +1.000 một lần.
- **Actual:** [OK] HTTP 202 | expected=[202] actual=[202] <br>• [OK] worker bỏ cuộc sau 3 lần retry và ghi log lỗi <br>• [OK] MySQL raise đúng 3 lỗi 1205 tương ứng 3 attempt của processCreditWithRety | expected=[3] actual=[3] <br>• [OK] operation vẫn PROCESSING | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] attempt_count=1 | expected=[1] actual=[1] <br>• [OK] sau-3-lần-lỗi balance không đổi | expected=[1000] actual=[1000] <br>• [OK] sau-3-lần-lỗi account.version không đổi | expected=[0] actual=[0] <br>• [OK] sau-3-lần-lỗi không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] recovery hoàn tất sau khi nhả lock <br>• [OK] attempt_count=2 sau recovery | expected=[2] actual=[2] <br>• [OK] fence=2 sau recovery | expected=[2] actual=[2] <br>• [OK] TX-04 số financial_transaction | expected=[1] actual=[1] <br>• [OK] TX-04 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] TX-04 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2000] actual=[2000] <br>• [OK] TX-04 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] TX-04 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] TX-04 balance_after của ledger cuối == balance hiện tại | expected=[2000] actual=[2000] <br>• [OK] TX-04 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] TX-04 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• NOTE: Session 'tx04' giữ row lock service_account.id=0deae65c-ec10-11f1-81c2-3a43708001fb (BEGIN; SELECT ... FOR UPDATE). <br>• NOTE: performance_schema ER_LOCK_WAIT_TIMEOUT(1205): delta = 3 (kỳ vọng 3 = maxAttempts) <br>• NOTE: Log có 1 dòng nhắc Lock wait timeout/1205 <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation 9312bbd5-b1ca-46d3-88f5-e6f1f7ec7071 về quá khứ.
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-04_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-04_http.json · Testing-Evidence/06-Retry-Recovery/TX-04_sql.txt · Testing-Evidence/06-Retry-Recovery/TX-04_app.log

## TX-05 — Deadlock có kiểm soát (1213) => retry nội bộ thành công — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 2343 ms
- **Mục tiêu:** Tạo deadlock thật giữa Transaction B của ứng dụng và một session độc lập, ứng dụng là victim, retry 1213 chạy và hoàn tất đúng một lần.
- **Điều kiện ban đầu:** Session S1 sửa 40 dòng bảng scratch (để "nặng" hơn) + giữ lock account; worker giữ lock operation_request và chờ account; S1 lại xin lock operation_request => chu trình.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) S1 giữ account. 2) POST. 3) Chờ worker bị chặn. 4) S1 SELECT operation_request FOR UPDATE => deadlock. 5) Xác định victim. 6) S1 ROLLBACK. 7) Chờ SUCCEEDED.
- **Expected:** Counter 1213 tăng đúng 1; victim là ứng dụng (S1 không bị 1213); operation SUCCEEDED với attempt_count=1 (retry nội bộ); balance +1.000 đúng một lần; INNODB STATUS có LATEST DETECTED DEADLOCK.
- **Actual:** [OK] HTTP 202 | expected=[202] actual=[202] <br>• [OK] worker đang giữ lock operation_request và chờ account <br>• [OK] MySQL phát hiện đúng 1 deadlock (1213) | expected=[1] actual=[1] <br>• [OK] victim là Transaction B của ứng dụng (S1 không nhận ERROR 1213) <br>• [OK] operation SUCCEEDED sau retry 1213 <br>• [OK] attempt_count=1 => retry 1213 nội bộ trong cùng lease | expected=[1] actual=[1] <br>• [OK] fence=1 | expected=[1] actual=[1] <br>• [OK] TX-05 số financial_transaction | expected=[1] actual=[1] <br>• [OK] TX-05 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] TX-05 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2000] actual=[2000] <br>• [OK] TX-05 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] TX-05 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] TX-05 balance_after của ledger cuối == balance hiện tại | expected=[2000] actual=[2000] <br>• [OK] TX-05 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• NOTE: Output S1 sau khi xin lock operation_request: 3312e4ba-7f58-49ca-a725-f698bab92168 <br>• NOTE: performance_schema ER_LOCK_DEADLOCK(1213): delta = 1
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-05_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-05_http.json · Testing-Evidence/06-Retry-Recovery/TX-05_sql.txt

## AD-01 — Semaphore giới hạn đúng 4 Claim đồng thời; request thứ 5 trở đi nhận HTTP 503 ngay — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 6772 ms
- **Mục tiêu:** Kiểm chứng ClaimAdmissionControl ở mức hệ thống: chỉ 4 request được vào vùng Claim cùng lúc, phần còn lại bị từ chối ngay (không xếp hàng); gửi lại đúng requestId/payload sau đó được nhận.
- **Điều kiện ban đầu:** LOCK TABLES operation_request WRITE giữ bởi session độc lập => 4 request đầu bị kẹt ở bước kiểm backlog (metadata lock); account ACTIVE 0.
- **Dữ liệu đầu vào:** 12 request đồng thời (requestId khác nhau, amount=100*k).
- **Các bước:** 1) Giữ table lock. 2) Bắn 12 request bất đồng bộ. 3) Sau 3s đếm request đã trả lời / đang kẹt và số truy vấn đang chờ metadata lock. 4) Nhả lock. 5) Kiểm DB. 6) Gửi lại 8 request bị 503 với đúng requestId/payload.
- **Expected:** Đúng 8 request trả 503 ngay; đúng 4 request đang kẹt (4 truy vấn COUNT(*) chờ metadata lock); sau nhả lock 4 request này trả 202; DB chỉ có 4 operation (8 request bị 503 không để lại bản ghi); gửi lại 8 request được 202; tổng 12 ledger đúng.
- **Actual:** [OK] 8 request bị từ chối ngay | expected=[8] actual=[8] <br>• [OK] đúng 4 request vào được vùng Claim (kẹt ở table lock) => Semaphore = 4 | expected=[4] actual=[4] <br>• [OK] đúng 4 kết nối DB đang chờ metadata lock cho bước kiểm backlog | expected=[4] actual=[4] <br>• [OK] cả 8 phản hồi sớm đều HTTP 503 | expected=[8] actual=[8] <br>• [OK] 4 request bị kẹt trả HTTP 202 sau khi nhả lock | expected=[4] actual=[4] <br>• [OK] DB chỉ có 4 operation (503 không để lại bản ghi) | expected=[4] actual=[4] <br>• [OK] gửi lại đúng requestId/payload cũ => 8 request được nhận (202) | expected=[8] actual=[8] <br>• [OK] tất cả hoàn tất <br>• [OK] AD-01 số financial_transaction | expected=[12] actual=[12] <br>• [OK] AD-01 account.version tăng đúng số lần cập nhật thành công | expected=[12] actual=[12] <br>• [OK] AD-01 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[7800] actual=[7800] <br>• [OK] AD-01 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] AD-01 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] AD-01 balance_after của ledger cuối == balance hiện tại | expected=[7800] actual=[7800] <br>• [OK] AD-01 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] tổng ledger = 100*(1+..+12) = 7.800 (mỗi request đúng một lần) | expected=[7800] actual=[7800] <br>• NOTE: Session 'ad01' giữ LOCK TABLES operation_request WRITE. <br>• NOTE: Sau 3s: đã trả lời=8, đang kẹt=4, truy vấn COUNT(*) chờ metadata lock=4
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD-01_assertions.txt · Testing-Evidence/07-Backpressure/AD-01_http.json · Testing-Evidence/07-Backpressure/AD-01_sql.txt

## AD-02 — Backpressure: backlog PROCESSING >= 1000 => HTTP 503; không mất operation đã nhận; nhận lại khi backlog giảm — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 4143 ms
- **Mục tiêu:** Kiểm chứng MAX_CREDIT_BACKLOG=1000 (OperationRequestDAO.isCreditBacklogFull): 503 khi đầy, biên 999/1000, gửi lại cùng requestId được nhận, operation đã nhận trước đó còn nguyên.
- **Điều kiện ban đầu:** Seed bằng SQL các operation PROCESSING giả (caller bp-seed-<run>, retry_at +1 ngày để recovery không đụng) cho tới khi backlog = 1000; có sẵn 1 operation SUCCEEDED trước khi seed.
- **Dữ liệu đầu vào:** Request R1 (khi backlog=1000), retry R1 (khi backlog=999), request R2 (khi backlog=1000 trở lại).
- **Các bước:** 1) Tạo operation hoàn tất D. 2) Seed tới 1000. 3) POST R1 => 503. 4) Replay D khi đầy (ghi nhận). 5) Đóng 1 seed (999) rồi gửi lại R1. 6) Seed lại tới 1000, POST R2 => 503. 7) Đóng toàn bộ seed.
- **Expected:** R1 lần 1: 503 và không có bản ghi; sau khi backlog=999 gửi lại R1: 202 rồi SUCCEEDED đúng 1 ledger; R2 khi 1000: 503; mọi seed vẫn PROCESSING nguyên vẹn cho tới khi test đóng; D không bị ảnh hưởng.
- **Actual:** [OK] D (trước khi seed): HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] D (trước khi seed): body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] D (trước khi seed): code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] operation D hoàn tất trước khi seed | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] backlog = 1000 sau khi seed | expected=[1000] actual=[1000] <br>• [OK] R1 bị Backpressure HTTP 503 (khác 202) | expected=[503] actual=[503] <br>• [OK] R1 không để lại operation_request | expected=[0] actual=[0] <br>• [OK] operation D vẫn SUCCEEDED, không bị ảnh hưởng | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] backlog = 999 sau khi đóng 1 seed | expected=[999] actual=[999] <br>• [OK] R1 gửi lại khi backlog=999 (cùng requestId/payload): HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] R1 gửi lại khi backlog=999 (cùng requestId/payload): body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] R1 gửi lại khi backlog=999 (cùng requestId/payload): code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] R1 gửi lại được xử lý SUCCEEDED (hệ thống tiếp nhận trở lại) | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• [OK] đúng 2 ledger (D và R1), R1 không bị ghi hai lần | expected=[2] actual=[2] <br>• [OK] backlog = 1000 trở lại | expected=[1000] actual=[1000] <br>• [OK] R2 bị 503 khi backlog = 1000 | expected=[503] actual=[503] <br>• [OK] mọi operation seed vẫn PROCESSING nguyên vẹn (không bị xử lý/mất) | expected=[1000] actual=[1000] <br>• [OK] backlog về 0 sau khi dọn seed | expected=[0] actual=[0] <br>• [OK] R3 sau khi backlog giảm hẳn: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] R3 sau khi backlog giảm hẳn: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] R3 sau khi backlog giảm hẳn: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] hệ thống nhận request bình thường trở lại | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• NOTE: Backlog hiện có = 0; seed thêm 1000 operation để chạm ngưỡng 1000. <br>• NOTE: Body 503: {"timestamp":"2026-11-29T16:15:38.307Z","status":503,"error":"Service Unavailable","path":"/api/v1/accounts/1ca3cdd3-ec10-11f1-81c2-3a43708001fb/credits"} <br>• NOTE: OBS-03: replay của operation đã SUCCEEDED khi backlog đầy trả HTTP 503 (kỳ vọng thiết kế: replay là đọc lại kết quả đã có). <br>• NOTE: Đã đóng 1000 operation seed (FAILED/TEST_CLOSED) để dọn môi trường.
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD-02_assertions.txt · Testing-Evidence/07-Backpressure/AD-02_http.json · Testing-Evidence/07-Backpressure/AD-02_sql.txt

## AD-03 — 700 operation khi toàn bộ worker bị chặn (queue RAM 500 bị vượt): không mất operation, xử lý đúng một lần sau khi nhả — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 109082 ms
- **Mục tiêu:** Operation đã được tiếp nhận (202) nhưng không vào được queue RAM vẫn nằm trong DB và được recovery xử lý; chỉ 4 worker chạy đồng thời; kết quả đối soát đúng.
- **Điều kiện ban đầu:** LOCK TABLES service_account WRITE chặn cả 4 worker; backlog 700 < 1000 (không kích hoạt Backpressure).
- **Dữ liệu đầu vào:** 700 request, amount=10, ThrottleLimit=16; 503 (Semaphore) thì gửi lại đúng requestId/payload.
- **Các bước:** 1) Giữ table lock. 2) Gửi 700 request. 3) Kiểm: 700 PROCESSING, đúng 4 worker bị chặn. 4) Nhả lock. 5) Chờ tất cả SUCCEEDED (scheduler nạp phần vượt queue). 6) Đối soát. 7) Gửi thêm một request.
- **Expected:** Mọi request cuối cùng nhận 202; trong khi chặn: 700 operation PROCESSING, 4 worker chờ lock, balance/ledger chưa đổi; sau nhả lock: 700 SUCCEEDED, 700 ledger, balance=7.000, version=700, chuỗi liền mạch; request mới vẫn được nhận.
- **Actual:** [OK] cả 700 request cuối cùng được nhận với HTTP 202 | expected=[700] actual=[700] <br>• [OK] 700 operation ở trạng thái PROCESSING (202 chưa phải SUCCEEDED) | expected=[700] actual=[700] <br>• [OK] đúng 4 worker bị chặn (WORKER_COUNT=4) | expected=[4] actual=[4] <br>• [OK] đúng 4 operation đã được lease | expected=[4] actual=[4] <br>• [OK] cả 700 operation rời PROCESSING (không mất operation nào) <br>• [OK] 700 operation SUCCEEDED | expected=[700] actual=[700] <br>• [OK] tổng ledger = 7.000 | expected=[7000] actual=[7000] <br>• [OK] AD-03 số financial_transaction | expected=[700] actual=[700] <br>• [OK] AD-03 account.version tăng đúng số lần cập nhật thành công | expected=[700] actual=[700] <br>• [OK] AD-03 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[7000] actual=[7000] <br>• [OK] AD-03 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] AD-03 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] AD-03 balance_after của ledger cuối == balance hiện tại | expected=[7000] actual=[7000] <br>• [OK] AD-03 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] AD-03 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• [OK] request mới sau khi drain: HTTP 202 Accepted khi nhận operation mới | expected=[202] actual=[202] <br>• [OK] request mới sau khi drain: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED) | expected=[PROCESSING] actual=[PROCESSING] <br>• [OK] request mới sau khi drain: code CREDIT_ACCEPTED | expected=[CREDIT_ACCEPTED] actual=[CREDIT_ACCEPTED] <br>• [OK] hệ thống tiếp nhận request trở lại sau khi backlog giảm | expected=[SUCCEEDED] actual=[SUCCEEDED] <br>• NOTE: Session 'ad03' giữ LOCK TABLES service_account WRITE. <br>• NOTE: Gửi 700 request mất 19s <br>• NOTE: AD-03 - phản hồi cuối cùng của client: HTTP 202 x700; tổng số lần bị 503 rồi gửi lại cùng requestId/payload: 2068; tối đa 35 lần thử/request. <br>• NOTE: Queue RAM giới hạn 500; 700 - 4 (đang xử lý) = 696 operation chờ => ít nhất 196 operation không thể nằm trong queue RAM. <br>• NOTE: Drain 700 operation sau khi nhả lock mất 87s <br>• NOTE: attempt_count tối đa = 1; số operation phải lease >1 lần = 0
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD-03_assertions.txt · Testing-Evidence/07-Backpressure/AD-03_http.json · Testing-Evidence/07-Backpressure/AD-03_sql.txt

## AD-05 — Shutdown graceful (Ctrl+C) khi worker đang bận, restart: Worker Pool dừng/khởi động đúng, operation đang xử lý được recovery đúng một lần — **PASS**
- **Nhóm:** 07-Backpressure · **Thời gian:** 26767 ms
- **Mục tiêu:** Kiểm chứng @PreDestroy MoneyQueueWorker, tiến trình thoát được khi worker kẹt trong JDBC, instance mới khởi động lại đủ 4 worker và hoàn tất mọi operation.
- **Điều kiện ban đầu:** Table lock service_account chặn 4 worker; 6 operation đã Claim (4 đã lease, 2 chỉ trong queue RAM).
- **Dữ liệu đầu vào:** 6 request amount=100*k (tổng 2.100).
- **Các bước:** 1) Giữ table lock, POST 6 request. 2) Gửi Ctrl+C tới đúng tiến trình instance test. 3) Đo thời gian thoát, đọc log shutdown. 4) Dọn kết nối mồ côi, nhả lock. 5) Khởi động lại. 6) MÔ PHỎNG hết lease (SQL) cho các operation đã lease. 7) Chờ SUCCEEDED, đối soát.
- **Expected:** Tiến trình thoát trong 60s; log có "Money workers shutdown requested"; không partial commit; instance mới log "Started 4 money workers"; 6 operation SUCCEEDED đúng một lần (ledger=6, balance=2.100).
- **Actual:** [OK] submit#1 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#2 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#3 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#4 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#5 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#6 HTTP 202 | expected=[202] actual=[202] <br>• [OK] worker bị chặn <br>• [OK] tiến trình thoát graceful trong 60s (không treo vì worker kẹt JDBC) <br>• [OK] log có "Money workers shutdown requested" (@PreDestroy chạy) <br>• [OK] không còn transaction mở của app đã tắt <br>• [OK] sau-shutdown balance không đổi | expected=[0] actual=[0] <br>• [OK] sau-shutdown account.version không đổi | expected=[0] actual=[0] <br>• [OK] sau-shutdown không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] cả 6 operation vẫn PROCESSING (không mất) | expected=[6] actual=[6] <br>• [OK] instance mới khởi động đủ 4 worker | expected=[1] actual=[1] <br>• [OK] cả 6 operation hoàn tất sau restart <br>• [OK] 6 operation SUCCEEDED | expected=[6] actual=[6] <br>• [OK] AD-05 số financial_transaction | expected=[6] actual=[6] <br>• [OK] AD-05 account.version tăng đúng số lần cập nhật thành công | expected=[6] actual=[6] <br>• [OK] AD-05 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2100] actual=[2100] <br>• [OK] AD-05 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] AD-05 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] AD-05 balance_after của ledger cuối == balance hiện tại | expected=[2100] actual=[2100] <br>• [OK] AD-05 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] tổng ledger = 2.100 | expected=[2100] actual=[2100] <br>• [OK] AD-05 operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• NOTE: Session 'ad05' giữ LOCK TABLES service_account WRITE. <br>• NOTE: Gửi Ctrl+C; tiến trình thoát=True sau 1.3 s. <br>• NOTE: 6 operation đã lease trước shutdown; MÔ PHỎNG hết lease cho chúng (SQL) để recovery chạy ngay. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation b2c38ac1-8937-46f4-9991-43d713d79fe2 về quá khứ. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation 9329ba16-b45f-4dc3-97fc-ae14ef7b028d về quá khứ. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation 5516ab85-7cb0-4f8f-aa26-f9944a7969e9 về quá khứ. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation bb250ea9-a826-4330-a8e5-10031c28cbba về quá khứ. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation 85d7e4b4-e37e-4853-8bb9-da55cd733c8d về quá khứ. <br>• NOTE: MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation f62f89b5-eb84-4496-b3c1-e28c68aa057e về quá khứ.
- **Bằng chứng:** Testing-Evidence/07-Backpressure/AD-05_assertions.txt · Testing-Evidence/07-Backpressure/AD-05_http.json · Testing-Evidence/07-Backpressure/AD-05_sql.txt · Testing-Evidence/07-Backpressure/AD-05_app.log · Testing-Evidence/07-Backpressure/AD-05_app_restarted.log

## RC-01 — Crash (kill -9) sau Transaction A / trước hoàn tất B: restart tự recovery, mỗi operation đúng MỘT lần — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 66968 ms
- **Mục tiêu:** Operation đã Claim không bị mất khi BlockingQueue trong RAM bị mất; sau restart được xử lý đúng một lần; operation chưa lease được nhặt ngay, operation đã lease phải chờ hết lease thật (~60s).
- **Điều kiện ban đầu:** Account ACTIVE 10.000; LOCK TABLES service_account WRITE giữ bởi session độc lập để 4 worker bị chặn ở bước khoá account (không phát sinh timeout), 2 operation còn nằm trong queue RAM.
- **Dữ liệu đầu vào:** 6 request credit, amount = 100*k (k=1..6); tổng 2.100.
- **Các bước:** 1) Giữ table lock. 2) POST 6 request. 3) Xác nhận đúng 4 worker bị chặn. 4) Kill -9 tiến trình instance test, dọn kết nối MySQL mồ côi, nhả lock. 5) Kiểm DB (không partial commit). 6) Khởi động lại instance. 7) Chờ recovery THẬT (không mô phỏng thời gian). 8) Đối soát và replay.
- **Expected:** Trước restart: 6 operation PROCESSING, 4 đã lease (attempt_count=1), 2 chưa lease (attempt_count=0), balance/version/ledger không đổi. Sau restart: cả 6 SUCCEEDED đúng một lần (ledger=6, balance=12.100, version=6); 2 operation chưa lease xong sớm (attempt 1/fence 1), 4 operation đã lease xong sau khi hết lease (attempt 2/fence 2); lease_owner/lease_until/retry_at đã xoá; replay trả 200 cùng correlationId.
- **Actual:** [OK] submit#1 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#2 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#3 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#4 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#5 HTTP 202 | expected=[202] actual=[202] <br>• [OK] submit#6 HTTP 202 | expected=[202] actual=[202] <br>• [OK] worker bị chặn ở bước khoá account <br>• [OK] đúng 4 worker (WORKER_COUNT=4) bị chặn dù có 6 operation => pool worker giới hạn 4 | expected=[4] actual=[4] <br>• [OK] 4 operation đã được worker lease (attempt_count=1) | expected=[4] actual=[4] <br>• [OK] 2 operation chỉ nằm trong queue RAM (attempt_count=0) | expected=[2] actual=[2] <br>• [OK] tiến trình instance test (PID 26836) đã bị kill <br>• [OK] không còn transaction mở của app cũ <br>• [OK] sau-crash balance không đổi | expected=[10000] actual=[10000] <br>• [OK] sau-crash account.version không đổi | expected=[0] actual=[0] <br>• [OK] sau-crash không có financial_transaction mới | expected=[0] actual=[0] <br>• [OK] cả 6 operation vẫn PROCESSING sau crash (không mất) | expected=[6] actual=[6] <br>• [OK] 2 operation chưa lease được recovery nhặt ngay sau restart (mất 0s kể từ khi app sẵn sàng) <br>• [OK] cả 6 operation SUCCEEDED sau restart (recovery thật) <br>• [OK] op#1 (đã lease trước crash=True) status/attempt_count/fence | expected=[SUCCEEDED/2/2] actual=[SUCCEEDED/2/2] <br>• [OK] op#1 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#1 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] op#2 (đã lease trước crash=True) status/attempt_count/fence | expected=[SUCCEEDED/2/2] actual=[SUCCEEDED/2/2] <br>• [OK] op#2 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#2 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] op#3 (đã lease trước crash=True) status/attempt_count/fence | expected=[SUCCEEDED/2/2] actual=[SUCCEEDED/2/2] <br>• [OK] op#3 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#3 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] op#4 (đã lease trước crash=True) status/attempt_count/fence | expected=[SUCCEEDED/2/2] actual=[SUCCEEDED/2/2] <br>• [OK] op#4 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#4 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] op#5 (đã lease trước crash=False) status/attempt_count/fence | expected=[SUCCEEDED/1/1] actual=[SUCCEEDED/1/1] <br>• [OK] op#5 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#5 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] op#6 (đã lease trước crash=False) status/attempt_count/fence | expected=[SUCCEEDED/1/1] actual=[SUCCEEDED/1/1] <br>• [OK] op#6 lease_owner/lease_until/retry_at đã xoá <br>• [OK] op#6 replay: 200/SUCCEEDED/cùng correlationId (xử lý đúng một lần) <br>• [OK] RC-01 số financial_transaction | expected=[6] actual=[6] <br>• [OK] RC-01 account.version tăng đúng số lần cập nhật thành công | expected=[6] actual=[6] <br>• [OK] RC-01 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[12100] actual=[12100] <br>• [OK] RC-01 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] RC-01 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] RC-01 balance_after của ledger cuối == balance hiện tại | expected=[12100] actual=[12100] <br>• [OK] RC-01 không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] tổng ledger = 2.100 (không cộng hai lần, không thiếu) | expected=[2100] actual=[2100] <br>• NOTE: Session 'rc01' giữ LOCK TABLES service_account WRITE. <br>• NOTE: Trước crash: đã lease=4, chưa lease (chỉ nằm trong queue RAM)=2 <br>• NOTE: Đã dọn 4 kết nối MySQL mồ côi của tiến trình bị kill. <br>• NOTE: Instance khởi động lại lúc 23:18:14 (log mới: E:\WINDOW\Project\Telecom-Management-System\Testing-Evidence\_logs\app-20261129231230-after-crash.log) <br>• NOTE: Tất cả 6 operation hoàn tất sau 46s kể từ khi app khởi động lại (4 operation đã lease phải chờ lease/retry 60s thật).
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC-01_assertions.txt · Testing-Evidence/06-Retry-Recovery/RC-01_http.json · Testing-Evidence/06-Retry-Recovery/RC-01_sql.txt · Testing-Evidence/06-Retry-Recovery/RC-01_app_restarted.log

## RC-07 — Operation hết ngân sách recovery bị scheduler thật đánh dấu RECOVERY_EXHAUSTED và dọn lease/retry — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 6789 ms
- **Mục tiêu:** Quan sát scheduler thật (không gọi DAO trực tiếp): attempt_count>=8 và hết hạn => result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until=NULL, fence+1, không xử lý tiền.
- **Điều kiện ban đầu:** Operation PROCESSING dựng bằng SQL: attempt_count=8, fence=8, lease/retry đã quá hạn; account ACTIVE 1.000.
- **Dữ liệu đầu vào:** amountVnd=1.000
- **Các bước:** 1) Seed operation. 2) Chờ scheduler (chu kỳ 5s). 3) Đọc operation. 4) Kiểm tiền. 5) Replay cùng requestId/payload để ghi nhận hành vi phía client.
- **Expected:** Trong <=30s: result_code=RECOVERY_EXHAUSTED, retry_at/lease_owner/lease_until NULL, fence=9, attempt_count=8; balance/ledger không đổi.
- **Actual:** [OK] scheduler thật đánh dấu RECOVERY_EXHAUSTED <br>• [OK] fence tăng thêm 1 (vô hiệu hoá worker cũ) | expected=[9] actual=[9] <br>• [OK] attempt_count giữ nguyên 8 | expected=[8] actual=[8] <br>• [OK] retry_at/lease_owner/lease_until đã xoá <br>• [OK]  balance không đổi | expected=[1000] actual=[1000] <br>• [OK]  account.version không đổi | expected=[0] actual=[0] <br>• [OK]  không có financial_transaction mới | expected=[0] actual=[0] <br>• NOTE: OBS-02: sau RECOVERY_EXHAUSTED operation vẫn status=PROCESSING; replay trả HTTP 202 body.status=PROCESSING (client không bao giờ nhận kết quả cuối).
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC-07_assertions.txt · Testing-Evidence/06-Retry-Recovery/RC-07_http.json · Testing-Evidence/06-Retry-Recovery/RC-07_sql.txt · Testing-Evidence/06-Retry-Recovery/RC-07_app.log

## RC-08 — Operation đã Claim nhưng không nằm trong queue RAM được scheduler nhặt và xử lý đúng một lần — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 5764 ms
- **Mục tiêu:** Mô phỏng queue RAM bị mất/đầy: operation chỉ có trong DB (attempt_count=0, chưa lease) vẫn được xử lý.
- **Điều kiện ban đầu:** Operation PROCESSING dựng bằng SQL (đúng payload/fingerprint), retry_at đã tới hạn, không ai enqueue.
- **Dữ liệu đầu vào:** amountVnd=1.000, account ACTIVE 1.000
- **Các bước:** 1) Seed operation. 2) Chờ scheduler nhặt. 3) Replay bằng HTTP đúng requestId/payload.
- **Expected:** SUCCEEDED với attempt_count=1, fence=1; balance=2.000; 1 ledger; replay 200 cùng correlationId; lease/retry đã xoá.
- **Actual:** [OK] scheduler nhặt và hoàn tất operation chỉ có trong DB <br>• [OK] attempt_count/fence | expected=[1/1] actual=[1/1] <br>• [OK] lease/retry đã xoá <br>• [OK] replay: 200/SUCCEEDED/đúng correlationId <br>• [OK] RC-08 số financial_transaction | expected=[1] actual=[1] <br>• [OK] RC-08 account.version tăng đúng số lần cập nhật thành công | expected=[1] actual=[1] <br>• [OK] RC-08 balance == initial + tổng ledger (không Lost Update / không cộng hai lần) | expected=[2000] actual=[2000] <br>• [OK] RC-08 balance_after = balance_before + amount_vnd cho mọi ledger | expected=[0] actual=[0] <br>• [OK] RC-08 chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu | expected=[0] actual=[0] <br>• [OK] RC-08 balance_after của ledger cuối == balance hiện tại | expected=[2000] actual=[2000] <br>• [OK] RC-08 không operation nào có >1 ledger | expected=[0] actual=[0]
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/RC-08_assertions.txt · Testing-Evidence/06-Retry-Recovery/RC-08_http.json · Testing-Evidence/06-Retry-Recovery/RC-08_sql.txt

## TX-07 — Scheduler (markExhaustedCredits) không được bị chặn bởi một operation đang bị worker giữ row lock — **FAIL**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 17016 ms
- **Mục tiêu:** Vòng recovery phải tiếp tục chạy khi một worker đang xử lý/chờ lock; UPDATE ... ORDER BY retry_at,id LIMIT không được chờ lock của hàng không thuộc đối tượng cần đánh dấu.
- **Điều kiện ban đầu:** Một operation PROCESSING (attempt_count=1, retry_at/lease_until +60s - đúng trạng thái sau khi worker giành lease) bị session độc lập giữ FOR UPDATE, mô phỏng worker đang ở Transaction B.
- **Dữ liệu đầu vào:** Câu UPDATE của CreditRecoveryScheduler.handleExhaustedCredits (OperationRequestDAO.markExhaustedCredits) chạy 2 cách: do scheduler thật (theo dõi log 13s) và chạy trực tiếp với innodb_lock_wait_timeout=2s.
- **Các bước:** 1) Seed operation + giữ FOR UPDATE. 2) EXPLAIN câu UPDATE. 3) Chạy UPDATE trực tiếp, đo thời gian. 4) Quan sát log scheduler 13s (>=2 chu kỳ). 5) Nhả lock, đóng seed.
- **Expected:** UPDATE hoàn tất < 1s (không chờ lock vì không có hàng nào khớp điều kiện); log scheduler không có "Failed to mark exhausted credits".
- **Actual:** [XX] UPDATE không bị chặn bởi hàng không khớp điều kiện (thực tế 2162 ms; DEF-005) <br>• [XX] scheduler thật không bị lỗi 1205 khi một worker đang giữ lock operation (DEF-005) | expected=[0] actual=[2] <br>• NOTE: Session 'tx07' giữ FOR UPDATE trên operation 9f9e4956-ec10-11f1-81c2-3a43708001fb (không khớp điều kiện attempt_count>=8). <br>• NOTE: UPDATE của scheduler chạy trực tiếp: 2162 ms; kết quả: ERROR 1205 (HY000) at line 1: Lock wait timeout exceeded; try restarting transaction <br>• NOTE: Trong 13s quan sát, scheduler thật ghi 2 lần 'Failed to mark exhausted credits' (lock wait timeout).
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-07_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-07_sql.txt · Testing-Evidence/06-Retry-Recovery/TX-07_app.log

## TX-06 — Connection được giải phóng đúng cách sau mọi kịch bản lỗi (không rò connection/transaction) — **PASS**
- **Nhóm:** 06-Retry-Recovery · **Thời gian:** 11313 ms
- **Mục tiêu:** Sau các kịch bản rollback/timeout/deadlock/recovery, pool không cạn, không còn transaction mở, không có cảnh báo Hikari leak.
- **Điều kiện ban đầu:** Đã chạy các test TX-01..TX-05 và nhóm CC trên cùng instance; leak-detection-threshold=20000ms.
- **Dữ liệu đầu vào:** 60 request tuần tự + 10 song song sau khi chạy các kịch bản lỗi
- **Các bước:** 1) Gửi 60 credit tuần tự và 10 song song. 2) Chờ hoàn tất. 3) Đếm INNODB_TRX của app, kết nối MySQL của app, log "Apparent connection leak".
- **Expected:** Mọi request hoàn tất SUCCEEDED trong thời gian ngắn; INNODB_TRX của app = 0 khi rảnh; số kết nối app <= maximum-pool-size(10); log không có "Apparent connection leak".
- **Actual:** [OK] toàn bộ request hoàn tất (pool không cạn) <br>• [OK] số operation SUCCEEDED = 70 (>= 60; request tuần tự bị 503 có thể không được gửi lại trong test này) <br>• [OK] INNODB_TRX của kết nối app = 0 khi rảnh (không treo transaction) | expected=[0] actual=[0] <br>• [OK] số kết nối app <= 10 <br>• [OK] không có cảnh báo "Apparent connection leak" của HikariCP | expected=[0] actual=[0] <br>• [OK] không có "Connection is not available" (pool không cạn) | expected=[0] actual=[0] <br>• NOTE: Tổng thời gian cho 70 request: 8s <br>• NOTE: Số kết nối MySQL của app hiện tại: 8 (maximum-pool-size=10)
- **Bằng chứng:** Testing-Evidence/06-Retry-Recovery/TX-06_assertions.txt · Testing-Evidence/06-Retry-Recovery/TX-06_sql.txt

## GLOBAL-01 — Đối soát toàn cục DB test sau mọi kịch bản (ledger, số dư, lease, transaction mở) — **PASS**
- **Nhóm:** 05-Concurrency · **Thời gian:** 1850 ms
- **Mục tiêu:** Các bất biến tài chính/ vận hành đúng trên TOÀN BỘ dữ liệu do bộ test tạo (không chỉ từng test).
- **Điều kiện ban đầu:** Đã chạy các nhóm A-E trên cùng DB telecom_credit_it.
- **Dữ liệu đầu vào:** Toàn bộ operation_request / financial_transaction / service_account trong DB test.
- **Các bước:** Chạy các truy vấn đối soát toàn cục; kiểm INNODB_TRX, kết nối app, log HikariCP.
- **Expected:** Không ledger sai số học; mỗi operation CREDIT SUCCEEDED có đúng 1 ledger và ngược lại; số dư account = balance_after cao nhất của ledger (credit-only); operation hoàn tất không còn lease/retry; không transaction mở; không rò connection.
- **Actual:** [OK] không ledger sai số học | expected=[0] actual=[0] <br>• [OK] mọi operation CREDIT SUCCEEDED đều có ledger | expected=[0] actual=[0] <br>• [OK] mọi ledger đều thuộc operation SUCCEEDED (không ledger mồ côi / partial commit) | expected=[0] actual=[0] <br>• [OK] không operation nào có >1 ledger | expected=[0] actual=[0] <br>• [OK] account có ledger: version == số ledger và balance >= balance_after lớn nhất (credit-only) | expected=[0] actual=[0] <br>• [OK] GLOBAL operation đã hoàn tất không còn retry_at/lease_owner/lease_until | expected=[0] actual=[0] <br>• [OK] không còn transaction mở của app | expected=[0] actual=[0] <br>• [OK] kết nối của app <= maximum-pool-size(10) <br>• [OK] không có cảnh báo rò connection của HikariCP (instance hiện tại) | expected=[0] actual=[0] <br>• NOTE: Thống kê operation_request toàn DB test: FAILED/ACCOUNT_NOT_ACTIVE=8, FAILED/ACCOUNT_NOT_FOUND=4, FAILED/CREDIT_REJECTED=52, FAILED/SUBSCRIBER_MISMATCH=44, FAILED/TEST_CLOSED=4225, SUCCEEDED/CREDIT_SUCCESS=3711 <br>• NOTE: Tổng: operations=8044 ledgers=3711 accounts=428 <br>• NOTE: Số dòng ERROR trong log instance hiện tại: 3 (phần lớn là lỗi có chủ đích do test inject; xem log)
- **Bằng chứng:** Testing-Evidence/05-Concurrency/GLOBAL-01_assertions.txt · Testing-Evidence/05-Concurrency/GLOBAL-01_sql.txt

