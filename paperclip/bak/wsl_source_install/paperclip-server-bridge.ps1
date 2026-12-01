# Paperclip Windows Bridge
# Run this script from Windows PowerShell 7 to control the Paperclip server inside WSL.
#
# Usage:
#   .\paperclip-bridge.ps1              # Interactive menu
#   .\paperclip-bridge.ps1 start        # One-shot command
#   .\paperclip-bridge.ps1 status       # One-shot command
#
# Requirements: WSL (Ubuntu 24.04), Node.js 20+, pnpm 9.15+, paperclip repo

#requires -Version 7

param(
    [Parameter(Mandatory = $false)]
    [string]$Command
)

$ErrorActionPreference = "Stop"

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
$global:RepoDir = "/home/yg/paperclip"
$global:ManagerScript = "$RepoDir/paperclip-server-manager.sh"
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
    Write-Host "  Paperclip Bridge (Windows ↔ WSL)      " -ForegroundColor Cyan
    Write-Host "  Status: $statusText                        " -ForegroundColor $statusColor
    Write-Host "  UI:     $global:UiUrl                 " -ForegroundColor DarkGray
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}

function Write-Menu {
    Write-Host "  [1] Start Server        - Start Paperclip in WSL background" -ForegroundColor Cyan
    Write-Host "  [2] Stop Server         - Gracefully stop Paperclip" -ForegroundColor Cyan
    Write-Host "  [3] Restart Server      - Stop then start" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [4] Check Status        - Show running state + port info" -ForegroundColor Yellow
    Write-Host "  [5] Run Doctor          - Health check" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  [6] Backup Data         - Stop, tar.gz ~/.paperclip/, restart" -ForegroundColor Green
    Write-Host "  [7] Restore Data        - Pick a backup to restore" -ForegroundColor Green
    Write-Host ""
    Write-Host "  [8] Pull & Build        - git pull + install + build" -ForegroundColor DarkYellow
    Write-Host "  [9] First-Time Setup    - Run paperclipai onboard" -ForegroundColor DarkYellow
    Write-Host ""
    Write-Host "  [R] Install/Reinstall   - Full install or reinstall (keep or wipe data)" -ForegroundColor Magenta
    Write-Host "  [U] Uninstall All       - Stop server and delete all WSL data" -ForegroundColor Red
    Write-Host ""
    Write-Host "  [0] Exit                - Quit menu" -ForegroundColor Gray
    Write-Host ""
}

function Sync-ManagerScript {
    <#
    .SYNOPSIS
        Compares MD5 of local paperclip-server-manager.sh with the copy in WSL.
        If different (or missing), overwrites the WSL copy with the local one.
    #>
    $localScript = Join-Path $PSScriptRoot "paperclip-server-manager.sh"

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

    $fullCmd = "cd $global:RepoDir && bash paperclip-server-manager.sh $Action $ExtraArgs"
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

function Test-AutoStartConfigured {
    <#
    .SYNOPSIS
        Checks if Paperclip is configured to auto-start in WSL via systemd user service.
    #>
    try {
        $serviceName = "paperclip-server"
        $result = wsl.exe bash -c "systemctl --user is-enabled $serviceName 2>/dev/null"
        return ($result -eq "enabled")
    }
    catch {
        return $false
    }
}

function Enable-AutoStart {
    <#
    .SYNOPSIS
        Creates a systemd user service in WSL to auto-start Paperclip on WSL boot.
    #>
    $serviceName = "paperclip-server"
    $serviceFile = "/home/yg/.config/systemd/user/$serviceName.service"

    $serviceContent = @"
[Unit]
Description=Paperclip Server (Auto-start)
After=network.target

[Service]
Type=forking
WorkingDirectory=/home/yg/paperclip/server
Environment=PAPERCLIP_UI_DEV_MIDDLEWARE=true
Environment=PAPERCLIP_MIGRATION_AUTO_APPLY=true
Environment=TERM=xterm
ExecStart=/usr/bin/setsid /bin/bash -c "script -q -c 'node --import tsx dist/index.js' '/home/yg/.paperclip/instances/default/logs/paperclip-server.log' > /dev/null 2>&1"
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
"@

    Write-Host "[AutoStart] Creating systemd user service: $serviceFile" -ForegroundColor DarkGray

    # Create the user systemd directory if it doesn't exist
    wsl.exe bash -c "mkdir -p /home/yg/.config/systemd/user"

    # Write the service file via stdin to avoid Windows path translation issues
    $encodedContent = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($serviceContent))
    wsl.exe bash -c "echo '$encodedContent' | base64 -d > '$serviceFile'"

    # Verify the file was written
    $fileExists = wsl.exe bash -c "test -f '$serviceFile' && echo 'yes' || echo 'no'"
    if ($fileExists -ne "yes") {
        Write-Host "[AutoStart] ERROR: Failed to create service file." -ForegroundColor Red
        return
    }

    # Enable lingering for the user so user services run without login
    Write-Host "[AutoStart] Enabling systemd linger for user 'yg'..." -ForegroundColor DarkGray
    wsl.exe bash -c "sudo loginctl enable-linger yg 2>/dev/null || true"

    # Reload systemd daemon and enable the service
    Write-Host "[AutoStart] Reloading systemd daemon and enabling service..." -ForegroundColor DarkGray
    wsl.exe bash -c "systemctl --user daemon-reload && systemctl --user enable $serviceName"

    Write-Host "[AutoStart] Paperclip server is now configured to auto-start with WSL." -ForegroundColor Green
    Write-Host "[AutoStart] You can manage it with: wsl systemctl --user {start|stop|status} $serviceName" -ForegroundColor Gray
}

