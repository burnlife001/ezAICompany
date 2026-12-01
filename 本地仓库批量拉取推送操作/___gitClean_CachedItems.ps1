# Clean-CachedItems.ps1
# 取消跟踪已 add 的错误文件 (保留工作区文件)
# 用法: pwsh ./___gitClean_CachedItems.ps1 [-Path .] [-Pattern "*.env"] [-DryRun] [-Force]

[CmdletBinding()]
param(
    [string]$Path = ".",
    [string[]]$Pattern,
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# 控制台按 UTF-8 输出: 否则 GBK 代码页的终端会把中文路径显示成乱码,
# 读到的字符串也已经是坏的(见 Invoke-GitUtf8 的说明)。
try { [Console]::OutputEncoding = $Utf8NoBom } catch { }

function Step($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function OK($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[-] $m" -ForegroundColor Red; exit 1 }

# 统一用 Process 捕获 git 输出。
# 为什么不用 `& git ...`: PowerShell 按 [Console]::OutputEncoding 解码原生进程 stdout,
# 在 GBK(936) 控制台上会把 git 的 UTF-8 字节流误解码成乱码,
# 中文文件名(如 技能亮点.md) 会被写成坏字节, git rm 报
# "pathspec ... did not match any files"。这里强制以 UTF-8 解码, 与控制台代码页无关。
function Invoke-GitUtf8 {
    param([string[]]$GitArgs)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    foreach ($a in $GitArgs) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = $Utf8NoBom
    $psi.StandardErrorEncoding = $Utf8NoBom
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return [pscustomobject]@{ Out = $stdout; Err = $stderr; Code = $p.ExitCode }
}

# 1. 校验 git 仓库
Step "Resolving repo root from: $Path"
$r = Invoke-GitUtf8 @('-C', $Path, 'rev-parse', '--show-toplevel')
if ($r.Code -ne 0 -or -not $r.Out.Trim()) { Die "Not a git repo: $Path" }
$repoRoot = $r.Out.Trim()
$r = Invoke-GitUtf8 @('-C', $repoRoot, 'rev-parse', '--is-inside-work-tree')
if ($r.Out.Trim() -ne 'true') { Die "Bare repo not supported: $repoRoot" }
OK "Repo: $repoRoot"

# 2. 收集"已跟踪但应被忽略"的文件 (核心)
#    git ls-files -c 已跟踪 + --ignored --exclude-standard 命中 .gitignore
#    -z 用 NUL 分隔, 路径不转义、不换行
Step "Scanning tracked-but-ignored files via `git ls-files -c --ignored --exclude-standard`..."
$r = Invoke-GitUtf8 @('-C', $repoRoot, '-c', 'core.quotePath=false', 'ls-files', '-c', '--ignored', '--exclude-standard', '-z')
$autoTrashed = @($r.Out -split "`0" | Where-Object { $_ })
OK "Auto-detected (matched by .gitignore): $($autoTrashed.Count) entries"

# 3. 自定义 Pattern (用户额外指定)
$customTrashed = @()
if ($Pattern) {
    Step "Applying custom patterns: $($Pattern -join ', ')"
    foreach ($p in $Pattern) {
        $r = Invoke-GitUtf8 @('-C', $repoRoot, '-c', 'core.quotePath=false', 'ls-files', '-z', $p)
        $customTrashed += @($r.Out -split "`0" | Where-Object { $_ })
    }
    $customTrashed = @($customTrashed | Sort-Object -Unique)
    OK "Pattern-matched: $($customTrashed.Count) entries"
}

# 4. 去重并转为相对路径
$allFiles = @(@($autoTrashed + $customTrashed) | Sort-Object -Unique | Where-Object { $_ })
if ($allFiles.Count -eq 0) {
    OK "Nothing to clean. Repo is already tidy."
    exit 0
}

# 5. 报告 + 体积统计
Step "Files staged for `git rm --cached`:"
$totalSize = 0L
foreach ($f in $allFiles) {
    $full = Join-Path $repoRoot $f
    if (Test-Path -LiteralPath $full) {
        $size = (Get-Item -LiteralPath $full -Force).Length
        $totalSize += $size
        Write-Host ("    {0,-10}  {1}" -f ("$([math]::Round($size/1KB,1))KB"), $f)
    } else {
        Write-Host ("    {0,-10}  {1}" -f "?", $f)
    }
}
$sizeStr = "{0:N1} MB" -f ($totalSize / 1MB)
OK ("Total: {0} files / {1}" -f $allFiles.Count, $sizeStr)

# 6. 二次确认
$verb = if ($DryRun) { "DRY-RUN" } else { "REMOVE FROM INDEX" }
if (-not $Force) {
    $ans = Read-Host "`nConfirm $verb? (y/n)"
    if ($ans -ne 'y') { Warn "Aborted by user."; exit 0 }
}

# 7. 执行
#    用 --pathspec-from-file (NUL 分隔) 而非命令行传参:
#    - 规避 Windows 命令行长度上限
#    - 非 ASCII 路径不经 shell 引号, 不会变成 C 转义串
#    :(literal) 前缀关闭 pathspec 魔法字符(* ? [)解释
#    文件以 UTF-8 无 BOM 写出: git 按字节匹配 index 中的 UTF-8 路径
$specFile = Join-Path ([System.IO.Path]::GetTempPath()) ("gitspec_{0}.nul" -f [guid]::NewGuid().ToString('N'))
$payload = ($allFiles | ForEach-Object { ":(literal)$_" }) -join "`0"
[System.IO.File]::WriteAllText($specFile, $payload + "`0", $Utf8NoBom)

try {
    $rmArgs = @('-C', $repoRoot, 'rm', '-r', '--cached', "--pathspec-from-file=$specFile", '--pathspec-file-nul')
    if ($DryRun) {
        Step "[DRY-RUN] Would run: git rm -r --cached --pathspec-from-file=<tmp>"
        $r = Invoke-GitUtf8 ($rmArgs + @('--dry-run'))
        Write-Host $r.Out
        if ($r.Code -ne 0) { Write-Host $r.Err; Die "git rm --dry-run failed with exit $($r.Code)" }
    } else {
        Step "Running: git rm -r --cached --pathspec-from-file=<tmp>"
        $r = Invoke-GitUtf8 $rmArgs
        if ($r.Code -ne 0) { Write-Host $r.Err; Die "git rm failed with exit $($r.Code)" }
        OK "Removed from index. Working-tree files UNTOUCHED."

        # 8. 收尾提示
        Warn "Next steps:"
        Write-Host "    1. Make sure these patterns are in .gitignore"
        Write-Host "    2. git commit -m 'chore: untrack <reason>'"
        Write-Host "    3. (optional) git gc --prune=now to reclaim disk"
    }
} finally {
    Remove-Item -LiteralPath $specFile -Force -ErrorAction SilentlyContinue
}
