# Paperclip NPM Bridge (Windows PowerShell)
# Run this script from Windows PowerShell 7 to control the Paperclip server inside WSL.
#
# Usage:
#   .\paperclip-npm-bridge.ps1              # Interactive menu
#   .\paperclip-npm-bridge.ps1 start        # One-shot command
#   .\paperclip-npm-bridge.ps1 status       # One-shot command
#
# Requirements: WSL (Ubuntu 24.04), Node.js 20+, npm global paperclipai

#requires -Version 7

param(
    [Parameter(Mandatory = $false)]
    [string]$Command
)

$ErrorActionPreference = "Stop"

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
$global:ManagerScript = "/home/yg/paperclip-npm-manager.sh"
$global:ServerPort = 3100
$global:UiUrl = "http://127.0.0.1:$global:ServerPort"

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
function Write-Banner {
    $isRunning = Test-ServerRunning
    if ($isRunning) {
        $statusText = "RUNNING"
        $statusColor = "Green"
    } else {
        $statusText = "STOPPED"
        $statusColor = "Red"
    }

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Paperclip Bridge (Windows <-> WSL)      " -ForegroundColor Cyan
    Write-Host "  Status: $statusText                        " -ForegroundColor $statusColor
    Write-Host "  UI:     $global:UiUrl                 " -ForegroundColor DarkGray
    Write-Host "  Mode:   npm (paperclipai CLI)         " -ForegroundColor DarkGray
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}

function Write-Menu {
    Write-Host "  [1] Start Server        - paperclipai run (background)" -ForegroundColor Cyan
    Write-Host "  [2] Stop Server         - gracefully stop Paperclip" -ForegroundColor Cyan
    Write-Host "  [3] Restart Server      - stop then start" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [4] Check Status        - show running state + port info" -ForegroundColor Yellow
    Write-Host "  [5] Run Doctor          - paperclipai doctor (diagnostics)" -ForegroundColor Yellow
    Write-Host "  [6] Configure           - paperclipai configure (edit settings)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  [7] Backup Data         - stop, tar.gz ~/.paperclip/, restart" -ForegroundColor Green
    Write-Host "  [8] Restore Data        - pick a backup to restore" -ForegroundColor Green
    Write-Host ""
    Write-Host "  [9] First-Time Setup    - paperclipai onboard --yes" -ForegroundColor DarkYellow
    Write-Host "  [U] Upgrade Package     - npm update -g paperclipai" -ForegroundColor DarkYellow
    Write-Host "  [L] View Server Logs    - tail -f paperclip-server.log" -ForegroundColor DarkYellow
    Write-Host ""
    Write-Host "  [R] Install/Reinstall   - npm install -g paperclipai" -ForegroundColor Magenta
    Write-Host "  [D] Uninstall All       - stop + npm uninstall + delete data" -ForegroundColor Red
    Write-Host ""
    Write-Host "  [0] Exit                - quit menu" -ForegroundColor Gray
    Write-Host ""
}

function Sync-ManagerScript {
    $localScript = Join-Path $PSScriptRoot "paperclip-npm-manager.sh"

    if (-not (Test-Path $localScript)) {
        Write-Host "[Sync] Local manager script not found, skipping sync." -ForegroundColor Yellow
        return
    }

    $localHash = (Get-FileHash -Path $localScript -Algorithm MD5).Hash

    $wslHash = wsl.exe bash -c "test -f '$global:ManagerScript' && md5sum '$global:ManagerScript' | cut -d' ' -f1 || echo ''"
    $wslHash = $wslHash.Trim()

    if ($localHash -ne $wslHash) {
        $reason = if ($wslHash -eq '') { "missing in WSL" } else { "MD5 differs" }
        Write-Host "[Sync] Manager script $reason. Copying update..." -ForegroundColor Yellow
        $wslSourcePath = $localScript -replace '\\', '/' -replace '^([A-Z]):', { '/mnt/' + $_.Groups[1].Value.ToLower() }
        wsl.exe cp "$wslSourcePath" "$global:ManagerScript"
        wsl.exe chmod +x "$global:ManagerScript"
        Write-Host "[Sync] Manager script synced to WSL." -ForegroundColor Green
    }
}

