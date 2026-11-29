# =====================================================================================
# CreditTestLib.ps1 - Thư viện dùng chung cho bộ kiểm thử tích hợp module CREDIT.
#   * Chạy bằng PowerShell 7+ (pwsh).
#   * Không sửa production source. Không dùng docker compose down -v / DROP DATABASE.
#   * DB test riêng: telecom_credit_it (cùng container MySQL, KHÔNG đụng telecom_dev).
#   * Password chỉ đọc từ .env vào bộ nhớ; không ghi ra log/báo cáo.
# =====================================================================================

$script:Cfg = [ordered]@{
    RepoRoot     = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
    Container    = 'telecom-management-system-mysql-1'
    Db           = 'telecom_credit_it'
    HostDbPort   = 3307
    AppPort      = 18080
    LockWaitSec  = 2          # innodb_lock_wait_timeout của instance TEST (instance dev dùng 5)
    Workspace    = (Join-Path $env:TEMP 'telecom-credit-it\ws')
    RunId        = (Get-Date -Format 'yyyyMMddHHmmss')
    Mvn          = 'C:\Users\Trung\.m2\wrapper\dists\apache-maven-3.9.14\ed7edd442f634ac1c1ef5ba2b61b6d690b5221091f1a8e1123f5fadcc967520d\bin\mvn.cmd'
}
$script:Cfg.Evidence = Join-Path $script:Cfg.RepoRoot 'Testing-Evidence'
$script:Cfg.LogDir   = Join-Path $script:Cfg.Evidence '_logs'
$script:Cfg.BaseUrl  = "http://127.0.0.1:$($script:Cfg.AppPort)"

$script:GroupFolder = @{
    'FUNC' = '03-Credit-Functional'
    'IDEM' = '04-Idempotency'
    'CONC' = '05-Concurrency'
    'RETRY' = '06-Retry-Recovery'
    'BACK' = '07-Backpressure'
}

$script:Secrets   = @{}
$script:Results   = [System.Collections.Generic.List[object]]::new()
$script:Sessions  = [System.Collections.Generic.List[object]]::new()
$script:Ctx       = $null
$script:App       = $null     # @{ Process; LogFile; ErrFile; Tag }

Add-Type -AssemblyName System.Net.Http
if (-not ('SqlSession' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'SqlSession.cs') }
$script:HttpClient = [System.Net.Http.HttpClient]::new()
$script:HttpClient.Timeout = [TimeSpan]::FromSeconds(120)

# ------------------------------------------------------------------ cấu hình / secrets
function Import-DotEnv {
    $path = Join-Path $script:Cfg.RepoRoot '.env'
    if (-not (Test-Path $path)) { throw "BLOCKED: thiếu file .env ($path) để lấy thông tin DB local." }
    foreach ($line in Get-Content $path) {
        if ($line -match '^\s*([A-Z_]+)=(.*)$') { $script:Secrets[$Matches[1]] = $Matches[2].Trim() }
    }
    foreach ($k in 'DB_USERNAME', 'DB_PASSWORD', 'MYSQL_ROOT_PASSWORD') {
        if (-not $script:Secrets[$k]) { throw "BLOCKED: .env thiếu $k" }
    }
}

# ------------------------------------------------------------------ MySQL
function Invoke-MySql {
    # Chạy SQL qua `docker exec mysql` (stdin). -Raw: trả text; mặc định: parse TSV (có header) thành object.
    param(
        [Parameter(Mandatory)][string]$Sql,
        [ValidateSet('root', 'app')][string]$As = 'root',
        [string]$Database = $script:Cfg.Db,
        [switch]$Raw, [switch]$NoLog, [switch]$AllowError, [switch]$Scalar
    )
    $user = if ($As -eq 'root') { 'root' } else { $script:Secrets.DB_USERNAME }
    $pwd_ = if ($As -eq 'root') { $script:Secrets.MYSQL_ROOT_PASSWORD } else { $script:Secrets.DB_PASSWORD }
    $env:MYSQL_PWD = $pwd_
    try {
        $dargs = @('exec', '-i', '-e', 'MYSQL_PWD', $script:Cfg.Container, 'mysql', "-u$user", '--batch', '--default-character-set=utf8mb4')
        if ($Scalar) { $dargs += '-N' }
        if ($Database) { $dargs += $Database }
        $out = ($Sql | & docker @dargs 2>&1) | ForEach-Object { "$_" } | Where-Object { $_ -notmatch 'Using a password on the command line|^\s*$' }
        $code = $LASTEXITCODE
    }
    finally { $env:MYSQL_PWD = $null }
    $text = ($out -join "`n")
    if (-not $NoLog -and $script:Ctx) {
        $short = ($Sql -replace '\s+', ' ').Trim()
        $script:Ctx.Sql.Add("-- [$((Get-Date).ToString('HH:mm:ss.fff'))] ($As) $short`n$text`n") | Out-Null
    }
    if (($code -ne 0 -or $text -match '(?m)^ERROR \d+') -and -not $AllowError) { throw "MySQL lỗi: $text`nSQL: $Sql" }
    if ($Raw -or $Scalar) { return $text }
    $lines = @($out)
    if ($lines.Count -lt 1 -or $text -match '(?m)^ERROR \d+') { return @() }
    $hdr = $lines[0] -split "`t"
    $rows = foreach ($l in ($lines | Select-Object -Skip 1)) {
        $f = $l -split "`t"
        $o = [ordered]@{}
        for ($i = 0; $i -lt $hdr.Count; $i++) { $o[$hdr[$i]] = if ($i -lt $f.Count -and $f[$i] -ne 'NULL') { $f[$i] } else { $null } }
        [pscustomobject]$o
    }
    return @($rows)
}

