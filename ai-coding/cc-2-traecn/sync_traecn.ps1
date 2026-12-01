<#
.SYNOPSIS
    项目级 Trae CN 同步（v2）：把 .claude 镜像成 .trae，技能目录整体链接

.DESCRIPTION
    与 sync_codebuddy.ps1 的唯一区别：skills 不再逐个技能做 junction，
    而是把 .trae/skills 整体做成指向 .claude/skills 的 junction。
    其余行为完全一致：
      Claude Code → 读 .claude/CLAUDE.md（原生支持 @ 导入）
      Trae CN     → 读 .trae/rules/*.md（不展开 @，所以把 @ 导入逐个挂成链接）
    目标目录约定：
      .trae/rules/*.md            项目规则
      .trae/agents/{name}.md      项目子智能体
      .trae/skills/{name}/SKILL.md 项目技能
    整体链接的前提：.claude/skills 本身是实体目录（若它自己是 junction，
    Trae 扫 .trae/skills 时里面的技能会算"二级"而扫不到）。
    镜像与规则都用符号链接/junction，不复制；改源文件即生效。
    只处理项目级；用户级（~/.trae-cn 的 user_rules / agents / skills）不在本脚本范围。

.EXAMPLE
    .\sync_traecn.ps1                   # 同步当前项目
    .\sync_traecn.ps1 -ShowItems        # 额外打印逐条目明细（排查卡住时用）
    .\sync_traecn.ps1 -Force            # 不询问，直接替换
    .\sync_traecn.ps1 -Pause            # 仅在自检出现异常时才停留
#>
param(
    [switch]$Pause,
    [switch]$ShowItems,
    [switch]$Force
)

$ErrorActionPreference = "Stop"

# 异常计数：>0 说明有坏链/降级复制，需要提示并（-Pause 时）停留
$script:bad = 0
# 自建统计：新建 / 已就位，避免“自建阶段没输出”看起来像脚本提前退出
$script:created = 0
$script:kept = 0

# ══ 路径 ═══════════════════════════════════════════════════════════════════
$root      = (Get-Location).Path
$srcDir    = Join-Path $root ".claude"
$destDir   = Join-Path $root ".trae"
$rulesDir  = Join-Path $destDir "rules"
$globalMd  = Join-Path $HOME ".claude\CLAUDE.md"     # 用户级全局规则
$projectMd = Join-Path $srcDir "CLAUDE.md"           # 本项目规则（兼取 @ 导入）
$skipNames = @(".git", "CLAUDE.md", "rules", "skills")   # 镜像时跳过（rules/skills 由本脚本生成）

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
    if ($i.PSIsContainer) { try { [IO.Directory]::Delete($p) } catch { cmd /c rd /q "$p" 2>$null | Out-Null } }
    else                  { try { [IO.File]::Delete($p) }      catch { '' | cmd /c del /f /q "$p" 2>$null | Out-Null } }
}

# 取 @ 导入：只认独占一行的 @路径，跳过代码块
function Get-AtImports([string]$md) {
    if (-not (Test-Path -LiteralPath $md)) { return @() }
    $base  = Split-Path -Parent $md
    $fence = $false
    try { $lines = [IO.File]::ReadAllLines($md, [Text.Encoding]::UTF8) }
    catch { Write-Warning "读不出 @ 导入（跳过该文件）：$md"; return @() }
    foreach ($line in $lines) {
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

# ══ 1. 镜像 .claude → .trae ═════════════════════════════════════════════
# 目标已存在（无论是实体内容还是别的链接）→ 一律警告 + 回车确认后替换成链接
function Ensure-Link([string]$dst, [string]$src, [switch]$Dir, [string]$label) {
    if (Test-Path -LiteralPath $dst) {
        $di = Get-Item -LiteralPath $dst -Force
        if ($null -ne $di.LinkType -and (Get-LinkTarget $dst) -eq $src) { $script:kept++; return }   # 已就位
        $kind = if ($null -ne $di.LinkType) { "链接" } else { "实体内容" }
        Write-Warning "$label：目标已存在（$kind），将替换为指向源的链接"
        if (-not $Force) { $null = Read-Host "  回车确认替换（Ctrl+C 取消）" }
        Remove-LinkPath $dst
    }
    if (New-LinkPath $dst $src -Dir:$Dir) { Write-Host "  链接 $label"; $script:created++ }
    else {
        Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        Write-Host "  复制 $label（无符号链接权限，改源不会自动生效）" -ForegroundColor Yellow
        $script:bad++
    }
}

function Sync-Mirror {
    if (-not (Test-Path -LiteralPath $srcDir)) { Write-Warning "源不存在：$srcDir"; return }
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    foreach ($e in Get-ChildItem -LiteralPath $srcDir -Force) {
        if ($skipNames -contains $e.Name) { continue }
        if ($ShowItems) { Write-Host "  · $($e.Name)" }
        Ensure-Link (Join-Path $destDir $e.Name) $e.FullName -Dir:$e.PSIsContainer -label $e.Name
    }
}

# ══ 2. 技能：整体链接 .trae/skills → .claude/skills ═════════════════════
# v2 与 v1 的唯一区别：不做逐技能 junction，直接整体 junction 一次。
# 前提：.claude/skills 是实体目录（本身是 junction 时，Trae 扫到的技能算二级）。
function Sync-Skills {
    $srcSkills = Join-Path $srcDir "skills"
    $dstSkills = Join-Path $destDir "skills"
    if (-not (Test-Path -LiteralPath $srcSkills)) { return }

    $di = Get-Item -LiteralPath $dstSkills -Force -ErrorAction SilentlyContinue
    if ($null -ne $di) {
        if ($null -ne $di.LinkType -and (Get-LinkTarget $dstSkills) -eq $srcSkills) { $script:kept++; return }  # 已就位
        # 旧的整体链接或 v1 的实体目录（内含逐技能链接）→ 先拆掉
        if ($null -eq $di.LinkType) {
            foreach ($c in Get-ChildItem -LiteralPath $dstSkills -Force) {
                if ($null -ne $c.LinkType) { Remove-LinkPath $c.FullName }   # 只删链接，不动源
            }
        }
        Write-Warning "技能目录：目标已存在，将替换为整体链接"
        if (-not $Force) { $null = Read-Host "  回车确认替换（Ctrl+C 取消）" }
        Remove-LinkPath $dstSkills
    }
    if (New-LinkPath $dstSkills $srcSkills -Dir) { Write-Host "  整体链接 skills"; $script:created++ }
    else {
        Copy-Item -LiteralPath $srcSkills -Destination $dstSkills -Recurse -Force
        Write-Host "  复制 skills（无符号链接权限，改源不会自动生效）" -ForegroundColor Yellow
        $script:bad++
    }
}

# ══ 3. 规则文件 ═══════════════════════════════════════════════════════════
function Sync-Rules($map) {
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
    foreach ($name in $map.Keys) {
        Ensure-Link (Join-Path $rulesDir $name) $map[$name] -label "规则 $name"
    }
    foreach ($f in Get-ChildItem -LiteralPath $rulesDir -Force -Filter *.md) {   # 清过期规则
        if ($map.Contains($f.Name)) { continue }
        Remove-LinkPath $f.FullName
        Write-Host "  清理旧规则 $($f.Name)"
    }
}

# ══ 主流程 ══════════════════════════════════════════════════════════════════
Write-Host "== $destDir =="

Sync-Mirror
Sync-Skills

# 规则顺序：00 全局 → 01 项目 → 02 起是项目 CLAUDE.md 的 @ 导入；同一源文件只挂一次
$map  = [ordered]@{}
$seen = @{}
foreach ($pair in @(@("00.global_claude.md", $globalMd), @("01.project_claude.md", $projectMd))) {
    if (-not (Test-Path -LiteralPath $pair[1]) -or $seen.ContainsKey($pair[1])) { continue }
    $seen[$pair[1]] = $true
    $map[$pair[0]] = $pair[1]
}
$i = $map.Count
foreach ($imp in Get-AtImports $projectMd) {
    if ($seen.ContainsKey($imp)) { continue }
    $seen[$imp] = $true
    $map[("{0:00}.{1}" -f $i, (Split-Path -Leaf $imp))] = $imp
    $i++
}

Sync-Rules $map
Write-Host "自建完成：新建 $script:created 项，已就位 $script:kept 项"

# ══ 自检：每条规则能否读出首行 ════════════════════════════════════════════
Write-Host "`n===== 自检 ====="
$rules = @(Get-ChildItem -LiteralPath $rulesDir -Force -Filter *.md | Sort-Object Name)
foreach ($f in $rules) {
    try { Write-Host ("  OK   {0,-24} {1}" -f $f.Name, (Get-Content -LiteralPath $f.FullName -TotalCount 1 -Encoding UTF8)) }
    catch { Write-Host ("  坏链 {0,-24}" -f $f.Name) -ForegroundColor Red; $script:bad++ }
}
# Trae 原生发现面：子智能体与技能各看一眼
$agentsMd = Get-ChildItem -LiteralPath (Join-Path $destDir "agents") -Force -Filter *.md -ErrorAction SilentlyContinue
Write-Host ("  agents: {0} 个（{1}）" -f @($agentsMd).Count, (($agentsMd | ForEach-Object Name) -join ", "))
$skillDirs = Get-ChildItem -LiteralPath (Join-Path $destDir "skills") -Force -Directory -ErrorAction SilentlyContinue
Write-Host ("  skills: {0} 个（{1}）" -f @($skillDirs).Count, (($skillDirs | ForEach-Object Name) -join ", "))

# 全部正常就直接结束，不停留；有异常才提示并（-Pause 时）停住
if ($script:bad -eq 0) {
    Write-Host "自检通过：$($rules.Count) 条规则全部可读"
} else {
    Write-Host "自检异常：$($script:bad) 项失败" -ForegroundColor Red
    if ($Pause) { Pause }
}
