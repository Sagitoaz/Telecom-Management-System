# Báo cáo kiểm thử tự động module CREDIT

**Ngày chạy:** 29/11/2026 (run `20261129231230`) · **Thời gian:** 438 giây · **Một lệnh:** `pwsh -File scripts/testing/run-credit-integration-tests.ps1`
**Mã nguồn được kiểm:** HEAD `9767821` + thay đổi chưa commit trong working tree (hash cây `src/main` = `D2303782C9289318`; bản sao dùng để build **trùng 100%** working tree tại thời điểm chạy). **Không sửa production source.**
**Môi trường:** Windows 11, JDK 25 (target Java 21), Spring Boot 4.1.1, MySQL 8.0.46 InnoDB READ COMMITTED (container `telecom-management-system-mysql-1`), HikariCP 7, JDBC thủ công.

> Báo cáo này do con người đọc; chi tiết đủ 10 trường của từng Test Case (ID, mục tiêu, điều kiện đầu, dữ liệu vào, các bước, Expected, Actual, trạng thái, thời gian, đường dẫn bằng chứng) nằm ở [CREDIT_TEST_DETAILS.md](CREDIT_TEST_DETAILS.md) và [CREDIT_TEST_RESULTS.csv](CREDIT_TEST_RESULTS.csv). Lỗi: [CREDIT_DEFECT_REPORT.md](CREDIT_DEFECT_REPORT.md). Hướng dẫn chụp ảnh: [SCREENSHOT_GUIDE.md](SCREENSHOT_GUIDE.md).

## 1. Kết quả tổng hợp

| Chỉ số | Số lượng |
|---|---|
| **Tổng số Test Case** | **53** |
| PASS | **47** |
| FAIL | **6** (CR-09B, CR-11, CR-15, CR-16, CR-17, TX-07 — đều là lỗi/ lệch đặc tả của hệ thống, xem mục 4) |
| BLOCKED | 0 |
| SKIPPED | 0 |

| Nhóm bằng chứng | Số test | FAIL |
|---|---|---|
| 03-Credit-Functional (validation, nghiệp vụ Transaction B) | 17 | 5 |
| 04-Idempotency | 5 | 0 |
| 05-Concurrency | 5 | 0 |
| 06-Retry-Recovery (rollback, 1205/1213, recovery, lease/fencing) | 16 | 1 |
| 07-Backpressure (Semaphore, Queue, 503, shutdown) | 10 | 0 |

53 test gồm **12 JUnit integration test** (white-box, MySQL thật, không mock: `MoneyQueueIT`, `CreditLeaseIT`) và **41 kịch bản black-box** qua HTTP + SQL. Các test đã làm thủ công trước đó (CR-01, ID-01…ID-03, UT-01, ENV) **không bị chạy lại hay ghi đè**.

**Điểm quan trọng nhất:** trong mọi kịch bản đã chạy **không có trường hợp nào số dư/sổ cái sai** — không Lost Update, không cộng hai lần, không partial commit, `balance_after = balance_before + amount_vnd`, chuỗi ledger liền mạch, `version` tăng đúng số lần thành công, mỗi operation đúng một ledger (đối soát từng test và toàn cục `GLOBAL-01` trên 8.044 operation / 3.711 ledger / 428 account). Sáu test FAIL là các lỗi về mã trạng thái HTTP, mã lỗi nghiệp vụ, kiểm tra đầu vào, dấu thời gian và vòng recovery — **không** phải sai tiền.

## 2. Danh sách Test Case