function Get-Scalar {
    param([Parameter(Mandatory)][string]$Sql, [switch]$NoLog)
    $r = Invoke-MySql -Sql $Sql -Scalar -NoLog:$NoLog
    return ($r -split "`n" | Select-Object -First 1)
}

function New-SqlSession {
    param([Parameter(Mandatory)][string]$Name, [ValidateSet('root', 'app')][string]$As = 'root')
    $user = if ($As -eq 'root') { 'root' } else { $script:Secrets.DB_USERNAME }
    $pwd_ = if ($As -eq 'root') { $script:Secrets.MYSQL_ROOT_PASSWORD } else { $script:Secrets.DB_PASSWORD }
    $dockerExe = (Get-Command docker.exe).Source
    $s = [SqlSession]::new($Name, $dockerExe, $script:Cfg.Container, $user, $pwd_, $script:Cfg.Db)
    $script:Sessions.Add($s) | Out-Null
    return $s
}

function Close-AllSqlSessions {
    foreach ($s in @($script:Sessions)) { try { $s.Close() } catch {} }
    $script:Sessions.Clear()
}

function Log-Session {
    param($Session, [string]$Label)
    if ($script:Ctx) { $script:Ctx.Sql.Add("-- session[$($Session.Name)] $Label`n" + (($Session.Snapshot()) -join "`n") + "`n") | Out-Null }
}

# ------------------------------------------------------------------ fixtures
function New-Fixture {
    # Tạo Customer -> số (ASSIGNED) -> Subscriber -> ServiceAccount đúng quan hệ FK.
    param([long]$Balance = 0, [string]$AccountStatus = 'ACTIVE', [string]$Tag = 'it')
    $msisdn = '09' + ('{0:D9}' -f (Get-Random -Minimum 0 -Maximum 999999999))
    $sql = @"
SET @c=UUID(), @p=UUID(), @s=UUID(), @a=UUID(), @now=UTC_TIMESTAMP(6);
INSERT INTO customer(id,full_name,birth_date,created_at) VALUES(@c,'IT $Tag $($script:Cfg.RunId)','1990-01-01',@now);
INSERT INTO phone_number_inventory(id,msisdn,status,random_key,created_at,assigned_at) VALUES(@p,'$msisdn','ASSIGNED',RAND(),@now,@now);
INSERT INTO subscriber(id,customer_id,phone_number_id,status,activated_at) VALUES(@s,@c,@p,'ACTIVE',@now);
INSERT INTO service_account(id,subscriber_id,account_type,balance_vnd,status,version,created_at) VALUES(@a,@s,'MAIN',$Balance,'$AccountStatus',0,@now);
SELECT @a AS account_id, @s AS subscriber_id, @c AS customer_id;
"@
    $r = Invoke-MySql -Sql $sql
    return [pscustomobject]@{ AccountId = $r[0].account_id; SubscriberId = $r[0].subscriber_id; CustomerId = $r[0].customer_id; Msisdn = $msisdn; InitialBalance = $Balance }
}

function Get-AccountState {
    param([Parameter(Mandatory)][string]$AccountId, [string]$Label = '', [switch]$NoLog)
    $r = Invoke-MySql -NoLog:$NoLog -Sql "SELECT a.balance_vnd, a.version, a.status, (SELECT COUNT(*) FROM financial_transaction f WHERE f.account_id=a.id) AS ledger_count, (SELECT COALESCE(SUM(f.amount_vnd),0) FROM financial_transaction f WHERE f.account_id=a.id) AS ledger_sum FROM service_account a WHERE a.id='$AccountId'"
    if (-not $r) { return $null }
    $o = [pscustomobject]@{ Balance = [long]$r[0].balance_vnd; Version = [long]$r[0].version; Status = $r[0].status; LedgerCount = [int]$r[0].ledger_count; LedgerSum = [long]$r[0].ledger_sum }
    if ($Label -and $script:Ctx) { $script:Ctx.Snapshots.Add("[$Label] account=$AccountId balance=$($o.Balance) version=$($o.Version) status=$($o.Status) ledger_count=$($o.LedgerCount) ledger_sum=$($o.LedgerSum)") | Out-Null }
    return $o
}

function Get-OpRow {
    # Trả về operation_request theo (caller, request_id).
    param([Parameter(Mandatory)][string]$Caller, [Parameter(Mandatory)][string]$RequestId, [switch]$NoLog)
    $r = Invoke-MySql -NoLog:$NoLog -Sql "SELECT id, status, result_code, attempt_count, fence, lease_owner, DATE_FORMAT(lease_until,'%Y-%m-%d %H:%i:%s.%f') lease_until, DATE_FORMAT(retry_at,'%Y-%m-%d %H:%i:%s.%f') retry_at, DATE_FORMAT(completed_at,'%Y-%m-%d %H:%i:%s.%f') completed_at, TIMESTAMPDIFF(SECOND, UTC_TIMESTAMP(6), retry_at) AS retry_in_s FROM operation_request WHERE caller_id='$Caller' AND operation='CREDIT' AND request_id='$RequestId'"
    if ($r) { return $r[0] } else { return $null }
}

function Wait-Until {
    param([Parameter(Mandatory)][scriptblock]$Condition, [int]$TimeoutSec = 30, [int]$IntervalMs = 300, [string]$What = 'điều kiện')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds $IntervalMs
    }
    return $false
}

