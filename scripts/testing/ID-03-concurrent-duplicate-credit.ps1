
Add-Type -AssemblyName System.Net.Http

[System.Net.ServicePointManager]::DefaultConnectionLimit = 20

$url = "http://localhost:8080/api/v1/accounts/bb65299d-ebe1-11f1-81c2-3a43708001fb/credits"

$body = @{
    requestId = "TEST-ID-003"
    subscriberId = "bb5f334d-ebe1-11f1-81c2-3a43708001fb"
    amountVnd = 10000
} | ConvertTo-Json -Compress

$client = New-Object System.Net.Http.HttpClient

$client.DefaultRequestHeaders.Add(
    "X-Caller-Id", "credit-tester"
)

$tasks = @()

# Send 20 concurrent requests without waiting for responses
for ($i = 1; $i -le 20; $i++) {

    $content = New-Object System.Net.Http.StringContent(
        $body,
        [System.Text.Encoding]::UTF8,
        "application/json"
    )

    $tasks += $client.PostAsync($url, $content)
}

# Collect responses
$results = @()

for ($i = 0; $i -lt $tasks.Count; $i++) {

    try {
        $response = $tasks[$i].GetAwaiter().GetResult()

        $results += [PSCustomObject]@{
            Request = $i + 1
            StatusCode = [int]$response.StatusCode
            Response = $response.Content.ReadAsStringAsync().Result
        }
    }
    catch {
        $results += [PSCustomObject]@{
            Request = $i + 1
            StatusCode = "ERROR"
            Response = $_.Exception.Message
        }
    }
}

$results | Format-Table Request, StatusCode

Write-Host "`nHTTP STATUS SUMMARY"

$results |
    Group-Object StatusCode |
    Select-Object Name, Count |
    Format-Table

$client.Dispose()