| Test Case | Nhóm | Mục tiêu / tiêu đề | Kết quả | ms |
|---|---|---|---|---|
| CR-02 | Functional | amountVnd = 0 bị từ chối bởi Bean Validation | PASS | 1464 |
| CR-03 | Functional | amountVnd âm bị từ chối bởi Bean Validation | PASS | 851 |
| CR-04 | Functional | amountVnd vượt max-credit-amount (10.000.000) => FAILED trong Transaction B | PASS | 1491 |
| CR-05 | Functional | Biên: amountVnd = max-credit-amount (10.000.000) được chấp nhận | PASS | 1833 |
| CR-06 | Functional | Account không tồn tại => FAILED/ACCOUNT_NOT_FOUND | PASS | 823 |
| CR-07 | Functional | Subscriber không khớp Account => FAILED/SUBSCRIBER_MISMATCH | PASS | 1954 |
| CR-08 | Functional | Account không ACTIVE (EXPIRED) => FAILED/ACCOUNT_NOT_ACTIVE | PASS | 1118 |
| CR-09 | Functional | Số dư sau khi cộng vượt max-balance (100.000.000) => FAILED, không đổi tiền | PASS | 1313 |
| CR-09B | Functional | Mã lỗi khi vượt trần số dư phải là BALANCE_LIMIT_EXCEEDED (theo api-contract) | **FAIL** | 866 |
| CR-10 | Functional | Biên: số dư sau cộng = max-balance (100.000.000) được chấp nhận | PASS | 1659 |
| CR-11 | Functional | Thiếu / rỗng X-Caller-Id phải trả HTTP 400 | **FAIL** | 716 |
| CR-12 | Functional | X-Caller-Id sai định dạng bị từ chối HTTP 400 | PASS | 693 |
| CR-13 | Functional | Request body không hợp lệ bị từ chối trước Transaction A | PASS | 683 |
| CR-14 | Functional | accountId trên đường dẫn không phải UUID => HTTP 400 | PASS | 175 |
| CR-15 | Functional | amountVnd thập phân (100.5) không được âm thầm cắt thành 100 | **FAIL** | 4569 |
| CR-16 | Functional | Số dư lưu sẵn đã vượt max-balance => operation phải kết thúc FAILED, không treo PROCESSING | **FAIL** | 13655 |
| CR-17 | Functional | Mốc thời gian received_at / eligibility_checked_at được lưu đúng UTC (không lệch theo múi giờ JVM) | **FAIL** | 960 |
| ID-04 | Idempotency | Replay operation đã FAILED trả lại đúng kết quả cũ | PASS | 1610 |
| ID-05 | Idempotency | Cùng requestId nhưng khác caller là hai operation độc lập | PASS | 2274 |
| ID-06 | Idempotency | Cùng requestId, khác accountId trên đường dẫn => 409 IDEMPOTENCY_CONFLICT | PASS | 2371 |
| ID-07 | Idempotency | Cùng requestId, khác subscriberId hoặc amount => 409; khác amount khi đang PROCESSING cũng 409 | PASS | 2110 |
| ID-08 | Idempotency | Thứ tự khóa JSON/khoảng trắng/UUID hoa-thường không tạo operation mới | PASS | 1636 |
| CC-01 | Concurrency | 40 request requestId khác nhau cộng tiền đồng thời trên CÙNG một account | PASS | 7553 |
| CC-02 | Concurrency | 50 giao dịch đồng thời trên 10 account khác nhau (5 giao dịch/account) | PASS | 17281 |
| CC-03 | Concurrency | Request trùng khi operation đang PROCESSING: không tạo thêm, không cộng hai lần, 202 != SUCCEEDED | PASS | 3163 |
| CC-04 | Concurrency | Thành công và thất bại nghiệp vụ trộn lẫn đồng thời trên cùng account | PASS | 7076 |
| GLOBAL-01 | Concurrency | Đối soát toàn cục DB test sau mọi kịch bản (ledger, số dư, lease, transaction mở) | PASS | 1850 |
| RC-01 | Retry/Recovery | Crash (kill -9) sau Transaction A / trước hoàn tất B: restart tự recovery, mỗi operation đúng MỘT lần | PASS | 66968 |
| RC-07 | Retry/Recovery | Operation hết ngân sách recovery bị scheduler thật đánh dấu RECOVERY_EXHAUSTED và dọn lease/retry | PASS | 6789 |
| RC-08 | Retry/Recovery | Operation đã Claim nhưng không nằm trong queue RAM được scheduler nhặt và xử lý đúng một lần | PASS | 5764 |
| RC03 | Retry/Recovery | Hai Worker không cùng giành được một lease còn hiệu lực (40 vòng, 2 thread/2 connection) | PASS | 21282 |
| RC03b | Retry/Recovery | Lease hết hạn thì Worker khác giành được (fence tăng), lease còn hạn thì không | PASS | 583 |
| RC04a | Retry/Recovery | Fencing: Worker cũ (khác owner, fence cũ) không được cập nhật tiền | PASS | 1075 |
| RC04b | Retry/Recovery | Fencing: cùng workerId nhưng fence cũ cũng bị từ chối | PASS | 927 |
| RC04c | Retry/Recovery | Fencing: Worker có lease đã hết hạn (chưa ai giành lại) không được ghi tiền | PASS | 634 |
| RC05 | Retry/Recovery | attempt_count, Exponential Backoff (60/120/240/480/900s), ngân sách 8 lần và RECOVERY_EXHAUSTED | PASS | 2145 |
| TX-01 | Retry/Recovery | Rollback toàn bộ Transaction B khi lỗi tại: INSERT financial_transaction (sau khi UPDATE balance) | PASS | 6058 |
| TX-02 | Retry/Recovery | Rollback toàn bộ Transaction B khi lỗi tại: UPDATE operation_request -> SUCCEEDED (sau UPDATE balance + INSERT ledger) | PASS | 10171 |
| TX-03 | Retry/Recovery | Row Lock Timeout (1205) lần 1 => retry nội bộ thành công (không cần recovery) | PASS | 5805 |
| TX-04 | Retry/Recovery | 1205 trên cả 3 lần retry nội bộ => operation giữ PROCESSING, không partial commit, recovery hoàn tất sau | PASS | 15545 |
| TX-05 | Retry/Recovery | Deadlock có kiểm soát (1213) => retry nội bộ thành công | PASS | 2343 |
| TX-06 | Retry/Recovery | Connection được giải phóng đúng cách sau mọi kịch bản lỗi (không rò connection/transaction) | PASS | 11313 |
| TX-07 | Retry/Recovery | Scheduler (markExhaustedCredits) không được bị chặn bởi một operation đang bị worker giữ row lock | **FAIL** | 17016 |
| AD-01 | Backpressure | Semaphore giới hạn đúng 4 Claim đồng thời; request thứ 5 trở đi nhận HTTP 503 ngay | PASS | 6772 |
| AD-02 | Backpressure | Backpressure: backlog PROCESSING >= 1000 => HTTP 503; không mất operation đã nhận; nhận lại khi backlog giảm | PASS | 4143 |
| AD-03 | Backpressure | 700 operation khi toàn bộ worker bị chặn (queue RAM 500 bị vượt): không mất operation, xử lý đúng một lần sau khi nhả | PASS | 109082 |
| AD-05 | Backpressure | Shutdown graceful (Ctrl+C) khi worker đang bận, restart: Worker Pool dừng/khởi động đúng, operation đang xử lý được recovery đúng một lần | PASS | 26767 |
| AD06 | Backpressure | MoneyQueue có dung lượng giới hạn 500 và từ chối phần tử thứ 501 | PASS | 6 |
| AD06b | Backpressure | Queue đầy: sau khi có chỗ trống, operation từng bị từ chối được nhận lại (FIFO) | PASS | 4 |
| AD07 | Backpressure | Chống enqueue trùng: cùng operationId chỉ vào queue một lần (kể cả khi đang xử lý) | PASS | 5 |
| AD07b | Backpressure | Chống enqueue trùng dưới đồng thời: 64 thread cùng offer một operationId | PASS | 43 |
| AD09 | Backpressure | ClaimAdmissionControl (Semaphore) cấp đúng 4 permit, permit thứ 5 bị từ chối ngay | PASS | 3 |
| AD09b | Backpressure | Semaphore không bao giờ có quá 4 holder đồng thời (64 thread x 200 vòng) và không rò permit | PASS | 62 |

