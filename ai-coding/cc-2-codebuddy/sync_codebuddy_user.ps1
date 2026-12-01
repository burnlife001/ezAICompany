<#
.SYNOPSIS
    用户级 CodeBuddy 同步：把 ~/.claude 的 hooks / skills 暴露给 CodeBuddy 用户目录

.DESCRIPTION
    项目级规则由 sync_codebuddy.ps1 负责；本脚本只管用户级：
      <目标>/hooks        → ~/.claude/hooks
      <目标>/skills       → ~/.claude/skills
      <目标>/CODEBUDDY.md → ~/.claude/CLAUDE.md（CodeBuddy 用户级入口）
      <目标>/rules/00.RTK.md → 全局 CLAUDE.md 的 @ 导入
    全部用链接（不复制）。目标已存在时（实体内容或别的链接）一律警告 + 回车确认后
    强制替换成链接；并清理目标目录下多余的 ~/.claude 链接
    （会话历史、备份、plans 等运行时数据对 CodeBuddy 无用）。

.EXAMPLE
    .\sync_codebuddy_user.ps1                    # 菜单选择安装目标
    .\sync_codebuddy_user.ps1 -Target CodeBuddy  # 直接装到 ~/.codebuddy
    .\sync_codebuddy_user.ps1 -Target Both        # 两个目录都装
    .\sync_codebuddy_user.ps1 -Force             # 不询问，直接替换/清理
#>
param(
    [ValidateSet("Menu", "CodeBuddy", "CodeBuddyCN", "Both")]
    [string]$Target = "Menu",
    [switch]$Force,
    [switch]$ShowItems,
    [switch]$Pause
)

$ErrorActionPreference = "Stop"

# ══ 常量 ═══════════════════════════════════════════════════════════════════
$SrcRoot = Join-Path $HOME ".claude"             # 源（用户级 Claude Code 配置）

# 可选安装目标
$TargetRoots = [ordered]@{
    "CodeBuddy"   = Join-Path $HOME ".codebuddy"      # CodeBuddy
    "CodeBuddyCN" = Join-Path $HOME ".codebuddycn"    # CodeBuddy CN
}

# 固定项 + 用户级入口（CodeBuddy 读 <目标>/CODEBUDDY.md）
$Managed = [ordered]@{
    "hooks"        = Join-Path $SrcRoot "hooks"
    "skills"       = Join-Path $SrcRoot "skills"
    "CODEBUDDY.md" = Join-Path $SrcRoot "CLAUDE.md"
}

# ══ 小工具 ════════════════════════════════════════════════════════════════
function Get-LinkTarget([string]$p) {
    $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if ($null -eq $i -or $null -eq $i.LinkType) { return "" }
    return (@($i.Target) -join ";")
}

function New-LinkPath([string]$dst, [string]$src, [switch]$Dir) {
    if ($Dir) {
        try { New-Item -ItemType Junction -Path $dst -Target $src -ErrorAction Stop | Out-Null; return $true }
        catch { return $false }
    }
    # stdin 接空输入：mklink 若需要提权/交互会直接失败返回，不会挂住等回车
    '' | cmd /c mklink "$dst" "$src" 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $dst))
}

function Remove-LinkPath([string]$p) {
    # 只删链接本身，绝不碰目标内容：目录链接用 rd（不带 /s，避免跟进目标）
    $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if ($null -eq $i) { return }
    if ($null -eq $i.LinkType) { Remove-Item -LiteralPath $p -Force -Recurse; return }
    if ($i.PSIsContainer) { cmd /c rd /q "$p" 2>$null | Out-Null }
    else                  { try { [IO.File]::Delete($p) } catch { '' | cmd /c del /f /q "$p" 2>$null | Out-Null } }
}

