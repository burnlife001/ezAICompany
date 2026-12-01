<#
.SYNOPSIS
    项目级 CodeBuddy 同步：把 .claude 镜像成 .codebuddy，并把规则挂成 .codebuddy/rules/*.md

.DESCRIPTION
    一份规则源，两条工具链同时生效：
      Claude Code           → 读 .claude/CLAUDE.md（原生支持 @ 导入）
      WorkBuddy / CodeBuddy → 读 .codebuddy/CODEBUDDY.md + .codebuddy/rules/*.md（不展开 @）
    镜像与规则都用符号链接/junction，不复制；改源文件即生效。
    只处理项目级；用户级（~/.claude 的 CLAUDE.md / hooks / skills）由
    sync_codebuddy_user.ps1 负责。

.EXAMPLE
    .\sync_codebuddy.ps1                  # 同步当前项目
    .\sync_codebuddy.ps1 -ShowItems       # 额外打印逐条目明细（排查卡住时用）
    .\sync_codebuddy.ps1 -Force           # 不询问，直接替换
    .\sync_codebuddy.ps1 -Pause           # 仅在自检出现异常时才停留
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
$destDir   = Join-Path $root ".codebuddy"
$rulesDir  = Join-Path $destDir "rules"
$globalMd  = Join-Path $HOME ".claude\CLAUDE.md"     # 用户级全局规则
$projectMd = Join-Path $srcDir "CLAUDE.md"           # 本项目规则（兼取 @ 导入）
$pointerMd = Join-Path $destDir "CODEBUDDY.md"       # CodeBuddy 项目入口
$skipNames = @(".git", "CLAUDE.md", "CODEBUDDY.md")   # 镜像时跳过的条目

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

# ══ 1. 镜像 .claude → .codebuddy ══════════════════════════════════════════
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

# ══ 2. 规则文件 ═══════════════════════════════════════════════════════════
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

# ══ 3. 项目入口索引 ═══════════════════════════════════════════════════════
function Write-Pointer {
    $marker = "由 sync_codebuddy.ps1 维护"
    if (Test-Path -LiteralPath $pointerMd) {
        if ((Get-Item -LiteralPath $pointerMd -Force).LinkType) { Remove-LinkPath $pointerMd }
        elseif ((Get-Content -LiteralPath $pointerMd -TotalCount 1 -Encoding UTF8) -notmatch [regex]::Escape($marker)) {
            Write-Warning "手写文件，不覆盖：$pointerMd"; return
        }
    }
    $content = @'
<!-- 本文件由 sync_codebuddy.ps1 维护（WorkBuddy/CodeBuddy 项目入口）。规则正文不在这里 —— 见 rules/，那是指向源文件的符号链接，改源头即生效。勿手改。 -->
# QP-nano LED 按键模式切换 — 项目入口

两套 AI 工具链读不同的入口，规则源只有一份：

| 工具 | 入口 |
|------|------|
| Claude Code | `.claude/CLAUDE.md`（支持 `@` 导入） |
| WorkBuddy / CodeBuddy | 本文件 + `rules/*.md` |

## 规则文件位置（改这里，不要改链接）

| 序号 | 规则文件 | 源文件 |
|------|----------|--------|
| 00 | `00.global_claude.md` | `~/.claude/CLAUDE.md` |
| 01 | `01.project_claude.md` | `.claude/CLAUDE.md` |
| 02 | `02.shared_rules_all.md` | `../../__shared_docs/shared_rules_all.md` |
| 03 | `03.shared_rules_g0001.md` | `../../__shared_docs/G0001/shared_rules_g0001.md` |

`rules/` 下四个 `.md` 都是符号链接，按 `序号.名称` 排序注入：00 是用户级全局规则，01 是项目规则，02 起是项目规则里的 `@` 导入；改源文件后**新开一个会话**即生效（规则只在会话开始时注入）。

> `rules/`、`agents/`、`skills/` 都是本机生成的链接，**不入库**。新克隆仓库后先跑一次 `.\sync_codebuddy.ps1` 生成；用户级（`~/.claude` 的 CLAUDE.md / hooks / skills）由 `.\sync_codebuddy_user.ps1` 生成。

## 强制约束：交付之前必须/testhw进行测试
'@
    if ((Test-Path -LiteralPath $pointerMd) -and ((Get-Content -LiteralPath $pointerMd -Raw -Encoding UTF8) -eq $content)) { return }  # 没变就不动 mtime
    [IO.File]::WriteAllText($pointerMd, $content, (New-Object Text.UTF8Encoding($false)))
    Write-Host "  入口索引 CODEBUDDY.md"
}

# ══ 主流程 ════════════════════════════════════════════════════════════════
Write-Host "== $destDir =="

Sync-Mirror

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
Write-Pointer
Write-Host "自建完成：新建 $script:created 项，已就位 $script:kept 项"

# ══ 自检：每条规则能否读出首行 ════════════════════════════════════════════
Write-Host "`n===== 自检 ====="
$rules = @(Get-ChildItem -LiteralPath $rulesDir -Force -Filter *.md | Sort-Object Name)
foreach ($f in $rules) {
    try { Write-Host ("  OK   {0,-24} {1}" -f $f.Name, (Get-Content -LiteralPath $f.FullName -TotalCount 1 -Encoding UTF8)) }
    catch { Write-Host ("  坏链 {0,-24}" -f $f.Name) -ForegroundColor Red; $script:bad++ }
}

# 全部正常就直接结束，不停留；有异常才提示并（-Pause 时）停住
if ($script:bad -eq 0) {
    Write-Host "自检通过：$($rules.Count) 条规则全部可读"
} else {
    Write-Host "自检异常：$($script:bad) 项失败" -ForegroundColor Red
    if ($Pause) { Pause }
}