## 3. Những gì đã được chứng minh (theo yêu cầu A–E)

**A. Validation và Business Logic.** Lỗi validation (amount 0/âm, body/UUID/requestId sai, `X-Caller-Id` sai định dạng) bị chặn **trước Transaction A**: HTTP 400/415 và **không** tạo `operation_request`. Lỗi nghiệp vụ (vượt `max-credit-amount`, account không tồn tại, sai subscriber, account `EXPIRED`, vượt `max-balance`) đi qua Claim (HTTP 202) và kết thúc `FAILED` trong Transaction B với số dư/version/ledger không đổi; replay của operation `FAILED` trả 200 cùng `correlationId`. Biên 10.000.000 và 100.000.000 là inclusive. Lệch ở 5 chỗ: DEF-001, 002, 003, 004, 007.

**B. Concurrency.** 40 request khác `requestId` trên cùng account, 50 giao dịch trên 10 account, request trùng khi đang `PROCESSING` (20 request → 1 operation, `202` chưa phải `SUCCEEDED`, tiền chỉ đổi sau khi nhả lock), và trộn thành công/thất bại: tất cả đối soát đúng. HTTP 503 do Semaphore được ghi nhận riêng (CC-01: 53 lần 503 rồi gửi lại **đúng requestId/payload cũ**, AD-03: 2.068 lần) và không làm mất/nhân đôi giao dịch.

