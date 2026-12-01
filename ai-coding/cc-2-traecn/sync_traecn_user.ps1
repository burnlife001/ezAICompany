<#
.SYNOPSIS
    用户级 Trae CN 同步：把 ~/.claude 的规则 / 技能 / 命令暴露给 Trae CN 用户目录

.DESCRIPTION
    项目级由 sync_traecn.ps1 负责；本脚本只管用户级：
      ~/.trae-cn/user_rules/*.md → ~/.claude/CLAUDE.md 及其 @ 导入（Trae 不展开 @，逐个挂链接）
      ~/.trae-cn/skills/<name>   → ~/.claude/skills/<name>（逐个技能目录做 junction，只有一层）
      ~/.trae-cn/commands/*.md   → ~/.claude/commands/*.md（源存在时才有）
    hooks 不在这里同步：Trae CN 直接读 ~/.claude/settings.json 的 hooks（见 HOOKS-TRAE-CN-FIX.md）。

    Trae CN 用户级规则目录 = productDataFolderPath(~/.trae-cn) 下的 user_rules/，
    递归扫 .md（源码 MultiRuleService.getUserRules）；同时兼容单文件 user_rules.md。
    全部用链接（不复制），改源文件即生效。
    目标已存在时（实体内容或别的链接）一律警告 + 回车确认后强制替换成链接；
    并清理指向 ~/.claude 的过期链接（只删链接，目标内容不受影响）。

    安全约束：任何情况下都不写入 ~/.claude 内部——文件链接只用符号链接（退回复制），
    不用硬链接（硬链接会写穿到源文件）；替换前若旧链接删不掉就中止，不往活链接里复制。

.EXAMPLE
    .\sync_traecn_user.ps1                # 菜单选择安装目标
    .\sync_traecn_user.ps1 -Target TraeCN # 直接装到 ~/.trae-cn
    .\sync_traecn_user.ps1 -Force         # 不询问，直接替换/清理
#>
param(
    [ValidateSet("Menu", "TraeCN", "Trae", "Both")]
    [string]$Target = "Menu",
    [switch]$Force,
    [switch]$ShowItems,
    [switch]$Pause
)

$ErrorActionPreference = "Stop"
if (-not $HOME) { $HOME = $env:USERPROFILE }   # Windows PowerShell 5.1 没有 $HOME

# ══ 常量 ═══════════════════════════════════════════════════════════════════
$SrcRoot = Join-Path $HOME ".claude"             # 源（用户级 Claude Code 配置）

# 可选安装目标
$TargetRoots = [ordered]@{
    "TraeCN" = Join-Path $HOME ".trae-cn"         # Trae CN
    "Trae"   = Join-Path $HOME ".trae"           # Trae 国际版
}

# ══ 小工具 ════════════════════════════════════════════════════════════════
function Get-LinkTarget([string]$p) {
    $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if ($null -eq $i -or $null -eq $i.LinkType) { return "" }
    return (@($i.Target) -join ";")
}

# 目录链接：junction（不需要提权）
function New-DirLink([string]$dst, [string]$src) {
    try { New-Item -ItemType Junction -Path $dst -Target $src -ErrorAction Stop | Out-Null; return $true }
    catch { return $false }
}

# 文件链接：符号链接 → 复制。绝不用硬链接（硬链接会让写入落到 ~/.claude 源文件上）。
function New-FileLink([string]$dst, [string]$src) {
    # stdin 接空输入：mklink 若需要提权/交互会直接失败返回，不会挂住等回车
    '' | cmd /c mklink "$dst" "$src" 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $dst)) { return "符号链接" }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    return "复制"
}

function Remove-LinkPath([string]$p) {
    # 只删链接本身，绝不碰目标内容：目录链接用 rd（不带 /s，避免跟进目标）
    $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if ($null -eq $i) {
        # 断链：Get-Item 取不到，但 reparse point 还在，rd/del 能删掉它
        cmd /c rd /q "$p" 2>$null | Out-Null
        '' | cmd /c del /f /q "$p" 2>$null | Out-Null
        return
    }
    if ($null -eq $i.LinkType) { Remove-Item -LiteralPath $p -Force -Recurse; return }
    if ($i.PSIsContainer) { cmd /c rd /q "$p" 2>$null | Out-Null }
    else                  { try { [IO.File]::Delete($p) } catch { '' | cmd /c del /f /q "$p" 2>$null | Out-Null } }
}

# 列出目录条目（含断链）：Get-ChildItem -Directory 会漏掉断链，改用文件系统枚举
function Get-DirEntries([string]$dir) {
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    try { return @([IO.Directory]::EnumerateFileSystemEntries($dir)) }
    catch { return @() }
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

# 文件名安全化：Trae 只认小写字母+数字+连字符（不做扩展名剥离，"02.电子工具" 会变成 "02"）
function Get-SafeName([string]$name) {
    $n = $name.ToLowerInvariant()
    $n = $n -replace '[^a-z0-9]+', '-'
    $n = $n -replace '^-+', ''
    $n = $n -replace '-+$', ''
    return $n
}

# 目标已存在（无论是实体内容还是别的链接）→ 一律警告 + 回车确认后替换成链接
function Ensure-Link([string]$dst, [string]$src, [switch]$Dir, [string]$label) {
    $existing = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        if ($null -ne $existing.LinkType) {
            if ((Get-LinkTarget $dst) -eq $src) { return }          # 链接已就位
        } elseif (-not $Dir) {
            # 复制降级的情况：内容一致即视为已就位（保证幂等）
            try {
                if ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -eq
                    (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash) { return }
            } catch { }
        }
        $kind = if ($null -ne $existing.LinkType) { "链接" } else { "实体内容" }
        Write-Warning "$label：目标已存在（$kind），将替换为指向源的链接"
        if (-not $Force) { $null = Read-Host "  回车确认替换（Ctrl+C 取消）" }
        Remove-LinkPath $dst
    }
    # 替换后必须确认旧目标已经没了：否则往活链接里复制会写进源目录
    if (Test-Path -LiteralPath $dst) {
        throw "$label：旧目标没能移除（$dst），已中止，未做任何改动"
    }
    if ($Dir) {
        if (New-DirLink $dst $src) { Write-Host "  链接 $label" }
        else { Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force; Write-Host "  复制 $label（无法建链接）" }
    } else {
        $how = New-FileLink $dst $src
        Write-Host "  $how $label"
    }
}

# ══ 1. 用户级规则：~/.claude/CLAUDE.md + 它的 @ 导入 → user_rules/ ═══════
function Sync-UserRules([string]$destRoot) {
    $rulesDir = Join-Path $destRoot "user_rules"
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null

    $globalMd = Join-Path $SrcRoot "CLAUDE.md"
    $map  = [ordered]@{}
    $seen = @{}
    $i = 0
    if (Test-Path -LiteralPath $globalMd) {
        $map[("{0:00}-{1}.md" -f $i, (Get-SafeName (Split-Path -Leaf $globalMd)))] = $globalMd
        $seen[$globalMd] = $true
        $i++
    }
    # @ 导入按路径排序后编号：新增一条导入不会把后面的编号整体挪位
    foreach ($imp in (Get-AtImports $globalMd | Sort-Object)) {
        if ($seen.ContainsKey($imp)) { continue }
        $seen[$imp] = $true
        $map[("{0:00}-{1}.md" -f $i, (Get-SafeName (Split-Path -Leaf $imp)))] = $imp
        $i++
    }

    foreach ($name in $map.Keys) {
        Ensure-Link (Join-Path $rulesDir $name) $map[$name] -label "规则 $name"
    }
    # 清过期规则（只删指向 ~/.claude 的链接，实体文件不动）
    foreach ($p in Get-DirEntries $rulesDir) {
        $leaf = Split-Path -Leaf $p
        if (-not $leaf.EndsWith(".md") -or $map.Contains($leaf)) { continue }
        if (Test-TargetUnder (Get-LinkTarget $p) $SrcRoot) {
            Remove-LinkPath $p
            Write-Host "  清理旧规则 $leaf"
        }
    }
    return $rulesDir
}

# ══ 2. 用户级技能：逐个技能目录做 junction（Trae 只扫一层） ══════════════
# 链接名 = SKILL.md frontmatter 的 name（Trae 要求 name 与文件夹名一致），
# 没有合法 name 就退回文件夹名（并给出警告：Trae 可能不加载）。
function Get-SkillFrontName([string]$skillMd) {
    try { $lines = Get-Content -LiteralPath $skillMd -TotalCount 100 -Encoding UTF8 -ErrorAction Stop }
    catch { return "" }
    $inFence  = $false
    $inFront  = $false
    foreach ($l in $lines) {
        if ($l -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        if ($l -match '^\s*---\s*$') { if ($inFront) { break }; $inFront = $true; continue }
        if ($inFront -and $l -match '^\s*name:\s*(.+?)\s*$') { return $Matches[1].Trim('"', "'") }
    }
    return ""
}

function Get-SkillPlan([string]$root) {
    $plan = @{}
    # 第一遍：顶层技能（权威版本），同名时优先
    foreach ($d in Get-ChildItem -LiteralPath $root -Force -Directory -ErrorAction SilentlyContinue) {
        if ($d.Name.StartsWith(".")) { continue }
        $md = Join-Path $d.FullName "SKILL.md"
        if (Test-Path -LiteralPath $md) { Add-Skill -dir $d -skillMd $md -plan $plan }
    }
    # 第二遍：嵌套技能（如 __myskills/<分类>/<技能>）
    foreach ($d in Get-ChildItem -LiteralPath $root -Force -Directory -ErrorAction SilentlyContinue) {
        if ($d.Name.StartsWith(".")) { continue }
        Add-SkillDir -dir $d.FullName -depth 1 -plan $plan
    }
    return $plan
}

function Add-Skill([System.IO.DirectoryInfo]$dir, [string]$skillMd, $plan) {
    $raw  = Get-SkillFrontName $skillMd
    $name = if ($raw -and $raw -match '^[A-Za-z0-9][A-Za-z0-9._-]*$') { $raw } else { Get-SafeName $dir.Name }
    if (-not $name) { Write-Warning "  跳过（无法命名）：$($dir.FullName)"; return }
    if (-not ($raw -and $raw -match '^[A-Za-z0-9][A-Za-z0-9._-]*$')) {
        Write-Warning ("  name 不合法，改用文件夹名：{0}（frontmatter name={1}）——Trae 可能不加载" -f $name, $raw)
    }
    if ($plan.Contains($name)) { Write-Warning "  技能名重复，保留先出现的：$name（跳过 $($dir.FullName)）"; return }
    $plan[$name] = $dir.FullName
}

function Add-SkillDir([string]$dir, [int]$depth, $plan) {
    if ($depth -gt 3) { return }
    foreach ($d in Get-ChildItem -LiteralPath $dir -Force -Directory -ErrorAction SilentlyContinue) {
        if ($d.Name.StartsWith(".")) { continue }
        $md = Join-Path $d.FullName "SKILL.md"
        if (Test-Path -LiteralPath $md) { Add-Skill -dir $d -skillMd $md -plan $plan }
        Add-SkillDir -dir $d.FullName -depth ($depth + 1) -plan $plan
    }
}

function Sync-UserSkills([string]$destRoot) {
    $srcSkills = Join-Path $SrcRoot "skills"
    $dstSkills = Join-Path $destRoot "skills"
    if (-not (Test-Path -LiteralPath $srcSkills)) { return $dstSkills }
    New-Item -ItemType Directory -Path $dstSkills -Force | Out-Null

    $plan = Get-SkillPlan $srcSkills

    foreach ($name in ($plan.Keys | Sort-Object)) {
        if ($ShowItems) { Write-Host "  · $name -> $($plan[$name])" }
        Ensure-Link (Join-Path $dstSkills $name) $plan[$name] -Dir -label "技能 $name"
    }
    # 清过期技能链接（只删链接，实体目录不动；断链也一并清掉）
    foreach ($p in Get-DirEntries $dstSkills) {
        $leaf = Split-Path -Leaf $p
        if ($plan.Contains($leaf)) { continue }
        $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($null -ne $i -and $null -eq $i.LinkType) { continue }        # 实体目录，不动
        if ($null -ne $i -and -not (Test-TargetUnder (Get-LinkTarget $p) $SrcRoot)) { continue }
        Remove-LinkPath $p
        Write-Host "  清理旧技能 $leaf"
    }
    return $dstSkills
}

# ══ 3. 用户级命令（slash commands）：源存在时才处理 ═════════════════════
function Sync-UserCommands([string]$destRoot) {
    $srcCmd = Join-Path $SrcRoot "commands"
    $dstCmd = Join-Path $destRoot "commands"
    if (-not (Test-Path -LiteralPath $srcCmd)) { return $dstCmd }
    New-Item -ItemType Directory -Path $dstCmd -Force | Out-Null
    $keep = @{}
    foreach ($f in Get-ChildItem -LiteralPath $srcCmd -Force -File -Filter *.md) {
        $keep[$f.Name] = $f.FullName
        Ensure-Link (Join-Path $dstCmd $f.Name) $f.FullName -label "命令 $($f.Name)"
    }
    foreach ($p in Get-DirEntries $dstCmd) {
        $leaf = Split-Path -Leaf $p
        if (-not $leaf.EndsWith(".md") -or $keep.Contains($leaf)) { continue }
        if (Test-TargetUnder (Get-LinkTarget $p) $SrcRoot) {
            Remove-LinkPath $p
            Write-Host "  清理旧命令 $leaf"
        }
    }
    return $dstCmd
}

# ══ 安装到指定用户目录 ═══════════════════════════════════════════════════
function Install-User([string]$destRoot) {
    Write-Host "`n== $destRoot =="
    $rulesDir  = Sync-UserRules  $destRoot
    $skillsDir = Sync-UserSkills $destRoot
    $cmdDir    = Sync-UserCommands $destRoot

    # 自检
    Write-Host "  --- 自检 ---"
    foreach ($f in Get-ChildItem -LiteralPath $rulesDir -Force -Filter *.md -ErrorAction SilentlyContinue | Sort-Object Name) {
        try { Write-Host ("  OK   rules/{0,-22} {1}" -f $f.Name, (Get-Content -LiteralPath $f.FullName -TotalCount 1 -Encoding UTF8)) }
        catch { Write-Host ("  坏链 rules/{0}" -f $f.Name) }
    }
    $skills = Get-ChildItem -LiteralPath $skillsDir -Force -Directory -ErrorAction SilentlyContinue
    Write-Host ("  skills: {0} 个" -f @($skills).Count)
    foreach ($s in $skills) {
        $skillMd = Join-Path $s.FullName "SKILL.md"
        if (-not (Test-Path -LiteralPath $skillMd)) {
            Write-Warning ("  缺 SKILL.md：{0}" -f $s.Name)
            continue
        }
        $name = Get-SkillFrontName $skillMd
        if (-not $name) { Write-Warning ("  无 name 字段：{0}" -f $s.Name); continue }
        if ($name -ne $s.Name) { Write-Warning ("  名称与文件夹不一致：{0}（frontmatter name={1}）" -f $s.Name, $name) }
    }
    if (Test-Path -LiteralPath $cmdDir) {
        $cmds = Get-ChildItem -LiteralPath $cmdDir -Force -File -Filter *.md -ErrorAction SilentlyContinue
        Write-Host ("  commands: {0} 个" -f @($cmds).Count)
    }
    Write-Host "  提示：Trae CN 需在 设置 → Rules 打开「用户规则」，并在 设置 → 技能 刷新后重开会话"
}

# ══ 菜单 ═══════════════════════════════════════════════════════════════════
function Show-Menu {
    try { Clear-Host } catch { }   # 无控制台句柄时（如重定向输出）忽略
    Write-Host "════════════════════════════════════════════════"
    Write-Host " 用户级 Trae CN 同步 —— 选择安装目标"
    Write-Host "════════════════════════════════════════════════"
    Write-Host "  1) ~/.trae-cn      (Trae CN)"
    Write-Host "  2) ~/.trae         (Trae 国际版)"
    Write-Host "  3) 两个都装"
    Write-Host "  0) exit"
    Write-Host ""
}

$pending = if ($Target -eq "Menu") { @("TraeCN", "Trae") } else { @($Target) }

while ($true) {
    if ($Target -eq "Menu") {
        Show-Menu
        $choice = Read-Host "请选择"
        switch ($choice) {
            "1" { $pending = @("TraeCN") }
            "2" { $pending = @("Trae") }
            "3" { $pending = @("TraeCN", "Trae") }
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
