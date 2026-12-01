# paperclip-fix-mojibake.ps1
# 落地 Paperclip agent 中文乱码的"环境层"修复。
#
# 根因:Paperclip 的 agent (ccc -> claude) 跑起来后,agent 内部如果用 Python
# 调 Paperclip API (评论/状态/审批),Windows 子进程按 locale cp936 (GBK)
# 解码 UTF-8 字节,产生乱码,最终落进 issue / comment。
# 修复:在用户级环境变量里写 PYTHONUTF8=1 + PYTHONIOENCODING=utf-8,
# 所有新启动的 Python 进程默认 UTF-8。ccc 的 strippedAnthropicEnv 不剥这俩,
# 一路透传到 agent 的子 Python。
#
# 落地位置:<本机用户级 env>。需要重启 Paperclip (pnpm dev) 才能生效。
#
# 幂等:可重复运行,会报告旧值/新值。
# 不需要 admin (User scope)。
# 编码:UTF-8 LF (pwsh 7+ 直读)。运行前如被改过行尾,pwsh 仍能解析。
#
# 用途:交互式运行(直接在 PowerShell 窗口里 .\paperclip-fix-mojibake.ps1),
# 屏幕上看输出、确认提示、重启 Paperclip。不建议把本脚本管道重定向到文件
# ——pwsh 在中文 Windows 上 Write-Host 经管道是 cp936 字节,落盘会 mojibake。

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$vars = @{
    'PYTHONUTF8'       = '1'
    'PYTHONIOENCODING' = 'utf-8'
}

function Write-Section([string]$title) {
    Write-Host ''
    Write-Host ('=' * 60)
    Write-Host $title
    Write-Host ('=' * 60)
}

Write-Section 'paperclip-fix-mojibake: 用户级环境变量'

$changed = $false
foreach ($name in $vars.Keys) {
    $target = $vars[$name]
    $current = [Environment]::GetEnvironmentVariable($name, 'User')
    if ($current -eq $target) {
        Write-Host ("[skip] {0,-18} = {1} (已为目标值)" -f $name, $current)
        continue
    }
    [Environment]::SetEnvironmentVariable($name, $target, 'User')
    $changed = $true
    if ([string]::IsNullOrEmpty($current)) {
        Write-Host ("[set ] {0,-18} = {1}   (之前未设置)" -f $name, $target) -ForegroundColor Green
    } else {
        Write-Host ("[set ] {0,-18} = {1}   (旧值: {2})" -f $name, $target, $current) -ForegroundColor Green
    }
}

if (-not $changed) {
    Write-Host ''
    Write-Host '无需修改,环境变量已是目标值。' -ForegroundColor Cyan
}

Write-Section '当前用户级 env (验证)'
foreach ($name in $vars.Keys) {
    $v = [Environment]::GetEnvironmentVariable($name, 'User')
    Write-Host ("  {0,-18} = {1}" -f $name, ($v ?? '<未设置>'))
}

Write-Section 'Paperclip 进程检测'
$listeners = Get-NetTCPConnection -State Listen -LocalPort 3100 -ErrorAction SilentlyContinue
if ($listeners) {
    $pids = $listeners | ForEach-Object { $_.OwningProcess } | Sort-Object -Unique
    $names = ($pids | ForEach-Object { (Get-Process -Id $_ -ErrorAction SilentlyContinue).ProcessName }) | Sort-Object -Unique
    Write-Host ("!! 端口 3100 正在被以下进程占用: {0}" -f ($names -join ', ')) -ForegroundColor Yellow
    Write-Host '   新环境变量只在进程启动时读取。' -ForegroundColor Yellow
    Write-Host '   重启 Paperclip 让新 env 生效:' -ForegroundColor Yellow
    Write-Host '     1) 在跑 pnpm dev 的终端 Ctrl+C 停掉' -ForegroundColor Yellow
    Write-Host '     2) 重新 pnpm dev' -ForegroundColor Yellow
} else {
    Write-Host '未检测到监听 3100 的进程,环境变量会被下一个 Paperclip 进程继承。' -ForegroundColor Cyan
}

Write-Section '重启后验证 (新开一个 PowerShell 窗口,运行)'
Write-Host '  python -c "import sys; print(sys.getfilesystemencoding(), sys.stdout.encoding)"'
Write-Host '预期：utf-8 utf-8'
Write-Section '重启paperclip网关验证'

Pause
