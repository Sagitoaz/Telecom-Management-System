# Telecom Management System

Backend quản lý thuê bao viễn thông (Java 21, Spring Boot, MySQL). Đề bài gốc: [docs/requirement.md](docs/requirement.md).

Hiện đã triển khai và kiểm thử xong **nghiệp vụ CREDIT (cộng tiền vào tài khoản thuê bao)**. Các nghiệp vụ còn lại (đấu nối thuê bao, đăng ký/hủy gói, trừ tiền, hai job định kỳ) đã có thiết kế trong `docs/` nhưng **chưa có mã nguồn chạy được**.

## Mục lục

- [Tình trạng hiện tại](#tình-trạng-hiện-tại)
- [Công nghệ](#công-nghệ)
- [Kiến trúc CREDIT](#kiến-trúc-credit)
- [Chạy ứng dụng](#chạy-ứng-dụng)
- [API CREDIT](#api-credit)
- [Kiểm thử](#kiểm-thử)
- [Kết quả đã đo](#kết-quả-đã-đo)
- [Cấu trúc thư mục](#cấu-trúc-thư-mục)
- [Tài liệu](#tài-liệu)

## Tình trạng hiện tại

| Hạng mục | Trạng thái |
| --- | --- |
| API cộng tiền `POST /api/v1/accounts/{accountId}/credits` | Chạy được, có migration Flyway `V1` |
| Idempotency, Transaction A/B, lease/fencing, recovery, backpressure | Đã cài đặt và có bằng chứng kiểm thử |
| Kiểm thử tự động CREDIT | 53 test case: **47 PASS, 6 FAIL**, 0 BLOCKED |
| Completed TPS của CREDIT (baseline, 1 hot account, 1 instance) | Khoảng 7–8 TPS, **chưa đạt** mức 30 TPS của đề bài |
| Xác thực JWT | **Chưa có.** Danh tính lấy từ header `X-Caller-Id` (xem [ADR-002](docs/ADR-002-optional-jwt-security.md)) |
| Trừ tiền, đăng ký/hủy gói, đấu nối, hai job định kỳ | Chưa cài đặt |

6 test FAIL là sai khác mã lỗi/trạng thái/hành vi so với đặc tả, **không có trường hợp nào sai số dư hay sổ cái** (đối soát toàn cục đạt). Chi tiết: [CREDIT_DEFECT_REPORT.md](Testing-Evidence/CREDIT_DEFECT_REPORT.md).

> Tiến độ theo Phase/checkpoint do [docs/ROADMAP.md](docs/ROADMAP.md) quản lý. README này mô tả trạng thái thực tế của mã nguồn và bằng chứng kiểm thử, không thay thế ROADMAP.

## Công nghệ

Java 21 · Spring Boot 4.1.1 · JDBC thủ công (không JPA/JdbcTemplate/`@Transactional` trên đường tiền, xem [ADR-001](docs/ADR-001-raw-jdbc-manual-transactions.md)) · HikariCP · MySQL 8.0.46 InnoDB `READ COMMITTED` · Flyway · Docker Compose (chỉ MySQL) · Maven · JUnit 5 · Postman (đo tải).

## Kiến trúc CREDIT

Một ứng dụng Spring Boot phân tầng. Spring chỉ xử lý HTTP; phần xử lý tiền chạy bằng JDBC, queue và worker tự viết.

```mermaid
flowchart LR
    C[Client] --> MC[MoneyController]
    MC --> MS[MoneyService]
    MS --> AC["ClaimAdmissionControl<br/>Semaphore(4), backlog < 1000"]
    AC --> TA["Transaction A<br/>INSERT operation_request"]
    TA -->|"202 PROCESSING"| C
    TA --> Q["MoneyQueue (500)"]
    Q --> W["MoneyQueueWorker<br/>4 thread"]
    W --> TB["Transaction B<br/>khóa hàng, cập nhật số dư,<br/>INSERT financial_transaction"]
    S["CreditRecoveryScheduler<br/>mỗi 5 giây"] --> Q
    TB --> DB[(MySQL)]
    TA --> DB
```

- **Transaction A (ngắn):** ghi `operation_request` trạng thái `PROCESSING` rồi commit; trả `202`.
- **Transaction B (worker):** khóa `operation_request` rồi `service_account` (`FOR UPDATE`), kiểm tra nghiệp vụ, cập nhật số dư theo `version`, ghi sổ cái `financial_transaction`, hoàn tất operation, commit.
- **Idempotency:** khóa `UNIQUE(caller_id, operation, request_id)` cùng fingerprint SHA-256 của payload chuẩn hóa. Cùng khóa và cùng nội dung thì trả lại kết quả cũ; cùng khóa nhưng khác nội dung thì `409 IDEMPOTENCY_CONFLICT`.
- **Chịu lỗi:** lỗi MySQL 1205/1213 được retry tối đa 3 lần; operation bỏ sót được scheduler nạp lại, worker giành lease (60 giây) kèm fence token, backoff lũy thừa 60→900 giây, tối đa 8 lần.
- **Backpressure:** hết permit Semaphore hoặc backlog đạt 1.000 thì trả `503` trước khi tạo operation.

> **`202` chỉ nghĩa là "đã nhận" (`PROCESSING`), chưa phải giao dịch đã hoàn tất.** Kết quả cuối (`SUCCEEDED`/`FAILED`) lấy bằng cách gửi lại cùng `requestId` và payload.

Sơ đồ UML, ERD, sequence và activity đầy đủ nằm trong [reports/CREDIT_Project_Report.pptx](reports/CREDIT_Project_Report.pptx).

## Chạy ứng dụng

**Yêu cầu:** JDK 21 trở lên, Maven, Docker Desktop.

1. Tạo file cấu hình và tự điền mật khẩu local (file `.env` đã được Git bỏ qua):

   ```bash
   cp .env.example .env
   # điền MYSQL_ROOT_PASSWORD và DB_PASSWORD
   ```

2. Khởi động MySQL (cổng máy chủ **3307**, ánh xạ tới 3306 trong container):

   ```bash
   docker compose up -d mysql
   docker compose ps        # chờ trạng thái healthy
   ```

3. Chạy backend với profile `home`:

   ```bash
   mvn spring-boot:run -Dspring-boot.run.profiles=home
   ```

   Hoặc đóng gói rồi chạy JAR: `mvn package` → `java -jar target/telecom-management-system-1.0-SNAPSHOT.jar --spring.profiles.active=home`.

4. Kiểm tra: `GET http://localhost:8080/actuator/health`.

### Lưu ý cấu hình

- Compose ánh xạ MySQL ra cổng **3307**, đúng với URL mặc định trong [application-home.yaml](src/main/resources/application-home.yaml). Dòng `DB_JDBC_URL` mẫu trong `.env.example` đang trỏ cổng 3306; nếu giữ dòng đó trong `.env`, hãy sửa thành 3307 hoặc xóa đi.
- [application.yaml](src/main/resources/application.yaml) nạp thêm `./.env` qua `spring.config.import`, nên `DB_USERNAME`/`DB_PASSWORD` trong `.env` được Spring đọc khi chạy từ thư mục gốc repo.
- Schema do Flyway tạo từ [db/migration](src/main/resources/db/migration) khi ứng dụng khởi động; Hibernate chỉ `validate`.
- Hạn mức cấu hình trong `application.yaml`: `telecom.money.max-balance = 100.000.000`, `telecom.money.max-credit-amount = 10.000.000` (VND).
- Ngưỡng Semaphore, kích thước queue, số worker, chu kỳ scheduler đang là **hằng số trong mã nguồn**, chưa đưa ra cấu hình.

## API CREDIT

`POST /api/v1/accounts/{accountId}/credits`

Header bắt buộc: `X-Caller-Id`. Body:

```json
{ "requestId": "REQ-001", "subscriberId": "<uuid>", "amountVnd": 1000 }
```

| HTTP | Ý nghĩa |
| --- | --- |
| `202` | Đã nhận, `PROCESSING` (operation mới hoặc đang xử lý, kèm `correlationId`) |
| `200` | Gửi lại cùng `requestId` và payload: trả kết quả cuối `SUCCEEDED`/`FAILED` đã lưu |
| `400` / `415` | Dữ liệu hoặc header không hợp lệ, chưa tạo operation |
| `409` | `IDEMPOTENCY_CONFLICT`: cùng `requestId` nhưng nội dung khác |
| `503` | Backpressure: từ chối trước khi tạo operation, gửi lại sau |

Ví dụ (PowerShell):

```powershell
$body = @{ requestId = 'REQ-001'; subscriberId = '<uuid>'; amountVnd = 1000 } | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri 'http://localhost:8080/api/v1/accounts/<accountId>/credits' `
  -Headers @{ 'X-Caller-Id' = '<caller-uuid>' } -ContentType 'application/json' -Body $body
```

Đặc tả đầy đủ: [docs/04-design/openapi.yaml](docs/04-design/openapi.yaml). Trong lần kiểm thử, một số mã lỗi chưa khớp đặc tả (xem DEF-001…DEF-007 trong báo cáo lỗi).

## Kiểm thử

**Unit test** (không cần DB): `mvn test` (7 test: `MoneyCoreTest`, `CanonicalPayloadTest`).

**Bộ kiểm thử tự động CREDIT, một lệnh** (cần container MySQL đang `healthy` và file `.env`):

```powershell
pwsh -File scripts/testing/run-credit-integration-tests.ps1
pwsh -File scripts/testing/run-credit-integration-tests.ps1 -Groups A,B -SkipBuild   # chạy một phần
```

Bộ này dùng **DB riêng `telecom_credit_it`** và instance riêng ở **cổng 18080**, build từ bản sao trong thư mục tạm, nên không đụng `telecom_dev` hay ứng dụng đang chạy ở 8080. Nhóm test: `JUNIT`, `A` (validation/idempotency), `B` (concurrency), `C` (transaction/retry), `D` (recovery), `E` (admission/backpressure), `Z` (bất biến toàn cục). Không chạy đo tải.

Kết quả và bằng chứng nằm trong [Testing-Evidence/](Testing-Evidence/): [CREDIT_TEST_REPORT.md](Testing-Evidence/CREDIT_TEST_REPORT.md), [CREDIT_TEST_DETAILS.md](Testing-Evidence/CREDIT_TEST_DETAILS.md), [CREDIT_TEST_RESULTS.csv](Testing-Evidence/CREDIT_TEST_RESULTS.csv).

**Dữ liệu và đo tải** ([scripts/performance/](scripts/performance)):

1. `01_seed_performance_data.sql`: nạp 600.000 bản ghi (100.000 subscriber, mỗi subscriber kèm customer, giấy tờ, số điện thoại, hai tài khoản MAIN/BONUS).
2. `02_verify_seed_data.sql`: kiểm tra số lượng, quan hệ, số dư trước khi đo.
3. Chạy Postman Collection Runner vào API CREDIT.
4. `03_verify_credit_transactions.sql`: đối soát operation, sổ cái, số dư và version sau khi hệ thống xử lý hết hàng đợi.

## Kết quả đã đo

Lần đo `perf-credit-run02` (Postman, 5 VU, 1 phút, toàn bộ request vào **một** hot account, một instance):

| Chỉ số | Giá trị |
| --- | --- |
| HTTP throughput (gồm request bị `503` và `202`) | 33,97 req/s |
| Completed TPS (đếm từ DB, operation `SUCCEEDED` có ledger) | ≈ 7,2 (cửa sổ 60 giây) · ≈ 7,9 (cả lần chạy) |
| So với mục tiêu 30 TPS | **Chưa đạt** (≈ 24–26%) |
| Đối soát sau khi xử lý hết hàng đợi | 1.444 operation = 1.444 `SUCCEEDED` = 1.444 ledger; số dư hot account 1.544.000; 0 sai lệch |

HTTP throughput khác Completed TPS. Nguyên nhân nghẽn (một hot account làm Transaction B tuần tự theo khóa hàng) mới là giả thuyết, chưa profile. Mục tiêu 30 TPS của đề bài áp dụng cho đăng ký gói và trừ tiền; CREDIT được đo như baseline.

## Cấu trúc thư mục

```text
.
├── src/main/java/com/telecom/
│   ├── account/      # CREDIT: controller, service (MoneyService, MoneyCore), queue, DAO
│   ├── operations/   # idempotency, claim, recovery (worker, scheduler), OperationRequestDAO
│   ├── security/     # xác định danh tính qua header X-Caller-Id
│   └── ...           # entity/model của các module chưa cài đặt nghiệp vụ
├── src/main/resources/   # application*.yaml, db/migration (Flyway)
├── src/test/java/        # unit test và JUnit integration test (MySQL thật)
├── scripts/testing/      # bộ kiểm thử tự động CREDIT (một lệnh)
├── scripts/performance/  # seed 600.000 bản ghi và đối soát sau tải
├── Testing-Evidence/     # báo cáo, CSV, request/response, SQL, log, ảnh chụp
├── reports/              # báo cáo bảo vệ đồ án (PowerPoint) và nguồn dựng
├── docs/                 # yêu cầu, phân tích, kiến trúc, thiết kế, kế hoạch
├── compose.yaml          # MySQL 8.0.46
└── .env.example          # mẫu biến môi trường
```

## Tài liệu

- [Chỉ mục tài liệu](docs/README.md) · [ROADMAP](docs/ROADMAP.md) · [Nhật ký kiểm chứng](docs/verification.md)
- [SRS](docs/01-requirements/SRS.md) · [Schema](docs/04-design/database-schema.md) · [OpenAPI](docs/04-design/openapi.yaml) · [Transaction và job](docs/04-design/concurrency-and-jobs.md)
- [Kiến trúc](docs/03-architecture/architecture.md) · [ADR-001 JDBC thủ công](docs/ADR-001-raw-jdbc-manual-transactions.md) · [ADR-002 JWT](docs/ADR-002-optional-jwt-security.md)
- [Báo cáo tổng hợp dự án](docs/BAO-CAO-TONG-HOP-DU-AN.md) · [Chỉ mục UML](docs/UML-INDEX.md)
- Kế hoạch cá nhân: [học tại công ty](docs/KE-HOACH-HOC-TAI-CONG-TY.md) · [code tại nhà](docs/KE-HOACH-CODE-TAI-NHA.md)
- Hướng dẫn triển khai: [docs/06-deployment/deployment-guide.md](docs/06-deployment/deployment-guide.md)