function Invoke-WslScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Action,

        [Parameter(Mandatory = $false)]
        [string]$ExtraArgs = ""
    )

    Sync-ManagerScript

    $fullCmd = "bash $global:ManagerScript $Action $ExtraArgs"
    Write-Host "[WSL] $fullCmd" -ForegroundColor DarkGray
    wsl bash -c "$fullCmd"
}

function Test-ServerRunning {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $connect = $tcp.BeginConnect("127.0.0.1", $global:ServerPort, $null, $null)
        $wait = $connect.AsyncWaitHandle.WaitOne(200, $false)
        if (-not $wait) { $tcp.Close(); return $false }
        $tcp.EndConnect($connect)
        $tcp.Close()
        return $true
    }
    catch {
        if ($tcp) { $tcp.Close() }
        return $false
    }
}

function Test-CliInstalled {
    # Check npm list first (works even if bin not in PATH for non-interactive shells)
    try {
        wsl.exe bash -c "npm list -g paperclipai >/dev/null 2>&1"
        if ($LASTEXITCODE -eq 0) { return $true }
    }
    catch { }

    # Fallback: check if binary is directly in PATH
    try {
        $result = wsl.exe bash -c "command -v paperclipai && echo 'yes' || echo 'no'"
        return ($result.Trim() -eq "yes")
    }
    catch {
        return $false
    }
}

# ------------------------------------------------------------------
# Menu Actions
# ------------------------------------------------------------------
function Action-Start {
    Write-Host "`n[Action] Starting Paperclip server (npm mode)..." -ForegroundColor Green

    if (-not (Test-CliInstalled)) {
        Write-Host "[ERROR] paperclipai CLI not installed."
        Write-Host "        Run [R] Install/Reinstall first, then [9] First-Time Setup." -ForegroundColor Red
        return
    }

    Invoke-WslScript -Action "start"

    Write-Host "`n[Action] Verifying startup (max 30s extra check)..." -ForegroundColor DarkGray
    $attempts = 0
    while ($attempts -lt 30) {
        Start-Sleep -Seconds 1
        $attempts++
        if (Test-ServerRunning) {
            Write-Host "`n[SUCCESS] Server is running at $global:UiUrl" -ForegroundColor Green
            return
        }
    }

    Write-Host "`n[WARN] Server not responding yet. It may still be starting in the background." -ForegroundColor Yellow
    Write-Host "       Use option [4] to check status in ~60 seconds." -ForegroundColor Yellow
}

function Action-Stop {
    Write-Host "`n[Action] Stopping Paperclip server..." -ForegroundColor DarkGray
    Invoke-WslScript -Action "stop"

    Write-Host "[Action] Verifying shutdown..." -ForegroundColor DarkGray
    $attempts = 0
    $wasRunning = $true
    while ($attempts -lt 8) {
        Start-Sleep -Seconds 1
        $attempts++
        if (-not (Test-ServerRunning)) {
            $wasRunning = $false
            break
        }
    }

    if ($wasRunning) {
        Write-Host "[WARN] Server still appears to be running. Retrying force stop..." -ForegroundColor Yellow
        Invoke-WslScript -Action "stop"
        Start-Sleep -Seconds 2
    }

    if (Test-ServerRunning) {
        Write-Host "`n[WARN] Server may still be running. Use option [4] to check status." -ForegroundColor Yellow
    } else {
        Write-Host "`n[SUCCESS] Server stopped." -ForegroundColor Green
    }
}

function Action-Restart {
    Write-Host "`n[Action] Restarting Paperclip server..." -ForegroundColor Yellow
    Invoke-WslScript -Action "restart"
    Start-Sleep -Seconds 2
    if (Test-ServerRunning) {
        Write-Host "`n[SUCCESS] Server is running at $global:UiUrl" -ForegroundColor Green
    }
}