function Get-ErrCounter {
    # Số lần MySQL đã raise lỗi (toàn server, từ lúc khởi động) - dùng lấy delta 1205/1213.
    param([int]$ErrNo)
    $v = Get-Scalar -NoLog -Sql "SELECT COALESCE(SUM(SUM_ERROR_RAISED),0) FROM performance_schema.events_errors_summary_global_by_error WHERE ERROR_NUMBER=$ErrNo"
    return [long]$v
}

function Expire-Lease {
    # MÔ PHỎNG thời gian trôi (SQL), KHÔNG phải chờ thật. Luôn ghi chú trong test.
    param([Parameter(Mandatory)][string]$OperationId)
    Invoke-MySql -Sql "UPDATE operation_request SET lease_until = UTC_TIMESTAMP(6) - INTERVAL 1 SECOND, retry_at = UTC_TIMESTAMP(6) - INTERVAL 1 SECOND WHERE id='$OperationId' AND status='PROCESSING' AND lease_until IS NOT NULL" -Raw | Out-Null
    Add-Note "MÔ PHỎNG thời gian (SQL): đặt lease_until/retry_at của operation $OperationId về quá khứ."
}

# ------------------------------------------------------------------ HTTP
function ConvertTo-LowerJson($o) { ConvertTo-Json $o -Compress -Depth 6 }

function Invoke-Credit {
    # POST /api/v1/accounts/{accountId}/credits. Trả {Status, Body, Json, Ms, Headers}
    param(
        [string]$AccountId, [object]$Body, [string]$RawBody, [string]$Caller = 'it-caller', [switch]$NoCaller,
        [string]$PathOverride, [string]$Method = 'POST', [string]$ContentType = 'application/json', [string]$Label = '', [switch]$NoLog
    )
    $path = if ($PathOverride) { $PathOverride } else { "/api/v1/accounts/$AccountId/credits" }
    $url = $script:Cfg.BaseUrl + $path
    $bodyText = if ($PSBoundParameters.ContainsKey('RawBody')) { $RawBody } elseif ($null -ne $Body) { ConvertTo-LowerJson $Body } else { '' }
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $url)
    if ($Method -ne 'GET') { $req.Content = [System.Net.Http.StringContent]::new($bodyText, [Text.Encoding]::UTF8, $ContentType) }
    if (-not $NoCaller) { $req.Headers.TryAddWithoutValidation('X-Caller-Id', $Caller) | Out-Null }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = $script:HttpClient.SendAsync($req).GetAwaiter().GetResult()
        $text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $status = [int]$resp.StatusCode
    }
    catch { $status = -1; $text = "CLIENT_EXCEPTION: $($_.Exception.Message)" }
    $sw.Stop()
    $json = $null
    try { if ($text) { $json = $text | ConvertFrom-Json -ErrorAction Stop } } catch {}
    if (-not $NoLog -and $script:Ctx) {
        $script:Ctx.Http.Add([ordered]@{
                step = $Label; time = (Get-Date).ToString('o')
                request = [ordered]@{ method = $Method; url = $url; headers = @{ 'X-Caller-Id' = $(if ($NoCaller) { '<absent>' } else { $Caller }); 'Content-Type' = $ContentType }; body = $bodyText }
                response = [ordered]@{ status = $status; elapsedMs = [int]$sw.ElapsedMilliseconds; body = $(if ($json) { $json } else { $text }) }
            }) | Out-Null
    }
    return [pscustomobject]@{ Status = $status; Body = $text; Json = $json; Ms = [int]$sw.ElapsedMilliseconds }
}

function Wait-CreditFinal {
    # Poll bằng replay cùng requestId + payload (không có GET operation) tới khi != 202.
    param([string]$AccountId, [object]$Body, [string]$Caller = 'it-caller', [int]$TimeoutSec = 30)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = $null
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $last = Invoke-Credit -AccountId $AccountId -Body $Body -Caller $Caller -NoLog -Label 'poll'
        if ($last.Status -eq 200) { break }
        if ($last.Status -notin 202, 503) { break }
        Start-Sleep -Milliseconds 300
    }
    if ($script:Ctx) { $script:Ctx.Http.Add([ordered]@{ step = 'final-result(replay)'; request = [ordered]@{ method = 'POST'; accountId = $AccountId; body = (ConvertTo-LowerJson $Body); caller = $Caller }; response = [ordered]@{ status = $last.Status; body = $(if ($last.Json) { $last.Json } else { $last.Body }) } }) | Out-Null }
    return $last
}

