# Báo cáo lỗi module CREDIT (CREDIT_DEFECT_REPORT)

**Phạm vi:** kiểm thử chức năng/chịu lỗi module CREDIT ngày 29/11/2026, trên MySQL 8.0.46 (InnoDB, READ COMMITTED), JDK 25 (target Java 21), Spring Boot 4.1.1.
**Nguyên tắc:** theo yêu cầu, **không sửa production source**. Mọi mục dưới đây là *đề xuất* để chủ dự án xem xét; trạng thái tất cả: **CHƯA SỬA – chờ xem xét**.
**Số dòng** tham chiếu theo working tree tại thời điểm test (có thay đổi chưa commit ở `MoneyController/MoneyQueue/MoneyQueueWorker/MoneyService/OperationRequestDAO/ClaimAdmissionControl/CreditRecoveryScheduler/SecurityConfig…`).

| ID | Mức độ | Tóm tắt | Test chứng minh |
|---|---|---|---|
| DEF-001 | **Trung bình** | Thiếu/rỗng `X-Caller-Id` trả **HTTP 500** thay vì 400 | CR-11 (FAIL) |
| DEF-002 | Thấp–Trung bình | Vượt trần số dư trả `CREDIT_REJECTED`; mã `BALANCE_LIMIT_EXCEEDED` (đã định nghĩa trong contract) không bao giờ xuất hiện | CR-09B (FAIL) |
| DEF-003 | **Trung bình** | `amountVnd` thập phân (100.5) bị chấp nhận và **âm thầm cắt thành 100** | CR-15 (FAIL) |
| DEF-004 | Trung bình | Account có số dư lưu sẵn > `max-balance` làm operation **treo PROCESSING** (retry 8 lần rồi bỏ), không bao giờ về FAILED | CR-16 (FAIL) |
| DEF-005 | **Cao** (liveness/recovery) | `markExhaustedCredits` của scheduler bị **lock wait timeout (1205) và deadlock (1213)** với worker; làm chậm vòng recovery và tạo nhiễu | TX-07 (FAIL), nhật ký `06-Retry-Recovery/DEF-005_scheduler_lock_conflicts_run1.log` |
| DEF-006 | Thấp | Shutdown không chờ worker; worker tiếp tục lấy operation khi đang tắt, gây lỗi `Communications link failure` và lease thừa | AD-05 (PASS, quan sát trong log) |
| DEF-007 | Trung bình | `received_at` và `eligibility_checked_at` lưu **lệch đúng 7 giờ** (múi giờ JVM UTC+7) | CR-17 (FAIL) |
| OBS-01 | Thấp–TB | Body lỗi là JSON mặc định của Spring, **không có `code`/`requestId`/`Retry-After`**; 409 và hai loại 503 không phân biệt được bằng body | ID-06, AD-01, AD-02 |
| OBS-02 | Trung bình (thiết kế) | `RECOVERY_EXHAUSTED` giữ `status=PROCESSING`; client replay nhận **202 mãi mãi** | RC05, RC-07 |
| OBS-03 | Thấp | Replay của operation đã hoàn tất cũng bị 503 khi Semaphore/backlog đầy | AD-02 |
| OBS-04 | Thấp (tài liệu) | `api-contract.md` ghi UC04 trả 201/200, code chạy 202/200; không có endpoint tra cứu operation (chỉ replay) | — |

Các kết quả **đạt** liên quan tính toàn vẹn tiền (không Lost Update, không cộng hai lần, rollback toàn phần, recovery đúng một lần, fencing, lease…) được trình bày ở `CREDIT_TEST_REPORT.md`. Không phát hiện lỗi làm sai số dư hoặc sổ cái trong các kịch bản đã chạy.

---

## DEF-001 — Thiếu/rỗng `X-Caller-Id` trả HTTP 500

