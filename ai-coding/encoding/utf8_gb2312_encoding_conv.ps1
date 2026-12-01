<#
.SYNOPSIS
    交互式菜单驱动的文本文件编码转换工具 (UTF-8 / GB2312 / GBK)。
.DESCRIPTION
    - 自动探测每个文件的当前编码 (UTF-8 / UTF-8-BOM / GBK)
    - 菜单只选目标编码: UTF-8 / GB2312 / GBK
    - 源编码由探测结果决定, 已为目标编码的文件自动跳过
    - 默认递归子目录, 菜单可切换
    - 操作目录: 脚本所在目录 ($PSScriptRoot)
    - 默认匹配模式 (在文件头部配置): *.c, *.h, *.cpp, *.hpp, *.txt, *.md, *.cs, *.java, *.py, *.js, *.ts, *.json, *.xml, *.html, *.css
    - 旁路模式: 传 -To 直接执行一次转换后退出 (适合 CI/批量)
.NOTES
    修改下方 $script:Patterns 即可调整默认匹配的文件类型。
#>

[CmdletBinding()]
param(
    # 旁路模式: 传了 -To 就直接执行一次转换后退出 (适合 CI/批量)
    [string]$To,
    # ASCII 文件默认跳过, 此开关强制按 ASCII 源转换
    [switch]$ConvertAscii,
    [switch]$Recurse
)

# --- 配置区 (在此调整默认设置) -----------------------------------------------
# 操作目录: 默认脚本所在目录, 不在菜单中暴露
$script:Dir        = $PSScriptRoot
# 匹配的文件模式: 改这里即可
$script:Patterns   = @('*.c','*.h','*.cpp','*.hpp','*.txt','*.md','*.cs','*.java','*.py','*.js','*.ts','*.json','*.xml','*.html','*.css')
# 递归开关初始值: 默认递归, 显式传 -Recurse:$false 可关闭
$script:Recursive  = if ($PSBoundParameters.ContainsKey('Recurse')) { [bool]$Recurse } else { $true }

# --- 编码探测 ---------------------------------------------------------------
# 判断流程:
#   1. BOM 探测 (UTF-8 / UTF-16 LE / UTF-16 BE)
#   2. 严格 UTF-8 字节序列校验:
#      - 通过  => UTF-8 无 BOM (纯 ASCII 也走这里)
#      - 失败且含高位字节 => 当作 GBK (GB2312 的超集)
#   注意: 不能只看"有没有高位字节" —— UTF-8 中文同样全是高位字节,
#   那样会把 UTF-8 无 BOM 文件误判成 GBK 并二次编码成乱码。
function Test-Utf8Bytes {
    # 严格校验字节流是否为合法 UTF-8; 返回是否合法
    param([byte[]]$Bytes)

    $i = 0
    $n = $Bytes.Length
    while ($i -lt $n) {
        $b = $Bytes[$i]
        if ($b -lt 0x80) { $i++; continue }          # ASCII
        elseif ($b -ge 0xC2 -and $b -le 0xDF) { $need = 1 }   # 2 字节序列
        elseif ($b -ge 0xE0 -and $b -le 0xEF) { $need = 2 }   # 3 字节序列
        elseif ($b -ge 0xF0 -and $b -le 0xF4) { $need = 3 }   # 4 字节序列
        else { return $false }                       # 0x80-0xC1 / 0xF5-0xFF 非法

        if ($i + $need -ge $n) { return $false }     # 序列被截断
        for ($k = 1; $k -le $need; $k++) {
            $c = $Bytes[$i + $k]
            if ($c -lt 0x80 -or $c -gt 0xBF) { return $false }  # 非法续字节
        }
        $i += $need + 1
    }
    return $true
}