function Action-Status {
    Write-Host "`n[Action] Checking server status..." -ForegroundColor Cyan
    Invoke-WslScript -Action "status"

    Write-Host "`n[Windows-side check]" -ForegroundColor DarkGray
    if (Test-ServerRunning) {
        Write-Host "  API health check: OK (reachable from Windows)" -ForegroundColor Green
    }
    else {
        Write-Host "  API health check: FAIL (server not responding)" -ForegroundColor Red
    }

    Write-Host "`n[NPM package]" -ForegroundColor DarkGray
    if (Test-CliInstalled) {
        wsl bash -c "npm list -g paperclipai 2>/dev/null || true"
    } else {
        Write-Host "  paperclipai: NOT INSTALLED" -ForegroundColor Red
    }
}

function Action-Doctor {
    Write-Host "`n[Action] Running Paperclip doctor..." -ForegroundColor Magenta

    if (-not (Test-CliInstalled)) {
        Write-Host "[ERROR] paperclipai CLI not installed." -ForegroundColor Red
        return
    }

    Write-Host "  [1] Quick check (doctor)" -ForegroundColor Cyan
    Write-Host "  [2] Check + Repair (doctor --repair --yes)" -ForegroundColor Cyan
    Write-Host "  [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $mode = Read-Host "Select mode"
    switch ($mode) {
        "1" { Invoke-WslScript -Action "doctor" }
        "2" { Invoke-WslScript -Action "doctor" -ExtraArgs "--repair" }
        "0" { return }
        default { Write-Host "Invalid option." -ForegroundColor Red; return }
    }
}

function Action-Configure {
    Write-Host "`n[Action] Opening Paperclip configuration..." -ForegroundColor Yellow

    if (-not (Test-CliInstalled)) {
        Write-Host "[ERROR] paperclipai CLI not installed." -ForegroundColor Red
        return
    }

    Invoke-WslScript -Action "configure"
}

function Action-Onboard {
    Write-Host "`n[Action] Running first-time setup (paperclipai onboard --yes)..." -ForegroundColor DarkYellow
    Write-Host "[NOTE] This creates ~/.paperclip/instances/default/ with embedded PostgreSQL." -ForegroundColor DarkGray

    if (-not (Test-CliInstalled)) {
        Write-Host "[ERROR] paperclipai CLI not installed."
        Write-Host "        Run [R] Install/Reinstall first." -ForegroundColor Red
        return
    }

    Invoke-WslScript -Action "onboard"
}

function Action-Backup {
    Write-Host "`n[Action] Backing up Paperclip data..." -ForegroundColor Green
    Write-Host "[NOTE] Server will be stopped during backup, then restarted." -ForegroundColor DarkGray
    Write-Host "       Backup will be saved to E:\__work\bak_paperclip\" -ForegroundColor DarkGray
    Invoke-WslScript -Action "backup"
}

function Action-Restore {
    Write-Host "`n[Action] Fetching available backups from Windows..." -ForegroundColor Magenta
    Write-Host "  Path: E:\__work\bak_paperclip\" -ForegroundColor DarkGray

    $winBackupDir = "E:\__work\bak_paperclip"
    if (-not (Test-Path $winBackupDir)) {
        Write-Host "  Backup directory not found. Creating it..." -ForegroundColor Yellow
        New-Item -ItemType Directory -Path $winBackupDir -Force | Out-Null
    }

    $backups = Get-ChildItem -Path $winBackupDir -Filter "paperclip-*.tar.gz" -File | Sort-Object LastWriteTime -Descending

    if ($backups.Count -eq 0) {
        Write-Host "  No backup files found." -ForegroundColor Yellow
        return
    }

    Write-Host ""
    for ($i = 0; $i -lt $backups.Count; $i++) {
        $size = "{0:N1} MB" -f ($backups[$i].Length / 1MB)
        $date = $backups[$i].LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
        Write-Host "  [$($i + 1)] $($backups[$i].Name)  ($date, $size)" -ForegroundColor Cyan
    }
    Write-Host "  [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $choice = Read-Host "Select backup to restore"
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq "0") { return }

    $idx = [int]$choice - 1
    if ($idx -lt 0 -or $idx -ge $backups.Count) {
        Write-Host "  Invalid selection." -ForegroundColor Red
        return
    }

    $selected = $backups[$idx].Name
    Write-Host "`n[Restoring] $selected" -ForegroundColor Green

    $wslTempDir = "/home/yg/paperclip-backups"
    $wslSource = "/mnt/e/__work/bak_paperclip/$selected"

    Write-Host "`n[Step 1/3] Copying backup to WSL..." -ForegroundColor DarkGray
    wsl mkdir -p $wslTempDir
    wsl bash -c "cp '$wslSource' '$wslTempDir/'"
    Write-Host "  Done." -ForegroundColor Green

    Write-Host "[Step 2/3] Restoring backup..." -ForegroundColor DarkGray
    Invoke-WslScript -Action "restore" -ExtraArgs "'$wslTempDir/$selected'"

    Write-Host "[Step 3/3] Cleaning up temporary file..." -ForegroundColor DarkGray
    wsl bash -c "rm -f '$wslTempDir/$selected'"
    Write-Host "  Done." -ForegroundColor Green
}