# ------------------------------------------------------------------
# Menu Actions
# ------------------------------------------------------------------
function Action-Start {
    Write-Host "`n[Action] Starting Paperclip server..." -ForegroundColor Green
    Write-Host "[NOTE] If this is a fresh clone, run [9] Pull & Build first to compile the server." -ForegroundColor DarkGray

    # Ensure auto-start is configured in WSL
    $autoStartConfigured = Test-AutoStartConfigured
    if (-not $autoStartConfigured) {
        Write-Host "[AutoStart] Paperclip is not configured for auto-start. Configuring now..." -ForegroundColor Yellow
        Enable-AutoStart
    }

    Invoke-WslScript -Action "start"

    # The script waits up to 180s; if it returned early, check if still starting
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

    # Wait and verify the server is actually down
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
}

function Action-Doctor {
    Write-Host "`n[Action] Running Paperclip doctor..." -ForegroundColor Magenta
    Invoke-WslScript -Action "doctor"
}

function Action-Onboard {
    Write-Host "`n[Action] Running first-time setup (onboard)..." -ForegroundColor DarkYellow
    Write-Host "[NOTE] This creates ~/.paperclip/instances/default/ with embedded PostgreSQL." -ForegroundColor DarkGray
    Invoke-WslScript -Action "onboard"
}

function Action-PullBuild {
    Write-Host "`n[Action] Pull & Build — git pull + pnpm install + pnpm -r build" -ForegroundColor Green
    Write-Host "[NOTE] Build is now on WSL native ext4 — expect fast builds." -ForegroundColor DarkGray
    Invoke-WslScript -Action "pullbuild"
}

