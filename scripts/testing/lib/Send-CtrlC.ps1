# Gửi Ctrl+C (CTRL_C_EVENT) tới MỘT tiến trình console theo PID. Chạy trong tiến trình pwsh riêng.
param([Parameter(Mandatory)][int]$TargetPid)
Add-Type -Namespace Win -Name Con -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)] public static extern bool FreeConsole();
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)] public static extern bool AttachConsole(uint pid);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleCtrlHandler(System.IntPtr handler, bool add);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)] public static extern bool GenerateConsoleCtrlEvent(uint evt, uint grp);
'@
[Win.Con]::FreeConsole() | Out-Null
if (-not [Win.Con]::AttachConsole([uint32]$TargetPid)) { Write-Output "ATTACH_FAILED $([Runtime.InteropServices.Marshal]::GetLastWin32Error())"; exit 2 }
[Win.Con]::SetConsoleCtrlHandler([IntPtr]::Zero, $true) | Out-Null   # tiến trình này bỏ qua Ctrl+C
$ok = [Win.Con]::GenerateConsoleCtrlEvent(0, 0)
Start-Sleep -Milliseconds 300
[Win.Con]::FreeConsole() | Out-Null
Write-Output "SENT=$ok"
