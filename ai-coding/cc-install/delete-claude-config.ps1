# clean-clause-config.ps1
# 删除全局 Claude 配置文件

$ErrorActionPreference = 'Continue'

$files = @(
    "$env:USERPROFILE\.claude.json",
    "$env:USERPROFILE\.claude\settings.json"
)

foreach ($f in $files) {
    if (Test-Path $f) {
        Write-Host "Deleting: $f" -ForegroundColor Yellow
        Remove-Item $f -Force
    } else {
        Write-Host "Skip (not found): $f" -ForegroundColor Gray
    }
}

Write-Host "Done." -ForegroundColor Green

Pause