function Invoke-CreditParallel {
    # Gửi nhiều request đồng thời; 503 => thử lại ĐÚNG requestId + payload cũ. Trả danh sách kết quả cuối + thống kê.
    param([Parameter(Mandatory)][object[]]$Items, [int]$Throttle = 16, [int]$MaxTries = 400, [string]$Caller = 'it-caller')
    $client = $script:HttpClient
    $base = $script:Cfg.BaseUrl
    $res = $Items | ForEach-Object -ThrottleLimit $Throttle -Parallel {
        $it = $_
        $c = $using:client; $baseUrl = $using:base; $caller = $using:Caller; $maxTries = $using:MaxTries
        $body = (@{ requestId = $it.RequestId; subscriberId = $it.SubscriberId; amountVnd = [long]$it.Amount } | ConvertTo-Json -Compress)
        $c503 = 0; $tries = 0; $status = 0; $text = ''
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($tries -lt $maxTries) {
            $tries++
            $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$baseUrl/api/v1/accounts/$($it.AccountId)/credits")
            $req.Content = [System.Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, 'application/json')
            $req.Headers.TryAddWithoutValidation('X-Caller-Id', $(if ($it.Caller) { $it.Caller } else { $caller })) | Out-Null
            try { $r = $c.SendAsync($req).GetAwaiter().GetResult(); $status = [int]$r.StatusCode; $text = $r.Content.ReadAsStringAsync().GetAwaiter().GetResult() }
            catch { $status = -1; $text = $_.Exception.Message }
            if ($status -eq 503) { $c503++; Start-Sleep -Milliseconds (Get-Random -Minimum 30 -Maximum 150); continue }
            break
        }
        [pscustomobject]@{ RequestId = $it.RequestId; AccountId = $it.AccountId; Amount = $it.Amount; Status = $status; Count503 = $c503; Tries = $tries; Body = $text; Ms = [int]$sw.ElapsedMilliseconds }
    }
    return @($res)
}

# ------------------------------------------------------------------ App control
function Initialize-Workspace {
    param([switch]$SkipUnitTests = $true)
    $ws = $script:Cfg.Workspace
    New-Item -ItemType Directory -Force $ws | Out-Null
    & robocopy (Join-Path $script:Cfg.RepoRoot 'src') (Join-Path $ws 'src') /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    Copy-Item (Join-Path $script:Cfg.RepoRoot 'pom.xml') (Join-Path $ws 'pom.xml') -Force
}

function Build-TestJar {
    Initialize-Workspace
    Push-Location $script:Cfg.Workspace
    try { $out = & $script:Cfg.Mvn -o -q -DskipTests package 2>&1; $code = $LASTEXITCODE }
    finally { Pop-Location }
    if ($code -ne 0) { throw "BLOCKED: mvn package thất bại:`n$($out | Select-Object -Last 30 | Out-String)" }
    $jar = Get-ChildItem (Join-Path $script:Cfg.Workspace 'target') -Filter 'telecom-management-system-*.jar' | Where-Object { $_.Name -notmatch 'original' } | Select-Object -First 1
    if (-not $jar) { throw 'BLOCKED: không thấy jar sau khi build' }
    return $jar.FullName
}

function Start-TestApp {
    # Chạy instance test (cổng 18080, DB telecom_credit_it). Không đụng instance dev ở 8080.
    param([string]$Tag = 'app', [hashtable]$ExtraEnv = @{}, [hashtable]$ExtraProps = @{}, [int]$LockWaitSec = $script:Cfg.LockWaitSec, [int]$HealthTimeoutSec = 120)
    if ($script:App -and -not $script:App.Process.HasExited) { throw 'Instance test đang chạy; hãy Stop-TestApp trước.' }
    $jar = Join-Path $script:Cfg.Workspace 'target'
    $jar = (Get-ChildItem $jar -Filter 'telecom-management-system-*.jar' | Where-Object { $_.Name -notmatch 'original' } | Select-Object -First 1).FullName
    New-Item -ItemType Directory -Force $script:Cfg.LogDir | Out-Null
    $log = Join-Path $script:Cfg.LogDir ("app-{0}-{1}.log" -f $script:Cfg.RunId, $Tag)
    $err = Join-Path $script:Cfg.LogDir ("app-{0}-{1}.err.log" -f $script:Cfg.RunId, $Tag)
    $envs = @{
        DB_JDBC_URL = "jdbc:mysql://127.0.0.1:$($script:Cfg.HostDbPort)/$($script:Cfg.Db)?connectionTimeZone=UTC"
        DB_USERNAME = $script:Secrets.DB_USERNAME
        DB_PASSWORD = $script:Secrets.DB_PASSWORD
        SERVER_PORT = "$($script:Cfg.AppPort)"
        SPRING_PROFILES_ACTIVE = 'home'
    }
    # Cấu hình Spring truyền bằng đối số (env-binding của hikari.* gây lỗi 'pool is sealed').
    $props = [ordered]@{
        'spring.datasource.hikari.connection-init-sql' = "SET SESSION time_zone = '+00:00', innodb_lock_wait_timeout = $LockWaitSec"
        'spring.datasource.hikari.leak-detection-threshold' = '20000'
    }
    foreach ($k in $ExtraProps.Keys) { $props[$k] = $ExtraProps[$k] }
    $argList = @('-jar', "`"$jar`"") + @($props.Keys | ForEach-Object { "`"--$_=$($props[$_])`"" })
    foreach ($k in $ExtraEnv.Keys) { $envs[$k] = $ExtraEnv[$k] }
    $saved = @{}
    foreach ($k in $envs.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $envs[$k]) }
    try {
        $p = Start-Process -FilePath (Resolve-RealJava) -ArgumentList $argList -WorkingDirectory $script:Cfg.Workspace -RedirectStandardOutput $log -RedirectStandardError $err -PassThru -WindowStyle Hidden
    }
    finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
    $script:App = @{ Process = $p; LogFile = $log; ErrFile = $err; Tag = $Tag; StartedAt = Get-Date }
    $ok = Wait-Until -TimeoutSec $HealthTimeoutSec -IntervalMs 500 -Condition {
        if ($p.HasExited) { return $true }
        try { $r = Invoke-WebRequest -Uri "$($script:Cfg.BaseUrl)/actuator/health" -TimeoutSec 2 -SkipHttpErrorCheck; return ($r.StatusCode -eq 200) } catch { return $false }
    }
    if ($p.HasExited -or -not $ok) { throw "BLOCKED: instance test không khởi động được (xem $log / $err)" }
    return $p
}

