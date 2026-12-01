#Requires -Version 5.1
# 使用 Windows 凭据管理器 (cmdkey) 存储 RDP 密码
# 适用于 NLA (authentication level:2) 连接，比 .rdp 文件中的 password 51:b: DPAPI 更可靠

[CmdletBinding()]
param(
    [string]$RdpPath = "E:\__work\__frequently\__ezAICompany\linux\linux_install\dynabook.rdp",
    [string]$Hostname = "192.168.1.123",
    [string]$Username = "yg"
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $RdpPath)) {
    throw "RDP file not found: $RdpPath"
}

# 1. 备份
$backup = "$RdpPath.bak"
Copy-Item -LiteralPath $RdpPath -Destination $backup -Force
Write-Host "[1/4] Backup -> $backup" -ForegroundColor DarkGray

# 2. 移除旧 password 51:b 行（NLA 下无效，反而会干扰 Credential Manager）
$lines = Get-Content -LiteralPath $RdpPath -Encoding Unicode
$before = $lines.Count
$lines = @($lines | Where-Object {
    $_ -notmatch '^\s*password 51:b:' -and
    $_ -notmatch '^\s*promptcredentialonce:' -and
    $_ -notmatch '^\s*prompt for credentials:'
})
Write-Host "[2/4] Removed $($before - $lines.Count) deprecated lines" -ForegroundColor DarkGray

# 追加正确的配置
$lines += 'prompt for credentials:i:0'
$lines += 'promptcredentialonce:i:0'
$output = ($lines -join "`r`n") + "`r`n"
[System.IO.File]::WriteAllText($RdpPath, $output, [System.Text.Encoding]::Unicode)
Write-Host "[3/4] Updated RDP config (NLA mode)" -ForegroundColor DarkGray

# 3. 安全输入密码并存入凭据管理器
$secure = Read-Host -Prompt "[4/4] Enter password for ${Username}@${Hostname}" -AsSecureString
if ($secure.Length -eq 0) { throw "Empty password rejected." }

$ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($secure)
try {
    $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($ptr)
    # 先删除旧凭据（如果存在）
    cmdkey /delete:"TERMSRV/$Hostname" 2>$null | Out-Null
    # 存入新凭据
    cmdkey /generic:"TERMSRV/$Hostname" /user:$Username /pass:$plain
    Write-Host "        Credentials saved to Windows Credential Manager (TERMSRV/$Hostname)" -ForegroundColor Green
}
finally {
    [System.Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($ptr)
}

Write-Host ""
Write-Host "Done. Double-click $RdpPath -- should connect with NO password prompt." -ForegroundColor Cyan
Write-Host "Restore if needed: Copy-Item '$backup' '$RdpPath' -Force"
Write-Host ""
Write-Host "Manual verification:  cmdkey /list  | findstr TERMSRV" -ForegroundColor DarkGray