function Action-InstallReinstall {
    <#
    .SYNOPSIS
        Full install or reinstall flow. Compatible with fresh install and reinstall.
        - Fresh install: clones repo, builds, onboards, starts
        - Reinstall: optionally backs up data, wipes ~/.paperclip/, rebuilds, restarts
    #>
    Write-Host "`n========================================" -ForegroundColor Magenta
    Write-Host "  Install / Reinstall Paperclip" -ForegroundColor Magenta
    Write-Host "========================================" -ForegroundColor Magenta
    Write-Host ""

    # Detect current state
    $repoExists = wsl.exe bash -c "test -d '$global:RepoDir' && test -f '$global:RepoDir/package.json' && echo 'yes' || echo 'no'"
    $dataExists = wsl.exe bash -c "test -d '/home/yg/.paperclip/instances/default' && echo 'yes' || echo 'no'"
    $serverRunning = Test-ServerRunning

    if ($repoExists -eq "yes") {
        Write-Host "[Detect] Repo found at $global:RepoDir" -ForegroundColor Green
    } else {
        Write-Host "[Detect] Repo NOT found at $global:RepoDir" -ForegroundColor Yellow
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
    Write-Host "  [1] Fresh Install   - Clone repo, build, onboard, start (wipes existing repo + data)" -ForegroundColor Yellow
    Write-Host "  [2] Repair Build    - Keep repo + data, clean build, start" -ForegroundColor Yellow
    Write-Host "  [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $mode = Read-Host "Select mode"

    switch ($mode) {
        "1" {
            # Fresh Install
            Write-Host "`n[Fresh Install] Starting..." -ForegroundColor Magenta

            # Stop server if running
            if ($serverRunning) {
                Write-Host "[Step 1/7] Stopping server..." -ForegroundColor DarkGray
                Action-Stop
            }

            # Wipe repo
            Write-Host "[Step 2/7] Removing existing repo..." -ForegroundColor DarkGray
            wsl.exe bash -c "rm -rf '$global:RepoDir'"

            # Wipe data
            Write-Host "[Step 3/7] Removing existing data..." -ForegroundColor DarkGray
            wsl.exe bash -c "rm -rf '/home/yg/.paperclip'"

            # Clone
            Write-Host "[Step 4/7] Cloning repository..." -ForegroundColor DarkGray
            $repoUrl = "https://github.com/paperclipai/paperclip.git"
            wsl.exe bash -c "git clone '$repoUrl' '$global:RepoDir'"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Clone failed. Check network/repo URL." -ForegroundColor Red
                return
            }

            # Copy manager script (local file, not in upstream repo)
            Write-Host "[Step 5/7] Copying manager script to WSL..." -ForegroundColor DarkGray
            $wslBridgeDir = $PSScriptRoot -replace '\\', '/' -replace '^([A-Z]):', { '/mnt/' + $_.Groups[1].Value.ToLower() }
            wsl.exe cp "$wslBridgeDir/paperclip-server-manager.sh" "$global:RepoDir/"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Failed to copy manager script." -ForegroundColor Red
                return
            }

            # Pre-create SDK dist placeholder so pnpm install symlinks don't fail
            wsl.exe bash -c "mkdir -p '$global:RepoDir/packages/plugins/sdk/dist' && touch '$global:RepoDir/packages/plugins/sdk/dist/dev-cli.js'"

            # Build
            Write-Host "[Step 6/7] Building..." -ForegroundColor DarkGray
            Invoke-WslScript -Action "pullbuild"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Build failed." -ForegroundColor Red
                return
            }

            # Onboard
            Write-Host "[Step 7/7] Running first-time setup..." -ForegroundColor DarkGray
            Invoke-WslScript -Action "onboard"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Onboarding failed. Check the output above." -ForegroundColor Red
                return
            }

            # Start
            Action-Start

            Write-Host "`n[SUCCESS] Fresh install complete!" -ForegroundColor Green
            break
        }

        "2" {
            # Repair Build
            Write-Host "`n[Repair Build] Starting..." -ForegroundColor Magenta

            if ($repoExists -ne "yes") {
                Write-Host "[ERROR] Repo not found. Use mode [1] Fresh Install instead." -ForegroundColor Red
                return
            }

            # Stop
            if ($serverRunning) {
                Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
                Action-Stop
            }

            # Clean build
            Write-Host "[Step 2/3] Clean build..." -ForegroundColor DarkGray
            wsl.exe bash -c "cd '$global:RepoDir' && rm -rf server/dist && pnpm -r build"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[ERROR] Build failed." -ForegroundColor Red
                return
            }

            # Start
            Write-Host "[Step 3/3] Starting server..." -ForegroundColor DarkGray
            Action-Start

            Write-Host "`n[SUCCESS] Repair build complete!" -ForegroundColor Green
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
    <#
    .SYNOPSIS
        Uninstalls Paperclip completely from WSL: stops server, removes repo and all data.
    #>
    Write-Host "`n========================================" -ForegroundColor Red
    Write-Host "  Uninstall All (WSL)" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Red
    Write-Host ""

    $serverRunning = Test-ServerRunning
    $repoExists    = wsl.exe bash -c "test -d '$global:RepoDir' && test -f '$global:RepoDir/package.json' && echo 'yes' || echo 'no'"
    $dataExists    = wsl.exe bash -c "test -d '/home/yg/.paperclip/instances/default' && echo 'yes' || echo 'no'"
    $backupDirExists = wsl.exe bash -c "test -d '/home/yg/paperclip-backups' && echo 'yes' || echo 'no'"

    if (-not $serverRunning -and $repoExists -ne "yes" -and $dataExists -ne "yes" -and $backupDirExists -ne "yes") {
        Write-Host "[INFO] Nothing to uninstall — server is stopped and no repo/data found." -ForegroundColor Yellow
        return
    }

    Write-Host "This will PERMANENTLY delete:" -ForegroundColor Yellow
    if ($serverRunning) { Write-Host "  - Running Paperclip server (will be stopped)" -ForegroundColor Yellow }
    if ($repoExists    -eq "yes") { Write-Host "  - Repo:  $global:RepoDir" -ForegroundColor Yellow }
    if ($dataExists    -eq "yes") { Write-Host "  - Data:  /home/yg/.paperclip (all instances)" -ForegroundColor Yellow }
    if ($backupDirExists -eq "yes") { Write-Host "  - Temp:  /home/yg/paperclip-backups" -ForegroundColor Yellow }
    Write-Host ""

    # Stop server
    if ($serverRunning) {
        Write-Host "[Step 1/4] Stopping server..." -ForegroundColor DarkGray
        Action-Stop
    }

    # Remove repo
    if ($repoExists -eq "yes") {
        Write-Host "[Step 2/4] Removing repo..." -ForegroundColor DarkGray
        wsl.exe bash -c "rm -rf '$global:RepoDir'"
    }

    # Remove data
    if ($dataExists -eq "yes") {
        Write-Host "[Step 3/4] Removing data..." -ForegroundColor DarkGray
        wsl.exe bash -c "rm -rf '/home/yg/.paperclip'"
    }

    # Remove temp backup directory
    if ($backupDirExists -eq "yes") {
        Write-Host "[Step 4/4] Removing temp backup directory..." -ForegroundColor DarkGray
        wsl.exe bash -c "rm -rf '/home/yg/paperclip-backups'"
    }

    Write-Host "`n[SUCCESS] Uninstall complete." -ForegroundColor Green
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

    # Step 1: Copy from Windows to WSL temp
    $wslTempDir = "/home/yg/paperclip-backups"
    $wslSource = "/mnt/e/__work/bak_paperclip/$selected"

    Write-Host "`n[Step 1/3] Copying backup to WSL..." -ForegroundColor DarkGray
    wsl mkdir -p $wslTempDir
    wsl bash -c "cp '$wslSource' '$wslTempDir/'"
    Write-Host "  Done." -ForegroundColor Green

    # Step 2: Restore
    Write-Host "[Step 2/3] Restoring backup..." -ForegroundColor DarkGray
    Invoke-WslScript -Action "restore" -ExtraArgs "'$wslTempDir/$selected'"

    # Step 3: Clean up temp
    Write-Host "[Step 3/3] Cleaning up temporary file..." -ForegroundColor DarkGray
    wsl bash -c "rm -f '$wslTempDir/$selected'"
    Write-Host "  Done." -ForegroundColor Green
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
            "6" { Action-Backup; break }
            "7" { Action-Restore; break }
            "8" { Action-PullBuild; break }
            "9" { Action-Onboard; break }
            { $_ -eq "R" -or $_ -eq "r" } { Action-InstallReinstall; break }
            { $_ -eq "U" -or $_ -eq "u" } { Action-UninstallAll; break }
            "0" {
                Write-Host "`nGoodbye!" -ForegroundColor Cyan
                exit 0
            }
            default {
                Write-Host "`nInvalid option. Please choose 0-9, R, or U." -ForegroundColor Red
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
        "onboard"   { Action-Onboard; break }
        "pullbuild" { Action-PullBuild; break }
        "install"   { Action-InstallReinstall; break }
        "reinstall" { Action-InstallReinstall; break }
        "backup"    { Action-Backup; break }
        "restore"   { Action-Restore; break }
        default {
            Write-Host "Unknown command: $Cmd" -ForegroundColor Red
            Write-Host "Valid commands: start, stop, restart, status, doctor, onboard, pullbuild, install, reinstall, backup, restore" -ForegroundColor Gray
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

if ($Command) {
    Run-OneShot -Cmd $Command
}
else {
    Show-InteractiveMenu
}
