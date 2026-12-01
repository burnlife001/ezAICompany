param(
    [switch]$NoPause,
    [string]$SettingsPath = (Join-Path $env:APPDATA 'Code/User/settings.json')
)

$ErrorActionPreference = 'Stop'

$utf8 = 'utf8'
$gb2312 = 'gb2312'

if (-not (Test-Path -LiteralPath $SettingsPath)) {
    throw "VSCode 用户设置文件不存在: $SettingsPath"
}

function Get-CurrentEncoding {
    $text = [IO.File]::ReadAllText($SettingsPath)
    $m = [regex]::Match($text, '"files\.encoding"\s*:\s*"([^"]+)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return $utf8
}

function Set-CurrentEncoding([string]$value) {
    $text = [IO.File]::ReadAllText($SettingsPath)
    $pattern = '"files\.encoding"\s*:\s*"[^"]*"'
    if ([regex]::IsMatch($text, $pattern)) {
        $text = [regex]::Replace($text, $pattern, '"files.encoding": "' + $value + '"', 1)
    } else {
        $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $m = [regex]::Match($text, '\{(\s*)')
        if (-not $m.Success) { throw 'settings.json 不是 JSON 对象' }
        $lead = $m.Groups[1].Value
        $indent = if ($lead -match '([ \t]*)$') { $Matches[1] } else { '    ' }
        if ($lead -notmatch '[\r\n]') { $indent = '    ' }
        $pos = $m.Index + $m.Length
        $isEmpty = $text.Substring($pos).TrimStart().StartsWith('}')
        $entry = '"files.encoding": "' + $value + '"'
        if (-not $isEmpty) { $entry += ',' }
        if ($isEmpty) {
            $insert = '{' + $nl + $indent + $entry + $nl + '}'
        } else {
            $insert = '{' + $nl + $indent + $entry + $nl + $indent
        }
        $text = $text.Substring(0, $m.Index) + $insert + $text.Substring($pos)
    }
    [IO.File]::WriteAllText($SettingsPath, $text, (New-Object System.Text.UTF8Encoding($false)))
}

while ($true) {
    Clear-Host
    $current = Get-CurrentEncoding
    Write-Host 'vscode encoding quick switching' -ForegroundColor Cyan
    Write-Host '----------------------------------------' -ForegroundColor DarkCyan
    Write-Host '1. ' -NoNewline -ForegroundColor Cyan
    Write-Host 'Files: Encoding = utf-8  ' -NoNewline
    if ($current -eq $utf8) { Write-Host '[current]' -ForegroundColor Green } else { Write-Host '' }
    Write-Host '2. ' -NoNewline -ForegroundColor Cyan
    Write-Host 'Files: Encoding = gb2312' -NoNewline
    if ($current -eq $gb2312) { Write-Host ' [current]' -ForegroundColor Green } else { Write-Host '' }
    Write-Host '0. Exit' -ForegroundColor DarkGray
    Write-Host '----------------------------------------' -ForegroundColor DarkCyan
    $choice = (Read-Host 'select an option').Trim()

    if ($choice -eq '0') { break }
    if ($choice -eq '1') { Set-CurrentEncoding $utf8; Write-Host 'switched to utf-8' -ForegroundColor Green }
    elseif ($choice -eq '2') { Set-CurrentEncoding $gb2312; Write-Host 'switched to gb2312' -ForegroundColor Green }
    else { Write-Host 'invalid option' -ForegroundColor Red }

    if (-not $NoPause -and [Environment]::UserInteractive) {
        [void](Read-Host 'press Enter to continue')
    }
}