function Get-DetectedEncoding {
    param([string]$Path)

    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
    } catch {
        return @{ Encoding = 'Unknown'; Reason = "无法读取: $($_.Exception.Message)" }
    }

    if ($bytes.Length -eq 0) {
        return @{ Encoding = 'Empty';  Reason = '文件为空' }
    }
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return @{ Encoding = 'UTF-8-BOM'; Reason = '检测到 UTF-8 BOM (EF BB BF)' }
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return @{ Encoding = 'UTF-16LE';  Reason = '检测到 UTF-16 LE BOM (FF FE)' }
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        return @{ Encoding = 'UTF-16BE';  Reason = '检测到 UTF-16 BE BOM (FE FF)' }
    }

    # 无 BOM: 先做严格 UTF-8 校验, 合法则判 UTF-8 (含纯 ASCII), 否则判 GBK
    if (Test-Utf8Bytes -Bytes $bytes) {
        return @{ Encoding = 'UTF-8'; Reason = '合法 UTF-8 字节序列 (无 BOM)' }
    }
    return @{ Encoding = 'GBK'; Reason = '非合法 UTF-8 且含高位字节, 判定为 GBK (兼容 GB2312)' }
}

# --- 探测结果 -> 真实读码器 (源编码) ---------------------------------------
# 返回 { Encoder; SourceLabel }, 失败时 Encoder=$null
function Get-SourceEncoder {
    param([string]$Detected)

    switch ($Detected) {
        'UTF-8'     { return @{ Encoder = [System.Text.UTF8Encoding]::new($false); SourceLabel = 'UTF-8' } }
        'UTF-8-BOM' { return @{ Encoder = [System.Text.UTF8Encoding]::new($true);  SourceLabel = 'UTF-8-BOM' } }
        'GBK'       { return @{ Encoder = [System.Text.Encoding]::GetEncoding('GBK'); SourceLabel = 'GB2312/GBK' } }
        default     { return @{ Encoder = $null; SourceLabel = $Detected } }
    }
}

# --- 目标编码 -> 写码器 -----------------------------------------------------
function Get-DestEncoder {
    param([string]$To)

    if ($To -eq 'UTF-8') { return [System.Text.UTF8Encoding]::new($false) }
    try   { return [System.Text.Encoding]::GetEncoding($To) }
    catch { throw "不支持的编码: $To" }
}

# --- 已为目标编码的判定 -----------------------------------------------------
# 探测到的编码是否已经等于目标编码 -> 跳过
# 注意: ASCII 文件不算"已是目标编码", 因为纯 ASCII 无法区分原始编码
function Test-AlreadyTarget {
    param([string]$Detected, [string]$To)

    switch ($To) {
        'UTF-8'   { return $Detected -in @('UTF-8','UTF-8-BOM') }
        'GB2312'  { return $Detected -in @('GB2312','GBK') }
        'GBK'     { return $Detected -in @('GB2312','GBK') }
        default   { return $false }
    }
}