**C. Transaction/Timeout/Retry.** Rollback toàn phần khi lỗi tại `INSERT financial_transaction` và tại `UPDATE operation_request` (TX-01/02; trigger test ép lỗi, `SQLSTATE 45000` **không** bị retry). Lock timeout 1205 với connection MySQL độc lập: retry nội bộ thành công (TX-03: counter 1205 = 1, `attempt_count=1`, hoàn tất sau 3,8 s); 3 lần 1205 liên tiếp (TX-04: counter = 3 = `maxAttempts`) → operation giữ `PROCESSING`, không partial commit, recovery hoàn tất sau. **Deadlock 1213 thật** (TX-05: ứng dụng là victim, `LATEST DETECTED DEADLOCK` được lưu) → retry nội bộ thành công. Phân biệt rõ *tạo được lỗi MySQL* (counter `performance_schema`) và *logic retry của ứng dụng chạy* (`attempt_count`/`fence` không đổi, thời gian > timeout). Không connection/transaction mồ côi (TX-06, GLOBAL-01: `INNODB_TRX = 0`, không có cảnh báo Hikari leak).

**D. Recovery.** RC-01 là kịch bản chính, **thời gian thật**: 6 operation, 4 worker bị chặn → `kill -9` instance → restart; không partial commit; 2 operation chưa lease (chỉ nằm trong queue RAM đã mất) được nhặt ngay, 4 operation đã lease xong sau khi lease thật hết hạn (46 s sau khi app khởi động lại); cả 6 `SUCCEEDED` **đúng một lần** (ledger = 6, tổng = 2.100), replay trả 200 cùng `correlationId`. JUnit: hai worker không bao giờ cùng giành một lease còn hạn (40 vòng, 0 vòng sai); lease hết hạn thì worker khác giành được (`fence` tăng); worker `fence` cũ — kể cả cùng `workerId` hoặc lease đã hết hạn — bị `IllegalStateException("Worker has lost execution right")` và **không đổi tiền**; `attempt_count` và backoff đúng 60/120/240/480/900/900/900/900 s; hết 8 lần → `RECOVERY_EXHAUSTED` (scheduler thật dọn `retry_at/lease_owner/lease_until`, `fence+1`). Operation hoàn tất luôn sạch `retry_at/lease_owner/lease_until` (kiểm trong mọi test và toàn cục).