function Action-Upgrade {
    Write-Host "`n[Action] Upgrading paperclipai package..." -ForegroundColor DarkYellow

    if (-not (Test-CliInstalled)) {
        Write-Host "[ERROR] paperclipai CLI not installed. Run [R] Install/Reinstall first." -ForegroundColor Red
        return
    }

    Write-Host "[INFO] Checking current version..." -ForegroundColor DarkGray
    wsl bash -c "npm list -g paperclipai 2>/dev/null || true"

    $serverRunning = Test-ServerRunning
    if ($serverRunning) {
        Write-Host "[INFO] Stopping server before upgrade..." -ForegroundColor DarkGray
        Action-Stop
    }

    Write-Host "`n[INFO] Running npm update -g paperclipai..." -ForegroundColor DarkGray
    Invoke-WslScript -Action "upgrade"

    Write-Host ""
    Write-Host "[NOTE] After upgrade, you may need to restart with [3] or re-onboard if there are breaking changes." -ForegroundColor Yellow
}

function Action-Logs {
    Write-Host "`n[Action] Viewing Paperclip server logs..." -ForegroundColor DarkGray
    Write-Host "[NOTE] Press Ctrl+C to stop viewing logs." -ForegroundColor DarkGray
    Write-Host ""
    Invoke-WslScript -Action "logs"
}

function Remove-PaperclipPackage {
    Write-Host "[Clean] Uninstalling npm package..." -ForegroundColor DarkGray
    wsl bash -c "npm uninstall -g paperclipai --force"
    wsl bash -c "npm cache clean --force"
}

function Remove-PaperclipData {
    Write-Host "[Clean] Removing data..." -ForegroundColor DarkGray
    wsl.exe bash -c "rm -rf '/home/yg/.paperclip'"
    wsl.exe bash -c "rm -rf '/home/yg/paperclip-backups'"
}