function Stop-TestApp {
    # -Kill: tắt cưỡng bức (giống kill -9, KHÔNG chạy shutdown hook). Mặc định cũng cưỡng bức; dùng Stop-TestAppGraceful cho Ctrl+C.
    if ($script:App -and $script:App.Process -and -not $script:App.Process.HasExited) {
        Stop-Process -Id $script:App.Process.Id -Force
        $script:App.Process.WaitForExit(15000) | Out-Null
    }
}

function Stop-TestAppGraceful {
    # Gửi Ctrl+C tới đúng tiến trình test (qua tiến trình con riêng để không ảnh hưởng shell này).
    param([int]$TimeoutSec = 40)
    $p = $script:App.Process
    if ($p.HasExited) { return $true }
    $helper = Join-Path $PSScriptRoot 'Send-CtrlC.ps1'
    & pwsh -NoProfile -File $helper -TargetPid $p.Id | Out-Null
    return $p.WaitForExit($TimeoutSec * 1000)
}

function Get-AppLogLength { if ($script:App -and (Test-Path $script:App.LogFile)) { return (Get-Item $script:App.LogFile).Length } else { return 0 } }

function Get-AppLogText {
    param([string]$File, [long]$FromOffset = 0)
    if (-not $File -or -not (Test-Path $File)) { return '' }
    $fs = [System.IO.File]::Open($File, 'Open', 'Read', 'ReadWrite')
    try {
        if ($FromOffset -gt $fs.Length) { $FromOffset = 0 }
        $fs.Seek($FromOffset, 'Begin') | Out-Null
        $sr = [System.IO.StreamReader]::new($fs, [Text.Encoding]::UTF8)
        return $sr.ReadToEnd()
    }
    finally { $fs.Dispose() }
}

function Get-AppHealthStatus { try { (Invoke-WebRequest -Uri "$($script:Cfg.BaseUrl)/actuator/health" -TimeoutSec 3 -SkipHttpErrorCheck).StatusCode } catch { -1 } }

# ------------------------------------------------------------------ Test framework
function Add-Note { param([string]$Text) if ($script:Ctx) { $script:Ctx.Notes.Add($Text) | Out-Null } }

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($script:Ctx) { $script:Ctx.Checks.Add([pscustomobject]@{ Pass = $Condition; Text = $Message }) | Out-Null }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    $ok = ("$Actual" -eq "$Expected")
    Assert-True $ok "$Message | expected=[$Expected] actual=[$Actual]"
}