**E. Admission Control và BlockingQueue.** Semaphore = đúng 4 (AD-01: 12 request đồng thời → 8 nhận 503 ngay, đúng 4 kẹt; JUnit: tối đa 4 holder đồng thời dưới 64 thread). Queue giới hạn 500, request thứ 501 bị từ chối, nhận lại khi có chỗ; chống enqueue trùng kể cả đồng thời và khi đang xử lý. Pool worker = đúng 4 (4 truy vấn chờ lock dù có 6–700 operation). Backpressure: 503 khi backlog = 1000, nhận lại khi 999 (gửi lại cùng `requestId` chỉ ghi sổ đúng một lần). AD-03: **700 operation vượt dung lượng queue RAM** khi toàn bộ worker bị chặn → không mất operation nào, 700 `SUCCEEDED`, tổng 7.000. Worker tiếp tục hoạt động sau khi một operation lỗi (TX-01/02). Graceful shutdown + restart: AD-05 (tiến trình thoát sau 1,3 s, instance mới có đủ 4 worker, 6 operation hoàn tất đúng một lần) — kèm DEF-006.

## 4. Lỗi phát hiện (tóm tắt — chi tiết, file/dòng, đề xuất sửa ở CREDIT_DEFECT_REPORT.md)

| ID | Mức | Tóm tắt |
|---|---|---|
| DEF-005 | **Cao** (recovery) | Scheduler `markExhaustedCredits` bị lock timeout (1205) và **deadlock (1213)** với worker; `UPDATE … ORDER BY … LIMIT` (filesort) khoá cả hàng không khớp điều kiện. Làm chậm vòng recovery tới `innodb_lock_wait_timeout` mỗi chu kỳ khi có worker bận. |
| DEF-001 | Trung bình | Thiếu/rỗng `X-Caller-Id` → HTTP **500** (kỳ vọng 400). |
| DEF-003 | Trung bình | `amountVnd=100.5` được nhận và cộng **100** (cắt âm thầm). |
| DEF-007 | Trung bình | `received_at`, `eligibility_checked_at` lệch **đúng 7 giờ** (JVM UTC+7 + `Timestamp.valueOf`). |
| DEF-004 | Trung bình | Số dư lưu sẵn > `max-balance` → operation treo `PROCESSING` thay vì `FAILED`. |
| DEF-002 | Thấp–TB | `BALANCE_LIMIT_EXCEEDED` không bao giờ được trả (luôn `CREDIT_REJECTED`). |
| DEF-006 | Thấp | Shutdown không chờ worker; worker lease thêm operation khi tắt. |
| OBS-01…04 | — | Body lỗi thiếu `code`; `RECOVERY_EXHAUSTED` vẫn `PROCESSING` (client nhận 202 mãi); replay bị 503 khi quá tải; lệch tài liệu 201 vs 202. |

## 5. Bằng chứng đã lưu