function Action-InstallReinstall {
    Write-Host "`n========================================" -ForegroundColor Magenta
    Write-Host "  Install / Reinstall Paperclip (npm)" -ForegroundColor Magenta
    Write-Host "========================================" -ForegroundColor Magenta
    Write-Host ""

    $cliInstalled = Test-CliInstalled
    $dataExists = wsl.exe bash -c "test -d '/home/yg/.paperclip/instances/default' && echo 'yes' || echo 'no'"
    $serverRunning = Test-ServerRunning

    if ($cliInstalled) {
        Write-Host "[Detect] paperclipai CLI is INSTALLED" -ForegroundColor Green
        wsl bash -c "npm list -g paperclipai 2>/dev/null || true"
    } else {
        Write-Host "[Detect] paperclipai CLI NOT installed" -ForegroundColor Yellow
    }

    if ($dataExists -eq "yes") {
        Write-Host "[Detect] Data found at ~/.paperclip/instances/default" -ForegroundColor Green
    } else {
        Write-Host "[Detect] Data NOT found" -ForegroundColor Yellow
    }

    if ($serverRunning) {
        Write-Host "[Detect] Server is currently RUNNING" -ForegroundColor Green
    } else {
        Write-Host "[Detect] Server is currently STOPPED" -ForegroundColor DarkGray
    }

    Write-Host ""
    Write-Host "Choose mode:" -ForegroundColor Cyan
    Write-Host "  [1] Fresh Install   - uninstall, wipe data, install, onboard, start" -ForegroundColor Yellow
    Write-Host "  [2] Repair          - doctor --repair, restart (keeps data)" -ForegroundColor Yellow
    Write-Host "  [3] Reinstall CLI   - npm uninstall -g + npm install -g (keeps data)" -ForegroundColor Yellow
    Write-Host "  [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $mode = Read-Host "Select mode"

    switch ($mode) {
        "1" {
            Write-Host "`n[Fresh Install] Starting..." -ForegroundColor Magenta

            if ($serverRunning) {
                Write-Host "[Step 1/5] Stopping server..." -ForegroundColor DarkGray
                Action-Stop
            }

            Write-Host "[Step 2/5] Cleaning existing package and data..." -ForegroundColor DarkGray
            if ($cliInstalled) { Remove-PaperclipPackage }
            Remove-PaperclipData

            Write-Host "[Step 3/5] Installing paperclipai..." -ForegroundColor DarkGray
            wsl bash -c "npm install -g paperclipai"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] npm install failed." -ForegroundColor Red
                return
            }

            Write-Host "[Step 4/5] Running first-time setup..." -ForegroundColor DarkGray
            Invoke-WslScript -Action "onboard"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Onboarding failed. Check the output above." -ForegroundColor Red
                return
            }

            Write-Host "[Step 5/5] Starting server..." -ForegroundColor DarkGray
            Action-Start

            Write-Host "`n[SUCCESS] Fresh install complete!" -ForegroundColor Green
            break
        }

        "2" {
            Write-Host "`n[Repair] Starting..." -ForegroundColor Magenta

            if (-not (Test-CliInstalled)) {
                Write-Host "[ERROR] paperclipai not installed. Use mode [1] Fresh Install instead." -ForegroundColor Red
                return
            }

            if ($serverRunning) {
                Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
                Action-Stop
            }

            Write-Host "[Step 2/3] Running doctor --repair..." -ForegroundColor DarkGray
            Invoke-WslScript -Action "doctor" -ExtraArgs "--repair"

            Write-Host "[Step 3/3] Starting server..." -ForegroundColor DarkGray
            Action-Start

            Write-Host "`n[SUCCESS] Repair complete!" -ForegroundColor Green
            break
        }

        "3" {
            Write-Host "`n[Reinstall CLI] Starting..." -ForegroundColor Magenta

            if ($serverRunning) {
                Write-Host "[Step 1/4] Stopping server..." -ForegroundColor DarkGray
                Action-Stop
            }

            Write-Host "[Step 2/4] Uninstalling old package..." -ForegroundColor DarkGray
            Remove-PaperclipPackage

            Write-Host "[Step 3/4] Installing latest..." -ForegroundColor DarkGray
            wsl bash -c "npm install -g paperclipai"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] npm install failed." -ForegroundColor Red
                return
            }

            Write-Host "[Step 4/4] Starting server..." -ForegroundColor DarkGray
            Action-Start

            Write-Host "`n[SUCCESS] CLI reinstall complete (data kept)!" -ForegroundColor Green
            break
        }

        "0" {
            Write-Host "Cancelled." -ForegroundColor Gray
            return
        }

        default {
            Write-Host "Invalid option." -ForegroundColor Red
            return
        }
    }
}