# 目标是否落在 $SrcRoot 之下（按解析后的绝对路径比较）
function Test-TargetUnder([string]$target, [string]$root) {
    if (-not $target) { return $false }
    $t = $target -split ";" | Select-Object -First 1
    if (-not [IO.Path]::IsPathRooted($t)) { return $false }
    try { $t = [IO.Path]::GetFullPath($t) } catch { return $false }
    $r = [IO.Path]::GetFullPath($root)
    return $t.StartsWith($r.TrimEnd("\") + "\", [StringComparison]::OrdinalIgnoreCase)
}

# 取 @ 导入：只认独占一行的 @路径，跳过代码块
function Get-AtImports([string]$md) {
    if (-not (Test-Path -LiteralPath $md)) { return @() }
    $base  = Split-Path -Parent $md
    $fence = $false
    foreach ($line in [IO.File]::ReadAllLines($md, [Text.Encoding]::UTF8)) {
        if ($line -match '^\s*(```|~~~)') { $fence = -not $fence; continue }
        if ($fence -or $line -notmatch '^\s*@(\S+)\s*$') { continue }
        $raw = $Matches[1].Trim('"', "'")
        $p   = if ($raw -like "~*") { Join-Path $HOME $raw.Substring(1).TrimStart("/", "\") }
               elseif ([IO.Path]::IsPathRooted($raw)) { $raw }
               else { Join-Path $base $raw }
        $full = [IO.Path]::GetFullPath($p)
        if (Test-Path -LiteralPath $full) { $full }
    }
}

# 目标已存在（无论是实体内容还是别的链接）→ 一律警告 + 回车确认后替换成链接
function Ensure-Link([string]$dst, [string]$src, [switch]$Dir, [string]$label) {
    if (Test-Path -LiteralPath $dst) {
        $di = Get-Item -LiteralPath $dst -Force
        if ($null -ne $di.LinkType -and (Get-LinkTarget $dst) -eq $src) { return }   # 已就位
        $kind = if ($null -ne $di.LinkType) { "链接" } else { "实体内容" }
        Write-Warning "$label：目标已存在（$kind），将替换为指向源的链接"
        if (-not $Force) { $null = Read-Host "  回车确认替换（Ctrl+C 取消）" }
        Remove-LinkPath $dst
    }
    if (New-LinkPath $dst $src -Dir:$Dir) { Write-Host "  链接 $label" }
    else {
        # 旧目标没删干净时不能复制：往活链接里复制会写进源目录
        if (Test-Path -LiteralPath $dst) { throw "$label：旧目标没能移除（$dst），已中止，未做任何改动" }
        Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        Write-Host "  复制 $label（无符号链接权限）"
    }
}

# ══ 安装到指定用户目录 ═══════════════════════════════════════════════════
function Install-User([string]$destRoot) {
    $rulesDir = Join-Path $destRoot "rules"
    New-Item -ItemType Directory -Path $destRoot -Force | Out-Null
    Write-Host "`n== $destRoot =="

    # 1. 固定项 + 用户级入口
    foreach ($name in $Managed.Keys) {
        $src = $Managed[$name]
        if (-not (Test-Path -LiteralPath $src)) { Write-Warning "源不存在，跳过：$src"; continue }
        $isDir = (Get-Item -LiteralPath $src -Force).PSIsContainer
        Ensure-Link (Join-Path $destRoot $name) $src -Dir:$isDir -label $name
    }

    # 2. 规则文件（全局 CLAUDE.md 的 @ 导入，CodeBuddy 不展开 @）
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
    $map  = [ordered]@{}
    $seen = @{}
    $i = 0
    foreach ($imp in Get-AtImports (Join-Path $SrcRoot "CLAUDE.md")) {
        if ($seen.ContainsKey($imp)) { continue }
        $seen[$imp] = $true
        $map[("{0:00}.{1}" -f $i, (Split-Path -Leaf $imp))] = $imp
        $i++
    }
    foreach ($name in $map.Keys) {
        Ensure-Link (Join-Path $rulesDir $name) $map[$name] -label "规则 $name"
    }
    foreach ($f in Get-ChildItem -LiteralPath $rulesDir -Force -Filter *.md) {   # 清过期规则
        if ($map.Contains($f.Name)) { continue }
        if ($null -ne $f.LinkType) { Remove-LinkPath $f.FullName; Write-Host "  清理旧规则 $($f.Name)" }
    }

    # 3. 清理多余的 ~/.claude 链接（只删链接，目标内容不受影响）
    $stale = @()
    foreach ($e in Get-ChildItem -LiteralPath $destRoot -Force) {
        if ($Managed.Contains($e.Name) -or $e.Name -eq "rules") { continue }
        if ($null -eq $e.LinkType) { continue }
        if (-not (Test-TargetUnder (Get-LinkTarget $e.FullName) $SrcRoot)) { continue }
        $stale += $e.FullName
    }
    if ($stale.Count) {
        Write-Warning "清理 $($stale.Count) 个指向 ~/.claude 的多余链接（只删链接，目标内容不受影响）"
        foreach ($p in $stale) { Write-Host "  · $(Split-Path -Leaf $p)" }
        if (-not $Force) { $null = Read-Host "  回车确认清理（Ctrl+C 取消）" }
        foreach ($p in $stale) { Remove-LinkPath $p; Write-Host "  清理 $(Split-Path -Leaf $p)" }
    }

    # 4. 自检
    Write-Host "  --- 自检 ---"
    foreach ($name in $Managed.Keys) {
        $dst = Join-Path $destRoot $name
        if (Test-Path -LiteralPath $dst) { Write-Host ("  OK   {0,-14} -> {1}" -f $name, (Get-LinkTarget $dst)) }
        else { Write-Host ("  缺失 {0,-14}" -f $name) }
    }
    foreach ($f in Get-ChildItem -LiteralPath $rulesDir -Force | Sort-Object Name) {
        Write-Host ("  OK   rules/{0,-18} -> {1}" -f $f.Name, (Get-LinkTarget $f.FullName))
    }
}

# ══ 菜单 ═══════════════════════════════════════════════════════════════════
function Show-Menu {
    try { Clear-Host } catch { }   # 无控制台句柄时（如重定向输出）忽略
    Write-Host "════════════════════════════════════════════════"
    Write-Host " 用户级 CodeBuddy 同步 —— 选择安装目标"
    Write-Host "════════════════════════════════════════════════"
    Write-Host "  1) ~/.codebuddy      (CodeBuddy)"
    Write-Host "  2) ~/.codebuddycn    (CodeBuddy CN)"
    Write-Host "  3) 两个都装"
    Write-Host "  0) exit"
    Write-Host ""
}

$pending = if ($Target -eq "Menu") { @("CodeBuddy", "CodeBuddyCN") } else { @($Target) }

while ($true) {
    if ($Target -eq "Menu") {
        Show-Menu
        $choice = Read-Host "请选择"
        switch ($choice) {
            "1" { $pending = @("CodeBuddy") }
            "2" { $pending = @("CodeBuddyCN") }
            "3" { $pending = @("CodeBuddy", "CodeBuddyCN") }
            "0" { break }
            default { Write-Warning "无效选项：$choice"; continue }
        }
        if ($choice -eq "0") { break }
    }
    foreach ($t in $pending) {
        if ($t -eq "Both") { foreach ($k in $TargetRoots.Keys) { Install-User $TargetRoots[$k] }; break }
        Install-User $TargetRoots[$t]
    }
    if ($Target -ne "Menu") { break }
    if (-not $Pause) { try { $null = Read-Host "`n回车返回菜单" } catch { break } }
}

# ══ 结束：暂停让结果留在屏幕上 ═══════════════════════════════════════════
Write-Host "`n完成。按回车退出…"
try { $null = Read-Host } catch { }