- **File/dòng:** [HeaderIdentityResolver.java:20-22](../src/main/java/com/telecom/security/HeaderIdentityResolver.java#L20-L22) (`throw new IllegalArgumentException("Missing caller id header")`); không có `@RestControllerAdvice` nào ánh xạ `IllegalArgumentException`. Cùng file dòng 27 dùng `ResponseStatusException(BAD_REQUEST)` cho sai định dạng ⇒ hai nhánh không nhất quán.
- **Tái hiện:** `POST /api/v1/accounts/{id}/credits` không có header (hoặc header rỗng/chỉ khoảng trắng) với body hợp lệ.
- **Expected:** HTTP 400 (contract: lỗi validation = 400, `docs/04-design/api-contract.md`). **Actual:** HTTP **500** `Internal Server Error` cho cả ba biến thể. Không tạo `operation_request` (không ảnh hưởng dữ liệu).
- **Bằng chứng:** `03-Credit-Functional/CR-11_http.json`, `CR-11_assertions.txt`, `CR-11_app.log` (stack trace).
- **Tác động:** lỗi của client bị coi là lỗi server (cảnh báo/ retry sai); lộ stack trace trong log mỗi request.
- **Đề xuất:** ném `ResponseStatusException(HttpStatus.BAD_REQUEST, …)` ở dòng 21 (hoặc thêm `@ExceptionHandler(IllegalArgumentException.class)` → 400). Rà các `IllegalArgumentException/IllegalStateException` khác nằm trên đường request (ví dụ `OperationClaimService.java:57`, `:75`) để không biến thành 500.

## DEF-002 — `BALANCE_LIMIT_EXCEEDED` không thể xảy ra

- **File/dòng:** [MoneyCore.java:25-27](../src/main/java/com/telecom/account/service/MoneyCore.java#L25-L27) ném `IllegalArgumentException("Balance limit exceed")`; [MoneyService.java:216-222](../src/main/java/com/telecom/account/service/MoneyService.java#L216-L222) bắt mọi `IllegalArgumentException` (trừ message `"Invalid balance"`) và trả `CREDIT_REJECTED`; nhánh `catch (ArithmeticException)` ở [MoneyService.java:223-230](../src/main/java/com/telecom/account/service/MoneyService.java#L223-L230) là **mã chết** vì `Math.addExact` không thể tràn `long` với giới hạn 10⁸/10⁷.
- **Tái hiện:** account 95.000.000 + 6.000.000 (max-balance = 100.000.000).
- **Expected:** `FAILED` với mã `BALANCE_LIMIT_EXCEEDED` (ma trận lỗi 422 trong `api-contract.md`; tên mã trong nhánh code). **Actual:** `FAILED` / `CREDIT_REJECTED`, message "Balance limit exceed". Hành vi tiền **đúng** (CR-09 PASS: số dư, version, ledger không đổi).
- **Bằng chứng:** `CR-09_assertions.txt` (PASS), `CR-09B_assertions.txt` (FAIL).
- **Đề xuất:** dùng ngoại lệ/kết quả có kiểu (ví dụ `BalanceLimitExceededException`, `AmountLimitExceededException`) thay vì so sánh chuỗi `e.getMessage().equals("Invalid balance")` (dòng 212, dễ vỡ); ánh xạ đúng mã; xoá nhánh `ArithmeticException` hoặc chuyển thành lỗi hệ thống.

## DEF-003 — Số tiền thập phân bị cắt âm thầm

- **File/dòng:** [CreditRequest.java:10](../src/main/java/com/telecom/account/dto/CreditRequest.java#L10) (`Long amountVnd`) cùng cấu hình Jackson mặc định (cho phép ép số thực → số nguyên).
- **Tái hiện:** `{"requestId":"…","subscriberId":"…","amountVnd":100.5}`.
- **Expected:** HTTP 400. **Actual:** HTTP 202; balance tăng **100** (0,5 đồng bị bỏ). Fingerprint tính trên giá trị đã cắt nên `100.5` và `100` được coi là cùng một request.
- **Bằng chứng:** `CR-15_assertions.txt` (Ghi chú: "số tiền thực cộng = 100"), `CR-15_http.json`.
- **Tác động:** API tiền chấp nhận dữ liệu sai đặc tả mà không báo lỗi; khách có thể gửi `100.9` và bị ghi `100`.
- **Đề xuất:** tắt coercion float→int của Jackson cho API này (cấu hình `DeserializationFeature.ACCEPT_FLOAT_AS_INT` / `MapperFeature.ALLOW_COERCION_OF_SCALARS`) hoặc nhận `BigDecimal` kèm `@Digits(integer=…, fraction=0)`. *Chưa kiểm:* chuỗi số như `"100"` có bị ép thành số hay không (chuỗi `"abc"` đã bị từ chối đúng, CR-13).

## DEF-004 — Số dư lưu sẵn vượt trần làm operation treo PROCESSING

- **File/dòng:** [MoneyCore.java:16-18](../src/main/java/com/telecom/account/service/MoneyCore.java#L16-L18) ném `"Invalid balance"`; [MoneyService.java:211-215](../src/main/java/com/telecom/account/service/MoneyService.java#L211-L215) ném lại (`throw e`) ⇒ coi là lỗi hạ tầng, **không** gọi `failCredit`.
- **Tái hiện:** account có `balance_vnd = 100.000.001` (> `max-balance`, dựng bằng SQL), credit 1.000.
- **Expected:** vì số dư sau cộng chắc chắn vượt trần, operation phải về `FAILED` (mã nghiệp vụ). **Actual:** worker ghi `Money worker failed`, operation giữ `PROCESSING`, được retry theo backoff 60/120/240/480/900… tối đa 8 lần (nhiều giờ) rồi thành `RECOVERY_EXHAUSTED` (xem OBS-02); client nhận 202 mãi.
- **Bằng chứng:** `CR-16_assertions.txt`, `CR-16_app.log`. (Test tự đóng operation này thành `FAILED/TEST_CLOSED` để dọn môi trường.)
- **Mức độ:** thấp xác suất (cần dữ liệu đã vi phạm trần, ví dụ hạ `max-balance` sau khi có dữ liệu) nhưng cho thấy "poison operation" không có đường ra.
- **Đề xuất:** trả `FAILED` với mã rõ (`BALANCE_LIMIT_EXCEEDED` hoặc `ACCOUNT_BALANCE_INVALID`); đồng thời cho các lỗi **không thể phục hồi** (dữ liệu sai, parse payload hỏng) một đường kết thúc `FAILED` thay vì để recovery thử lại vô ích.

## DEF-005 — Scheduler `markExhaustedCredits` bị lock timeout và deadlock với worker

- **File/dòng:** [OperationRequestDAO.java:349-380](../src/main/java/com/telecom/operations/repository/OperationRequestDAO.java#L349-L380) (`UPDATE … WHERE status='PROCESSING' AND operation='CREDIT' AND attempt_count>=? AND retry_at<=… ORDER BY retry_at,id LIMIT ?`); gọi **đầu tiên** trong mỗi chu kỳ ở [CreditRecoveryScheduler.java:36-38](../src/main/java/com/telecom/operations/service/CreditRecoveryScheduler.java#L36-L38) (`handleExhaustedCredits`, dòng 64-94), cùng một thread `@Scheduled(fixedDelay=5000)`.
- **Cơ chế (đã tái hiện bằng SQL trực tiếp):** `EXPLAIN` cho thấy `type=range, key=ix_operation_request_recovery, Extra="Using where; Using filesort"`. Với `ORDER BY … LIMIT` + filesort, InnoDB khoá các hàng trong khoảng quét, **kể cả hàng không khớp điều kiện** (ví dụ operation `attempt_count=1`, `retry_at` ở tương lai). Nếu hàng đó đang bị worker giữ `FOR UPDATE` ([OperationRequestDAO.java:104-125](../src/main/java/com/telecom/operations/repository/OperationRequestDAO.java#L104-L125), [:318-347](../src/main/java/com/telecom/operations/repository/OperationRequestDAO.java#L318-L347)) trong Transaction B, câu UPDATE **chờ** tới `innodb_lock_wait_timeout` rồi lỗi 1205.
- **Quan sát trong test (instance, `innodb_lock_wait_timeout = 2s`):**
  - TX-07: giữ `FOR UPDATE` trên một operation không khớp điều kiện → UPDATE của scheduler **bị chặn ≥ 2 s (đo 2,1–3,2 s qua các lần chạy) và lỗi 1205** (cả hai hàng: hàng có `retry_at` tương lai và hàng `attempt_count=0` đã tới hạn).
  - Run #1 (29/11/2026 22:52): scheduler ghi **5 lỗi** `Failed to mark exhausted credits`: **3 lần deadlock (1213)** và 2 lần lock wait timeout (1205) – xem `06-Retry-Recovery/DEF-005_scheduler_lock_conflicts_run1.log`. Trong cả 3 deadlock scheduler là victim. Deadlock này không tái hiện chắc chắn ở mọi lần chạy (lần chạy sau đã thấy lỗi tương tự trong log của từng test).
  - TX-04: bộ đếm 1205 phía MySQL lệch +1 so với 3 lần retry của worker vì scheduler cộng thêm một timeout (test đã trừ nhiễu scheduler bằng cách phân loại lỗi trong log).
- **Tác động:**
  1. Trong lúc có worker bận (đúng lúc cần recovery nhất), mỗi chu kỳ scheduler có thể bị treo tới `innodb_lock_wait_timeout` (**5 s ở profile home, 50 s mặc định MySQL**) trước khi chạy `findRecoverableCredits` ⇒ recovery chậm đi.
  2. Log ERROR giả, khó phân biệt lỗi thật.
  3. Về lý thuyết deadlock có thể chọn nhầm victim là `tryAcquireRecoveyLease` (không được retry, `CreditRecoveryWorker.java:44-67`) hoặc Transaction B (được retry 1213). *Chưa quan sát* trường hợp này.
- **Không** ảnh hưởng tính đúng của số dư/ledger trong các kịch bản đã chạy.
- **Đề xuất (chọn một):** (a) tách thành `SELECT id … (đọc nhất quán, không khoá)` rồi `UPDATE … WHERE id=? AND <điều kiện>` theo khoá chính; (b) dùng `SELECT … FOR UPDATE SKIP LOCKED` (MySQL 8.0) để bỏ qua hàng đang bị worker giữ; (c) đổi thứ tự: `findRecoverableCredits`/offer trước, `markExhausted` sau; (d) đặt `innodb_lock_wait_timeout` thấp riêng cho phiên scheduler.

## DEF-006 — Shutdown không chờ worker, worker tiếp tục lấy operation khi đang tắt

- **File/dòng:** [MoneyQueueWorker.java:75-80](../src/main/java/com/telecom/account/queue/MoneyQueueWorker.java#L75-L80) gọi `shutdownNow()` không `awaitTermination`; vòng lặp [:47-73](../src/main/java/com/telecom/account/queue/MoneyQueueWorker.java#L47-L73) tiếp tục `take()` sau khi một lần xử lý lỗi (cờ interrupt đã bị xoá bởi ngoại lệ).
- **Tái hiện (AD-05):** 4 worker bị chặn ở JDBC, 6 operation đã nhận; gửi Ctrl+C. Tiến trình thoát sau ~1,5–2,4 s, nhưng log cho thấy `HikariPool-1 - Shutdown completed` **trước khi** worker kết thúc, sau đó 4 worker lỗi `Communications link failure` / `Rollback failed, cant safely retry`, rồi **lấy tiếp 2 operation còn trong queue và lease chúng** ⇒ cả 6 operation `attempt_count=1`.
- **Tác động:** không sai tiền (transaction bị rollback phía MySQL; sau restart operation được recovery đúng một lần — AD-05 PASS), nhưng hai operation chưa từng chạy bị giữ lease 60 s nên recovery sau restart chậm hơn; log lỗi gây hiểu nhầm.
- **Đề xuất:** `executorService.awaitTermination(...)` trong `@PreDestroy` (đảm bảo chạy trước khi đóng DataSource, ví dụ dùng `SmartLifecycle`/`@DependsOn`), kiểm `running` trước `take()` và trước `recoveryWorker.recover()`.

## DEF-007 — `received_at`, `eligibility_checked_at` lệch theo múi giờ JVM

- **File/dòng:** [OperationClaimWriter.java:67-83](../src/main/java/com/telecom/operations/service/OperationClaimWriter.java#L67-L83) lấy `UTC_TIMESTAMP(6)` thành `LocalDateTime` (UTC) → [OperationRequestDAO.java:97](../src/main/java/com/telecom/operations/repository/OperationRequestDAO.java#L97) `ps.setTimestamp(8, Timestamp.valueOf(op.getReceivedAt()))`; tương tự [MoneyService.java:247](../src/main/java/com/telecom/account/service/MoneyService.java#L247) (`LocalDateTime.now(ZoneOffset.UTC)`) → [FinancialTransactionDAO.java:61](../src/main/java/com/telecom/account/repository/FinancialTransactionDAO.java#L61). `Timestamp.valueOf(LocalDateTime)` diễn giải giờ theo **múi giờ mặc định của JVM**, trong khi kết nối dùng `connectionTimeZone=UTC` ⇒ giá trị ghi xuống bị trừ đúng độ lệch múi giờ JVM.
- **Tái hiện (CR-17):** JVM chạy UTC+7 (máy Windows này). `completed_at`/`recorded_at` (sinh bởi `UTC_TIMESTAMP(6)` trong SQL) đúng, còn `received_at` và `eligibility_checked_at` **chậm hơn 25.200 s = 7 giờ**.
- **Tác động:** dấu thời gian kiểm toán sai; mọi logic so sánh với giờ UTC (replay window, hết hạn, đối soát theo ngày) sẽ sai nếu dựa vào hai cột này. Che giấu khi chạy trong container UTC.
- **Đề xuất:** dùng `ps.setObject(idx, localDateTime)` (JDBC 4.2) hoặc sinh giờ ngay trong SQL (`UTC_TIMESTAMP(6)`) cho mọi cột `DATETIME(6)`; thêm test chạy với `-Duser.timezone=Asia/Ho_Chi_Minh`. Cách tạm thời: chạy JVM với `-Duser.timezone=UTC`.

---

## Quan sát thiết kế (không phải lỗi tiền)

- **OBS-01 – Định dạng lỗi:** body lỗi là `{"timestamp","status","error","path"}` mặc định của Spring (không có `code`, `requestId`, `Retry-After`); 409 (`IDEMPOTENCY_CONFLICT`) và hai nguyên nhân 503 (Semaphore bận / backlog đầy) **không phân biệt được bằng body**. `api-contract.md` quy định `ErrorResponse(code/status/requestId)` và các mã `TEMPORARILY_UNAVAILABLE`, `ALLOCATION_BACKLOG`. Bằng chứng: `ID-06_http.json`, `AD-01_http.json`, `AD-02_assertions.txt`.
- **OBS-02 – `RECOVERY_EXHAUSTED` không phải trạng thái cuối:** [OperationRequestDAO.java:354-371](../src/main/java/com/telecom/operations/repository/OperationRequestDAO.java#L354-L371) chỉ ghi `result_code='RECOVERY_EXHAUSTED'`, `status` vẫn `PROCESSING`; `ck_operation_request_status` chỉ cho phép `PROCESSING/SUCCEEDED/FAILED`. Client replay nhận 202 vô hạn (RC-07 ghi nhận). Cần quyết định nghiệp vụ: chuyển `FAILED` + cảnh báo vận hành, hay thêm trạng thái.
- **OBS-03 – Backpressure áp dụng cả cho replay:** [MoneyService.java:92-109](../src/main/java/com/telecom/account/service/MoneyService.java#L92-L109) kiểm Semaphore và backlog **trước** khi tra khoá idempotency; replay của operation đã `SUCCEEDED` cũng nhận 503 khi backlog = 1000 (AD-02). Có thể chấp nhận (client gửi lại), nhưng làm cho việc "tra kết quả bằng replay" kém tin cậy lúc quá tải.
- **OBS-04 – Tài liệu:** `api-contract.md` (UC04: 201/200) khác code (202/200); không có endpoint `GET` tra cứu operation nên client phải replay đúng payload để biết kết quả.

## Lưu ý về phương pháp (để đánh giá đúng các lỗi trên)

- Tham số hạ tầng trong code đều **hằng số cứng** (Semaphore 4, queue 500, backlog 1000, 4 worker, lease 60 s, backoff 60/120/240/480/900 s, tối đa 8 lần, scheduler 5 s) nên không đổi được nếu không sửa production; bộ test **mô phỏng** thời gian trôi bằng SQL (đặt `lease_until/retry_at` về quá khứ) và dựng backlog bằng SQL — luôn ghi chú trong từng test.
- Instance test dùng `innodb_lock_wait_timeout = 2 s` (dev: 5 s, MySQL mặc định: 50 s): các thời gian chặn của DEF-005 sẽ **dài hơn** ở cấu hình thật.