function Action-UninstallAll {
    Write-Host "`n========================================" -ForegroundColor Red
    Write-Host "  Uninstall All (WSL)" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Red
    Write-Host ""

    $serverRunning = Test-ServerRunning
    $cliInstalled = Test-CliInstalled
    $dataExists = wsl.exe bash -c "test -d '/home/yg/.paperclip/instances/default' && echo 'yes' || echo 'no'"
    $backupDirExists = wsl.exe bash -c "test -d '/home/yg/paperclip-backups' && echo 'yes' || echo 'no'"

    if (-not $serverRunning -and -not $cliInstalled -and $dataExists -ne "yes" -and $backupDirExists -ne "yes") {
        Write-Host "[INFO] Nothing to uninstall - server is stopped and no package/data found." -ForegroundColor Yellow
        return
    }

    Write-Host "This will PERMANENTLY delete:" -ForegroundColor Yellow
    if ($serverRunning)   { Write-Host "  - Running Paperclip server (will be stopped)" -ForegroundColor Yellow }
    if ($cliInstalled)    { Write-Host "  - npm package: paperclipai (global)" -ForegroundColor Yellow }
    if ($dataExists -eq "yes")    { Write-Host "  - Data:  /home/yg/.paperclip (all instances)" -ForegroundColor Yellow }
    if ($backupDirExists -eq "yes") { Write-Host "  - Temp:  /home/yg/paperclip-backups" -ForegroundColor Yellow }
    Write-Host ""

    if ($serverRunning) {
        Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
        Action-Stop
    }

    if ($cliInstalled) {
        Write-Host "[Step 2/3] Uninstalling npm package..." -ForegroundColor DarkGray
        Remove-PaperclipPackage
    }

    Write-Host "[Step 3/3] Removing data..." -ForegroundColor DarkGray
    Remove-PaperclipData

    Write-Host "`n[SUCCESS] Uninstall complete." -ForegroundColor Green
}

# ------------------------------------------------------------------
# Interactive Mode
# ------------------------------------------------------------------
function Show-InteractiveMenu {
    while ($true) {
        Clear-Host
        Write-Banner
        Write-Menu

        $choice = Read-Host "Select an option (0-9)"

        switch ($choice) {
            "1" { Action-Start; break }
            "2" { Action-Stop; break }
            "3" { Action-Restart; break }
            "4" { Action-Status; break }
            "5" { Action-Doctor; break }
            "6" { Action-Configure; break }
            "7" { Action-Backup; break }
            "8" { Action-Restore; break }
            "9" { Action-Onboard; break }
            { $_ -eq "U" -or $_ -eq "u" } { Action-Upgrade; break }
            { $_ -eq "L" -or $_ -eq "l" } { Action-Logs; break }
            { $_ -eq "R" -or $_ -eq "r" } { Action-InstallReinstall; break }
            { $_ -eq "D" -or $_ -eq "d" } { Action-UninstallAll; break }
            "0" {
                Write-Host "`nGoodbye!" -ForegroundColor Cyan
                exit 0
            }
            default {
                Write-Host "`nInvalid option. Please choose 0-9, U, L, R, or D." -ForegroundColor Red
            }
        }

        Write-Host "`nPress Enter to return to menu..." -ForegroundColor DarkGray
        Read-Host | Out-Null
    }
}

# ------------------------------------------------------------------
# One-Shot Mode
# ------------------------------------------------------------------
function Run-OneShot {
    param([string]$Cmd)

    switch ($Cmd.ToLower()) {
        "start"     { Action-Start; break }
        "stop"      { Action-Stop; break }
        "restart"   { Action-Restart; break }
        "status"    { Action-Status; break }
        "doctor"    { Action-Doctor; break }
        "configure" { Action-Configure; break }
        "onboard"   { Action-Onboard; break }
        "backup"    { Action-Backup; break }
        "restore"   { Action-Restore; break }
        "upgrade"   { Action-Upgrade; break }
        "logs"      { Action-Logs; break }
        "install"   { Action-InstallReinstall; break }
        "reinstall" { Action-InstallReinstall; break }
        "uninstall" { Action-UninstallAll; break }
        default {
            Write-Host "Unknown command: $Cmd" -ForegroundColor Red
            Write-Host "Valid: start, stop, restart, status, doctor, configure, onboard, backup, restore, upgrade, logs, install, reinstall, uninstall" -ForegroundColor Gray
            exit 1
        }
    }
}

# ------------------------------------------------------------------
# Main
# ------------------------------------------------------------------
if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) {
    Write-Host "ERROR: WSL (wsl.exe) not found. Please install WSL first." -ForegroundColor Red
    exit 1
}

# 启动时立即同步 manager 脚本到 WSL
Sync-ManagerScript

if ($Command) {
    Run-OneShot -Cmd $Command
}
else {
    Show-InteractiveMenu
}