# --- 转换核心 ---------------------------------------------------------------
function Convert-Files {
    param(
        [Parameter(Mandatory)] [string]$To,
        [string]$Dir,
        [string[]]$Patterns,
        [bool]$Recursive,
        # 遇到 ASCII 是否强制转换 (默认 No, 跳过)
        [bool]$ConvertAscii = $false
    )

    if (-not (Test-Path -LiteralPath $Dir)) {
        Write-Host "[!] 目录不存在: $Dir" -ForegroundColor Red
        return
    }

    try   { $dstEnc = Get-DestEncoder -To $To }
    catch { Write-Host "[!] $($_.Exception.Message)" -ForegroundColor Red; return }

    # 注: Get-ChildItem -Include 在无 -Recurse 且 path 无通配符时不会生效 (PS 已知坑)
    # 改用 Where-Object 二次过滤, 任意组合都工作
    $gci = @{
        Path         = $Dir
        File         = $true
        ErrorAction  = 'SilentlyContinue'
    }
    if ($Recursive) { $gci.Recurse = $true }
    $files = Get-ChildItem @gci | Where-Object {
        $n = $_.Name
        foreach ($p in $Patterns) { if ($n -like $p) { return $true } }
        return $false
    }
    if (-not $files) {
        Write-Host "[!] 未匹配到文件 (模式: $($Patterns -join ','))" -ForegroundColor Yellow
        return
    }

    Write-Host ("[*] 共匹配 {0} 个文件,目标编码: {1}" -f $files.Count, $To) -ForegroundColor Cyan

    $ok = 0; $fail = 0; $skip = 0; $unsupported = 0
    foreach ($f in $files) {
        try {
            $det = Get-DetectedEncoding -Path $f.FullName

            # 已为目标编码 -> 跳过 (ASCII 看 -ConvertAscii 开关)
            if (Test-AlreadyTarget -Detected $det.Encoding -To $To) {
                Write-Host ("  [SKIP] {0}  (已是 {1})" -f $f.FullName, $det.Encoding) -ForegroundColor DarkGray
                $skip++
                continue
            }

            # ASCII: 不确定原始编码, 默认跳过, 用户可选强制转换
            if ($det.Encoding -eq 'ASCII') {
                if ($ConvertAscii) {
                    Write-Host ("  [ASCII-> {0}] {1}  (按 ASCII 源处理, 转换)" -f $To, $f.FullName) -ForegroundColor Yellow
                    $content = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::ASCII)
                    [System.IO.File]::WriteAllText($f.FullName, $content, $dstEnc)
                    $ok++
                } else {
                    Write-Host ("  [SKIP] {0}  (纯 ASCII, 原始编码无法确定, 需 -ConvertAscii 强制转换)" -f $f.FullName) -ForegroundColor Yellow
                    $skip++
                }
                continue
            }

            # 不支持的探测结果 (UTF-16/Empty/Unknown) -> 跳过
            if ($det.Encoding -in @('UTF-16LE','UTF-16BE','Empty','Unknown')) {
                Write-Host ("  [SKIP] {0}  ({1}, {2})" -f $f.FullName, $det.Encoding, $det.Reason) -ForegroundColor Yellow
                $unsupported++
                continue
            }

            $src = Get-SourceEncoder -Detected $det.Encoding
            if (-not $src.Encoder) {
                Write-Host ("  [SKIP] {0}  (无对应源编码: {1})" -f $f.FullName, $det.Encoding) -ForegroundColor Yellow
                $unsupported++
                continue
            }

            $content = [System.IO.File]::ReadAllText($f.FullName, $src.Encoder)
            [System.IO.File]::WriteAllText($f.FullName, $content, $dstEnc)
            Write-Host ("  [OK]   {0}  ({1} -> {2})" -f $f.FullName, $src.SourceLabel, $To) -ForegroundColor Green
            $ok++
        } catch {
            Write-Host ("  [FAIL] {0}  {1}" -f $f.FullName, $_.Exception.Message) -ForegroundColor Red
            $fail++
        }
    }
    Write-Host ("`n[=] 完成: 成功 {0}  跳过 {1}  不支持 {2}  失败 {3}" -f $ok, $skip, $unsupported, $fail) -ForegroundColor Cyan
}

# --- 菜单渲染 ---------------------------------------------------------------
function Show-Menu {
    Clear-Host
    $bar = '=' * 64
    Write-Host $bar -ForegroundColor Cyan
    Write-Host '          文本文件编码转换工具 (UTF-8 / GB2312 / GBK)' -ForegroundColor Cyan
    Write-Host '                  自动探测源编码 -> 目标编码' -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor Cyan
    Write-Host (" 目录       : {0}" -f $script:Dir)
    Write-Host (" 操作子目录 : {0}" -f $(if ($script:Recursive) {'启用'} else {'禁止'}))
    Write-Host ''
    Write-Host '  1) -> UTF-8'
    Write-Host '  2) -> GB2312/GBK'
    Write-Host ''
    Write-Host '  3) 使能/禁止操作子目录'
    Write-Host ''
    Write-Host '  0) 退出' -ForegroundColor Yellow
    Write-Host $bar -ForegroundColor Cyan
    return (Read-Host '请选择 [0-3]')
}

# --- 旁路: 带 -To 参数直接执行一次转换后退出 ----------------------------------
if ($To) {
    Convert-Files -To $To -Dir $script:Dir -Patterns $script:Patterns -Recursive $script:Recursive -ConvertAscii $ConvertAscii
    return
}

# --- 主循环 -----------------------------------------------------------------
while ($true) {
    $sel = (Show-Menu).Trim().ToUpper()
    switch ($sel) {
        '1' { Convert-Files -To 'UTF-8'   -Dir $script:Dir -Patterns $script:Patterns -Recursive $script:Recursive; Pause }
        '2' { Convert-Files -To 'GBK'     -Dir $script:Dir -Patterns $script:Patterns -Recursive $script:Recursive; Pause }
        '3' { $script:Recursive = -not $script:Recursive }
        '0' { Write-Host 'Bye.' -ForegroundColor Yellow; return }
        default {
            Write-Host "[!] 无效选择: $sel" -ForegroundColor Red
            Pause
        }
    }
}