- Mỗi test: `Testing-Evidence/<nhóm>/<TestId>_assertions.txt` (từng assertion PASS/FAIL), `_http.json` (request/response), `_sql.txt` (truy vấn + kết quả, snapshot số dư/version trước–sau), `_app.log` (log Spring Boot liên quan; `_app_restarted.log` nếu test restart instance); JUnit: `<Id>_junit.txt` + `JUNIT_<Class>.xml`.
- Log toàn bộ instance: `Testing-Evidence/_logs/app-20261129231230-*.log` (run cuối) và `…225230-*.log` (run #1, chứa các deadlock của scheduler); `junit-maven-*.log`.
- Tổng hợp: `CREDIT_TEST_RESULTS.csv`, `CREDIT_TEST_DETAILS.md`, `_results.json`; `_logs/CREDIT_TEST_RESULTS_run1_20261129225230.csv` (run #1, 52 test trước khi thêm CR-17 và sửa accounting 1205/1213 của script).
- Thống kê HTTP: ghi trong phần Ghi chú của CC-01/CC-02/CC-03/CC-04/AD-03 (số phản hồi 202, số lần 503 gửi lại) và `_http.json` (mục "tóm tắt từng request").
- Không có ảnh chụp màn hình nào được tạo; ảnh cần chụp ghi ở `SCREENSHOT_GUIDE.md`.
- Đã kiểm: **không** có mật khẩu/token trong bằng chứng, script, tài liệu.

## 6. Tham số đã thay đổi / môi trường kiểm thử

| Hạng mục | Giá trị test | Ghi chú |
|---|---|---|
| Database | `telecom_credit_it` (cùng container MySQL, port 3307) | `telecom_dev` và ứng dụng dev (port 8080, IntelliJ) **không bị động chạm**: số dòng `telecom_dev` giữ nguyên (operation_request=2, financial_transaction=2) |
| Instance ứng dụng | `java -jar` từ bản sao `%TEMP%\telecom-credit-it\ws`, cổng **18080**, profile `home` | `target/` của repo không bị ghi |
| `innodb_lock_wait_timeout` | **2 s** (qua `spring.datasource.hikari.connection-init-sql`) | dev: 5 s; MySQL mặc định: 50 s. Giúp test 1205 nhanh; làm DEF-005 nhẹ hơn thực tế |
| `leak-detection-threshold` | 20.000 ms | để phát hiện rò connection |
| Hằng số trong code (không đổi được) | Semaphore 4; queue 500; backlog 1000; 4 worker; retry nội bộ 3 lần (100·n ms); lease 60 s; backoff 60/120/240/480/900 s; tối đa 8 lần; scheduler 5 s; batch 50 | đọc từ source; test **mô phỏng** thời gian/backlog bằng SQL thay vì sửa code |
| Quyền DB | `GRANT ALL ON telecom_credit_it.*` cho user `telecom` | đã hoàn tác quyền `PROCESS` toàn cục cấp nhầm lúc đầu; chẩn đoán dùng `root` |

**Kỹ thuật gây lỗi:** `SELECT … FOR UPDATE` bằng session MySQL độc lập (row lock); `LOCK TABLES … WRITE` (chặn worker/claim mà không phát sinh timeout); trigger `SIGNAL SQLSTATE '45000'` (chỉ trong DB test, đã gỡ sau mỗi test — kiểm: 0 trigger còn lại); `kill -9` đúng PID instance test; Ctrl+C (CTRL_C_EVENT) tới đúng PID; seed 1.000 operation `PROCESSING` giả (caller `bp-seed-…`) rồi đóng thành `FAILED/TEST_CLOSED` sau test.
**Mô phỏng thời gian (SQL, luôn ghi chú trong test liên quan):** TX-01, TX-02, TX-04, AD-05, JUnit RC03b/RC04/RC05, và nhánh dự phòng của CC-03. **Thời gian thật:** TX-03, TX-04 (timeout), RC-01 (recovery sau 60 s lease), AD-01…AD-03.

## 7. Hạn chế của phương pháp

1. **Một instance duy nhất**; tranh chấp lease giữa hai worker được chứng minh bằng JUnit (hai connection, hai thread), chưa chạy hai tiến trình ứng dụng thật.
2. Backoff 60→900 s và lease 60 s thật chỉ chờ trọn vẹn ở RC-01; các lần backoff còn lại kiểm bằng SQL mô phỏng thời gian.
3. **Không quan sát trực tiếp độ đầy của queue RAM** (không có endpoint/metric); dung lượng 500 và chống trùng được chứng minh bằng JUnit trên `MoneyQueue`, còn "không mất operation khi vượt dung lượng" bằng AD-03 (700 > 504) ở mức hành vi.
4. Deadlock TX-05 phụ thuộc cách InnoDB chọn victim; test làm session độc lập "nặng hơn" (UPDATE 40 dòng) để ứng dụng là victim, và đánh dấu `BLOCKED` nếu victim là session test (tất cả các lần chạy đều đạt).
5. Đếm lỗi 1205/1213 dùng `performance_schema` toàn server nên phải loại **nhiễu của scheduler** (DEF-005) bằng cách phân loại log; nếu tiến trình khác dùng chung MySQL, số liệu sẽ lệch.
6. Client test là .NET `HttpClient` (không gửi được header non-ASCII; chưa thử `X-Caller-Id` Unicode); không thử `"amountVnd":"100"` (chuỗi số).
7. Chạy trên JDK 25 (target 21), Windows, JVM UTC+7 — DEF-007 phụ thuộc múi giờ; chưa chạy lại với `-Duser.timezone=UTC`.
8. Chưa thử: MySQL bị dừng/khởi động lại giữa chừng, đầy pool HikariCP, tải thật (theo yêu cầu: không benchmark).
9. Dữ liệu test giữ lại trong `telecom_credit_it` (≈ 6.000 operation, trong đó nhiều dòng `FAILED/TEST_CLOSED` là seed/dọn dẹp); không xoá để tiện đối chiếu.

## 8. Những việc người dùng cần tự thực hiện

1. Chụp ảnh theo `SCREENSHOT_GUIDE.md` (bộ test không tạo ảnh).
2. Xem xét danh sách lỗi và quyết định sửa; sau khi sửa chạy lại **đúng một lệnh** để so sánh (script idempotent: dùng DB test riêng và `requestId` gắn `runId`).
3. Kiểm thử hiệu năng/TPS/500.000 bản ghi (đã loại khỏi phạm vi theo yêu cầu).
4. Chạy lại với JVM UTC (DEF-007), hai instance ứng dụng đồng thời, và kịch bản MySQL restart giữa chừng nếu muốn mở rộng.

**Cách chạy lại:** cần Docker đang chạy container MySQL healthy, file `.env`, cổng 18080 trống. `pwsh -File scripts/testing/run-credit-integration-tests.ps1` (≈ 8 phút; tuỳ chọn `-Groups A,B,C,D,E,Z,JUNIT`, `-SkipBuild`). Lưu ý chạy một phần sẽ ghi đè `CREDIT_TEST_RESULTS.csv` chỉ với phần đã chạy. Mã thoát: 0 = tất cả PASS, 1 = có FAIL/BLOCKED, 2 = lỗi hạ tầng.

## 9. Đánh giá mức độ sẵn sàng trước Performance Test

**Kết luận: SẴN SÀNG CÓ ĐIỀU KIỆN.**

- *Toàn vẹn tiền: đạt* trong phạm vi đã kiểm (rollback, idempotency, đồng thời, lost update, double credit, crash/restart, fencing, lease, backpressure không mất operation). Không có lỗi nào làm sai số dư hay sổ cái.
- *Nên sửa trước khi đo tải:*
  1. **DEF-005** — dưới tải (nhiều operation `PROCESSING` bị worker khoá), scheduler sẽ bị chặn tới `innodb_lock_wait_timeout` mỗi chu kỳ và sinh deadlock/ERROR log, làm sai lệch độ trễ recovery và gây nhiễu số liệu đo.
  2. **DEF-007** — dấu thời gian sai 7 giờ làm hỏng mọi đối soát theo thời gian trong báo cáo hiệu năng.
  3. **DEF-003** và **DEF-001** — sửa đơn giản, tránh sai lệch dữ liệu đầu vào và tránh tính 5xx giả vào tỷ lệ lỗi khi đo.
- *Có thể làm sau hoặc song song:* DEF-002, DEF-004, DEF-006, OBS-01…04.
- Trước khi tuyên bố đạt bất kỳ chỉ tiêu TPS nào cần chạy bộ đo tải riêng của bạn; báo cáo này **không** nói gì về hiệu năng.