function Invoke-TestCase {
    param(
        [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][ValidateSet('FUNC', 'IDEM', 'CONC', 'RETRY', 'BACK')][string]$Group,
        [Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Objective, [Parameter(Mandatory)][string]$Preconditions,
        [Parameter(Mandatory)][string]$InputData, [Parameter(Mandatory)][string]$Steps, [Parameter(Mandatory)][string]$Expected,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    $folder = Join-Path $script:Cfg.Evidence $script:GroupFolder[$Group]
    New-Item -ItemType Directory -Force $folder | Out-Null
    $script:Ctx = @{
        Id = $Id; Http = [System.Collections.Generic.List[object]]::new(); Sql = [System.Collections.Generic.List[object]]::new()
        Checks = [System.Collections.Generic.List[object]]::new(); Notes = [System.Collections.Generic.List[object]]::new()
        Snapshots = [System.Collections.Generic.List[object]]::new()
    }
    $logFile = if ($script:App) { $script:App.LogFile } else { $null }
    $logOffset = Get-AppLogLength
    $status = 'PASS'; $errText = $null
    Write-Host ("[{0}] {1} ..." -f $Id, $Title) -NoNewline
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body }
    catch {
        $msg = $_.Exception.Message
        if ($msg -like 'BLOCKED:*') { $status = 'BLOCKED'; $errText = $msg }
        elseif ($msg -like 'SKIPPED:*') { $status = 'SKIPPED'; $errText = $msg }
        else { $status = 'FAIL'; $errText = "Exception: $msg`n$($_.ScriptStackTrace)" }
    }
    $sw.Stop()
    $failed = @($script:Ctx.Checks | Where-Object { -not $_.Pass })
    if ($status -eq 'PASS' -and $failed.Count -gt 0) { $status = 'FAIL' }
    if ($status -eq 'PASS' -and $script:Ctx.Checks.Count -eq 0) { $status = 'BLOCKED'; $errText = 'Test không có assertion nào được thực thi.' }

    # Ghi bằng chứng
    $base = Join-Path $folder $Id
    if ($script:Ctx.Http.Count) { ($script:Ctx.Http | ConvertTo-Json -Depth 12) | Set-Content "${base}_http.json" -Encoding UTF8 }
    $sqlTxt = @(); if ($script:Ctx.Snapshots.Count) { $sqlTxt += '== SNAPSHOT ==', ($script:Ctx.Snapshots -join "`n"), '' }; $sqlTxt += $script:Ctx.Sql
    if ($sqlTxt.Count) { ($sqlTxt -join "`n") | Set-Content "${base}_sql.txt" -Encoding UTF8 }
    $assertTxt = @("Test: $Id - $Title", "Status: $status", "ElapsedMs: $([int]$sw.ElapsedMilliseconds)", '')
    $assertTxt += $script:Ctx.Checks | ForEach-Object { "[{0}] {1}" -f $(if ($_.Pass) { 'PASS' } else { 'FAIL' }), $_.Text }
    if ($script:Ctx.Notes.Count) { $assertTxt += '', 'Ghi chú:'; $assertTxt += $script:Ctx.Notes | ForEach-Object { "- $_" } }
    if ($errText) { $assertTxt += '', "Lỗi/chặn: $errText" }
    ($assertTxt -join "`n") | Set-Content "${base}_assertions.txt" -Encoding UTF8
    $evidence = @("${base}_assertions.txt")
    if ($script:Ctx.Http.Count) { $evidence += "${base}_http.json" }
    if ($sqlTxt.Count) { $evidence += "${base}_sql.txt" }
    if ($logFile -and (Test-Path $logFile)) {
        $slice = Get-AppLogText -File $logFile -FromOffset $logOffset
        if ($slice) {
            # Lọc dòng liên quan, tránh tràn (Hikari/Tomcat khởi động); giữ tối đa 400 dòng.
            $lines = $slice -split "`r?`n" | Where-Object { $_ -match 'ERROR|WARN|Money|worker|Hikari|credit|recover|Started|Exception|Tomcat|deadlock' }
            if ($lines) { ($lines | Select-Object -First 400) -join "`n" | Set-Content "${base}_app.log" -Encoding UTF8; $evidence += "${base}_app.log" }
        }
    }
    # Nếu test đã restart instance (log mới), lưu thêm log của instance mới.
    if ($script:App -and $script:App.LogFile -and $script:App.LogFile -ne $logFile -and (Test-Path $script:App.LogFile)) {
        $slice2 = Get-AppLogText -File $script:App.LogFile -FromOffset 0
        $lines2 = $slice2 -split "`r?`n" | Where-Object { $_ -match 'ERROR|WARN|Money|worker|Hikari|credit|recover|Started|Exception|shutdown|deadlock' }
        if ($lines2) { ($lines2 | Select-Object -First 400) -join "`n" | Set-Content "${base}_app_restarted.log" -Encoding UTF8; $evidence += "${base}_app_restarted.log" }
    }
    $actual = (@($script:Ctx.Checks | ForEach-Object { "[{0}] {1}" -f $(if ($_.Pass) { 'OK' } else { 'XX' }), $_.Text }) + @($script:Ctx.Notes | ForEach-Object { "NOTE: $_" })) -join ' || '
    if ($errText) { $actual = "$errText || $actual" }
    $rel = $evidence | ForEach-Object { $_.Substring($script:Cfg.RepoRoot.Length + 1) -replace '\\', '/' }
    $script:Results.Add([pscustomobject][ordered]@{
            TestCaseId = $Id; Group = $script:GroupFolder[$Group]; Title = $Title; Objective = $Objective; Preconditions = $Preconditions
            Input = $InputData; Steps = $Steps; Expected = $Expected; Actual = $actual; Status = $status
            DurationMs = [int]$sw.ElapsedMilliseconds; Evidence = ($rel -join '; ')
        }) | Out-Null
    $color = switch ($status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } default { 'Yellow' } }
    Write-Host (" {0} ({1} ms)" -f $status, [int]$sw.ElapsedMilliseconds) -ForegroundColor $color
    foreach ($f in $failed) { Write-Host "     FAIL: $($f.Text)" -ForegroundColor Red }
    if ($errText) { Write-Host "     $($errText.Split("`n")[0])" -ForegroundColor Yellow }
    $script:Ctx = $null
}

function Write-Results {
    param([string]$Dir = $script:Cfg.Evidence)
    $csv = Join-Path $Dir 'CREDIT_TEST_RESULTS.csv'
    # Chạy một phần (-Groups ...): trộn vào kết quả đã có để không mất các test của nhóm khác.
    $jsonPath = Join-Path $Dir '_results.json'
    if ($script:MergeExisting -and (Test-Path $jsonPath)) {
        $old = @(Get-Content $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        $newIds = @($script:Results | ForEach-Object { $_.TestCaseId })
        $merged = [System.Collections.Generic.List[object]]::new()
        foreach ($o in $old) { if ($newIds -notcontains $o.TestCaseId) { $merged.Add($o) } }
        foreach ($n in $script:Results) { $merged.Add($n) }
        $script:Results = $merged
    }
    $script:Results | Export-Csv -Path $csv -Encoding UTF8
    ($script:Results | ConvertTo-Json -Depth 4) | Set-Content (Join-Path $Dir '_results.json') -Encoding UTF8
    $total = $script:Results.Count
    $by = $script:Results | Group-Object Status | ForEach-Object { "{0}={1}" -f $_.Name, $_.Count }
    # Báo cáo chi tiết sinh tự động (đủ 10 trường cho mỗi test case)
    $md = [System.Text.StringBuilder]::new()
    [void]$md.AppendLine("# CREDIT - Chi tiết từng Test Case (sinh tự động)")
    [void]$md.AppendLine()
    [void]$md.AppendLine("Run ID: ``$($script:Cfg.RunId)`` · Tổng: **$total** · $($by -join ' · ')")
    [void]$md.AppendLine()
    [void]$md.AppendLine("> File này do ``scripts/testing/run-credit-integration-tests.ps1`` tạo; xem báo cáo tổng hợp ở ``CREDIT_TEST_REPORT.md``.")
    foreach ($r in $script:Results) {
        [void]$md.AppendLine()
        [void]$md.AppendLine("## $($r.TestCaseId) — $($r.Title) — **$($r.Status)**")
        [void]$md.AppendLine("- **Nhóm:** $($r.Group) · **Thời gian:** $($r.DurationMs) ms")
        [void]$md.AppendLine("- **Mục tiêu:** $($r.Objective)")
        [void]$md.AppendLine("- **Điều kiện ban đầu:** $($r.Preconditions)")
        [void]$md.AppendLine("- **Dữ liệu đầu vào:** $($r.Input)")
        [void]$md.AppendLine("- **Các bước:** $($r.Steps)")
        [void]$md.AppendLine("- **Expected:** $($r.Expected)")
        [void]$md.AppendLine("- **Actual:** $($r.Actual -replace '\|\|', '<br>•')")
        [void]$md.AppendLine("- **Bằng chứng:** $($r.Evidence -replace '; ', ' · ')")
    }
    $md.ToString() | Set-Content (Join-Path $Dir 'CREDIT_TEST_DETAILS.md') -Encoding UTF8
}

# ------------------------------------------------------------------ Kiểm tra bất biến sổ cái (dùng chung)
function Assert-LedgerInvariants {
    # Đối soát cho 1 account: chuỗi balance_before/after liên tiếp, balance cuối == balance account, version, 1 ledger / op SUCCEEDED.
    param([Parameter(Mandatory)][string]$AccountId, [long]$InitialBalance, [long]$InitialVersion = 0, [int]$ExpectedSuccessCount, [string]$Prefix = '')
    $st = Get-AccountState -AccountId $AccountId -Label "$Prefix-final"
    Assert-Equal $st.LedgerCount $ExpectedSuccessCount "$Prefix số financial_transaction"
    Assert-Equal $st.Version ($InitialVersion + $ExpectedSuccessCount) "$Prefix account.version tăng đúng số lần cập nhật thành công"
    $sumExpected = [long](Get-Scalar -Sql "SELECT COALESCE(SUM(amount_vnd),0) FROM financial_transaction WHERE account_id='$AccountId'")
    Assert-Equal $st.Balance ($InitialBalance + $sumExpected) "$Prefix balance == initial + tổng ledger (không Lost Update / không cộng hai lần)"
    $bad = Get-Scalar -Sql "SELECT COUNT(*) FROM financial_transaction WHERE account_id='$AccountId' AND balance_after <> balance_before + amount_vnd"
    Assert-Equal $bad 0 "$Prefix balance_after = balance_before + amount_vnd cho mọi ledger"
    $chain = Invoke-MySql -Sql @"
SELECT COUNT(*) AS broken FROM (
  SELECT balance_before, LAG(balance_after) OVER (ORDER BY balance_before, id) AS prev_after,
         ROW_NUMBER() OVER (ORDER BY balance_before, id) AS rn
  FROM financial_transaction WHERE account_id='$AccountId') t
WHERE (rn = 1 AND balance_before <> $InitialBalance) OR (rn > 1 AND balance_before <> prev_after)
"@
    Assert-Equal $chain[0].broken 0 "$Prefix chuỗi balance_before/after liên tiếp liền mạch, bắt đầu từ số dư đầu"
    $last = Get-Scalar -Sql "SELECT COALESCE(MAX(balance_after),$InitialBalance) FROM financial_transaction WHERE account_id='$AccountId'"
    Assert-Equal $last $st.Balance "$Prefix balance_after của ledger cuối == balance hiện tại"
    $dupOps = Get-Scalar -Sql "SELECT COUNT(*) FROM (SELECT operation_request_id FROM financial_transaction WHERE account_id='$AccountId' GROUP BY operation_request_id HAVING COUNT(*) > 1) d"
    Assert-Equal $dupOps 0 "$Prefix không operation nào có >1 ledger"
}

function Assert-NoLeftoverLeaseOnCompleted {
    param([string]$Where = '1=1', [string]$Prefix = '')
    $n = Get-Scalar -Sql "SELECT COUNT(*) FROM operation_request WHERE status IN ('SUCCEEDED','FAILED') AND (retry_at IS NOT NULL OR lease_owner IS NOT NULL OR lease_until IS NOT NULL) AND $Where"
    Assert-Equal $n 0 "$Prefix operation đã hoàn tất không còn retry_at/lease_owner/lease_until"
}

function Resolve-RealJava {
    # 'java' trên PATH có thể là shim (javapath) sinh tiến trình con => PID sai khi kill. Dùng java.exe thật.
    $cands = @()
    $cands += Get-ChildItem 'C:\Program Files\Java\*\bin\java.exe' -ErrorAction SilentlyContinue
    $cands += Get-ChildItem "$env:USERPROFILE\.jdks\*\bin\java.exe" -ErrorAction SilentlyContinue
    if ($env:JAVA_HOME) { $cands += Get-Item (Join-Path $env:JAVA_HOME 'bin\java.exe') -ErrorAction SilentlyContinue }
    $j = $cands | Select-Object -First 1
    if (-not $j) { throw 'BLOCKED: không tìm thấy java.exe thật (JDK).' }
    return $j.FullName
}

# ------------------------------------------------------------------ Helper dùng cho các test
function New-CreditBody {
    param($Fx, [string]$RequestId, [long]$Amount)
    return [ordered]@{ requestId = $RequestId; subscriberId = $Fx.SubscriberId; amountVnd = $Amount }
}
function Get-ReqId { param([string]$Id, [string]$Suffix = '1') return "$Id-$($script:Cfg.RunId)-$Suffix" }
function Get-CallerFor { param([string]$Id) return ('it-' + ($Id -replace '[^A-Za-z0-9]', '').ToLower() + '-' + $script:Cfg.RunId.Substring(6)) }

function Invoke-CreditAndAwait {
    # POST -> kỳ vọng 202 PROCESSING (CREDIT_ACCEPTED) -> chờ kết quả cuối bằng replay cùng requestId/payload.
    param($AccountId, $Body, [string]$Caller, [string]$Label = 'submit', [int]$TimeoutSec = 30)
    $first = Invoke-Credit -AccountId $AccountId -Body $Body -Caller $Caller -Label $Label
    Assert-Equal $first.Status 202 "${Label}: HTTP 202 Accepted khi nhận operation mới"
    Assert-Equal $first.Json.status 'PROCESSING' "${Label}: body của 202 là PROCESSING (202 KHÔNG đồng nghĩa SUCCEEDED)"
    Assert-Equal $first.Json.code 'CREDIT_ACCEPTED' "${Label}: code CREDIT_ACCEPTED"
    $final = Wait-CreditFinal -AccountId $AccountId -Body $Body -Caller $Caller -TimeoutSec $TimeoutSec
    return [pscustomobject]@{ First = $first; Final = $final }
}

function Assert-AccountUnchanged {
    param([string]$AccountId, $Before, [string]$Prefix = '')
    $after = Get-AccountState -AccountId $AccountId -Label "$Prefix-after"
    Assert-Equal $after.Balance $Before.Balance "$Prefix balance không đổi"
    Assert-Equal $after.Version $Before.Version "$Prefix account.version không đổi"
    Assert-Equal $after.LedgerCount $Before.LedgerCount "$Prefix không có financial_transaction mới"
}

function Start-AccountLock {
    # Session MySQL độc lập giữ row lock (FOR UPDATE) trên service_account.
    param([Parameter(Mandatory)][string]$AccountId, [string]$Name = 'rowlock')
    $s = New-SqlSession -Name $Name
    $s.Run("BEGIN; SELECT id FROM service_account WHERE id='$AccountId' FOR UPDATE;", 15000) | Out-Null
    Add-Note "Session '$Name' giữ row lock service_account.id=$AccountId (BEGIN; SELECT ... FOR UPDATE)."
    return $s
}
function Stop-AccountLock { param($Session) try { $Session.Run('ROLLBACK;', 15000) | Out-Null } catch {}; Log-Session $Session 'output'; $Session.Close() }

function Start-TableLock {
    # LOCK TABLES ... WRITE: chặn mọi truy cập bảng (metadata lock) mà KHÔNG phát sinh lock-wait-timeout 1205.
    param([Parameter(Mandatory)][string]$Table, [string]$Name = 'tablelock')
    $s = New-SqlSession -Name $Name
    $s.Run("LOCK TABLES $Table WRITE;", 15000) | Out-Null
    Add-Note "Session '$Name' giữ LOCK TABLES $Table WRITE."
    return $s
}
function Stop-TableLock { param($Session) try { $Session.Run('UNLOCK TABLES;', 15000) | Out-Null } catch {}; Log-Session $Session 'output'; $Session.Close() }

function Get-RowLockWaiters { return [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM performance_schema.data_lock_waits") }
function Get-MdlWaiters {
    return [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE user='$($script:Secrets.DB_USERNAME)' AND db='$($script:Cfg.Db)' AND state LIKE 'Waiting for table metadata lock%'")
}
function Get-AppDbThreads {
    return [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE user='$($script:Secrets.DB_USERNAME)' AND db='$($script:Cfg.Db)'")
}
function Get-AppOpenTrx {
    return [int](Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM information_schema.INNODB_TRX t JOIN information_schema.PROCESSLIST p ON p.id=t.trx_mysql_thread_id WHERE p.user='$($script:Secrets.DB_USERNAME)' AND p.db='$($script:Cfg.Db)'")
}
function Stop-AppDbConnections {
    # Dọn kết nối MySQL còn sót của tiến trình test đã chết (server chưa nhận ra client đã mất).
    $ids = Invoke-MySql -NoLog -Sql "SELECT id FROM information_schema.PROCESSLIST WHERE user='$($script:Secrets.DB_USERNAME)' AND db='$($script:Cfg.Db)'"
    foreach ($i in $ids) { Invoke-MySql -NoLog -AllowError -Raw -Sql "KILL CONNECTION $($i.id)" | Out-Null }
    return @($ids).Count
}
function Close-OpenTestOps {
    # Đóng (FAILED/TEST_CLOSED) các operation PROCESSING do chính bộ test tạo (seed/poison) để không ảnh hưởng backlog lần sau.
    param([string]$Where = "caller_id LIKE 'bp-seed-%' OR caller_id LIKE 'junit-%'")
    $n = Get-Scalar -NoLog -Sql "SELECT COUNT(*) FROM operation_request WHERE status='PROCESSING' AND ($Where)"
    Invoke-MySql -NoLog -Raw -Sql "UPDATE operation_request SET status='FAILED', result_code='TEST_CLOSED', retry_at=NULL, lease_owner=NULL, lease_until=NULL, completed_at=UTC_TIMESTAMP(6) WHERE status='PROCESSING' AND ($Where)" | Out-Null
    return [int]$n
}
function Get-LogMatches {
    param([string]$Pattern)
    if (-not $script:App) { return @() }
    return @((Get-AppLogText -File $script:App.LogFile) -split "`r?`n" | Where-Object { $_ -match $Pattern })
}

