# Paperclip NPM Manager (Windows Native)
#
# Usage:
#   .\paperclip-npx-win.ps1              # Interactive menu
#   .\paperclip-npx-win.ps1 start        # One-shot command
#   .\paperclip-npx-win.ps1 test         # Run test suite
#
# Requirements: Node.js 20+, Windows 10+

#requires -Version 7

param(
    [Parameter(Mandatory = $false)]
    [string]$Command
)

$ErrorActionPreference = "Stop"

# ==================================================================
# Config
# ==================================================================
# Paperclipai writes to $env:USERPROFILE\.paperclip by default.
# Changing this requires passing --data-dir to every paperclipai invocation
# AND re-running onboard, since config.json hardcodes absolute paths.
$global:APP_DIR    = "E:\__work\__paperclip\app"
$global:DATA_DIR   = "$global:APP_DIR\data"
$global:BACKUP_DIR = "E:\__work\__paperclip\backup"
$global:LOG_DIR    = "$global:DATA_DIR\instances\default\logs"
$global:LOG_FILE   = "$global:LOG_DIR\server.log"
$global:PID_FILE   = "$global:DATA_DIR\paperclip.pid"
$global:CLI_PATH   = "$global:APP_DIR\node_modules\.bin\paperclipai.cmd"
$global:PORT       = 3100
$global:UI_URL     = "http://127.0.0.1:$global:PORT"
$global:TAR_EXE    = if (Test-Path "C:\Windows\System32\tar.exe") { "C:\Windows\System32\tar.exe" } else { "tar" }
$global:DB_DIR     = "$global:DATA_DIR\instances\default\db"
$global:PG_CTL_EXE = "$global:APP_DIR\node_modules\@embedded-postgres\windows-x64\native\bin\pg_ctl.exe"

# ==================================================================
# Core Helpers
# ==================================================================

function Start-PaperclipServer {
    <#
    .SYNOPSIS
    Launch paperclipai as a detached background process with no visible window.
    #>
    $nodeBin = (Get-Command node).Source
    $paperclipJs = Join-Path $global:APP_DIR "node_modules\paperclipai\dist\index.js"

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $nodeBin
    $psi.Arguments = "`"$paperclipJs`" run -d `"$global:DATA_DIR`" --repair"
    $psi.WorkingDirectory = $HOME
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    return $proc
}

function Test-NodeInstalled {
    try {
        $null = Get-Command node -ErrorAction Stop
        $ver = node --version 2>&1
        $major = [int]($ver -replace 'v','' -split '\.')[0]
        return ($major -ge 20)
    } catch {
        return $false
    }
}

function Test-NpmAvailable {
    try {
        $null = Get-Command npm -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Test-CliAvailable {
    # Check if local paperclipai binary exists
    return (Test-Path $global:CLI_PATH)
}

function Test-Sqlite3Binding {
    <#
    .SYNOPSIS
    Check if sqlite3 native binding (.node file) is correctly installed.
    node-sqlite3 v5.1.7 uses prebuild-install with NAPI runtime. The lookup
    order is: build/Release/ -> compiled/<ver>/<plat>/<arch>/ -> lib/binding/
    #>
    $sqlite3Dir = "$global:APP_DIR\node_modules\sqlite3"
    if (-not (Test-Path $sqlite3Dir)) { return $false }

    $nodeVer = (node -v).TrimStart('v')
    $arch = "x64"
    $plat = "win32"

    # Lookup locations that node-gyp-build / @aminya/node-gyp-build check
    $paths = @(
        "$sqlite3Dir\build\Release\node_sqlite3.node",
        "$sqlite3Dir\build\Debug\node_sqlite3.node",
        "$sqlite3Dir\compiled\$nodeVer\$plat\$arch\node_sqlite3.node",
        "$sqlite3Dir\lib\binding\node-v$(([Environment]::OSVersion.Version).Major)-$plat-$arch\node_sqlite3.node"
    )
    foreach ($p in $paths) {
        if (Test-Path $p) { return $true }
    }
    return $false
}

function Repair-Sqlite3Binding {
    <#
    .SYNOPSIS
    Download a compatible prebuilt sqlite3 binary when node-gyp cannot compile.
    node-sqlite3 v5.1.7 only publishes prebuilt binaries up to napi-v6.
    On Node.js v24+ (napi-v137), prebuild-install gets a 404 from GitHub Releases.
    This function downloads the napi-v6 binary, which is forward-compatible with
    all later NAPI versions.
    .RETURNS
    $true if the binding was successfully installed, $false otherwise.
    #>
    $sqlite3Dir = "$global:APP_DIR\node_modules\sqlite3"
    if (-not (Test-Path $sqlite3Dir)) { return $false }

    # Read sqlite3 version from package.json
    $pkgJsonPath = "$sqlite3Dir\package.json"
    if (-not (Test-Path $pkgJsonPath)) { return $false }
    $pkg = Get-Content $pkgJsonPath -Raw | ConvertFrom-Json
    $ver = $pkg.version
    if (-not $ver) { return $false }

    # Determine Node.js version info for the output directory name
    $nodeVer = (node -v).TrimStart('v')
    $arch = "x64"
    $plat = "win32"
    $napiVer = "v6"  # Latest NAPI version with published binaries for this package

    $downloadUrl = "https://github.com/TryGhost/node-sqlite3/releases/download/v$ver/sqlite3-v$ver-napi-$napiVer-$plat-$arch.tar.gz"
    Write-Host "[INFO]  Download URL: $downloadUrl" -ForegroundColor DarkGray

    $tgzPath = "$env:TEMP\sqlite3-prebuilt-$ver.tar.gz"
    try {
        Invoke-WebRequest -Uri $downloadUrl -OutFile $tgzPath -ErrorAction Stop
    } catch {
        Write-Host "[WARN]  Download failed: $_" -ForegroundColor Yellow
        Remove-Item $tgzPath -Force -ErrorAction SilentlyContinue
        return $false
    }

    # Extract to build/Release/ (primary lookup path for node-gyp-build)
    $buildReleaseDir = "$sqlite3Dir\build\Release"
    New-Item -ItemType Directory -Path $buildReleaseDir -Force | Out-Null
    try {
        Push-Location $buildReleaseDir
        & $global:TAR_EXE -xzf $tgzPath --strip-components=2 2>&1
        Pop-Location
        Remove-Item $tgzPath -Force -ErrorAction SilentlyContinue
    } catch {
        Pop-Location
        Remove-Item $tgzPath -Force -ErrorAction SilentlyContinue
        Write-Host "[WARN]  Extraction failed: $_" -ForegroundColor Yellow
        return $false
    }

    # Also copy to compiled/<ver>/<plat>/<arch>/ for the version-specific lookup path
    $compiledDir = "$sqlite3Dir\compiled\$nodeVer\$plat\$arch"
    New-Item -ItemType Directory -Path $compiledDir -Force | Out-Null
    Copy-Item "$buildReleaseDir\node_sqlite3.node" $compiledDir -Force

    # Verify final result
    return (Test-Sqlite3Binding)
}

function Test-ServerRunning {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $connect = $tcp.BeginConnect("127.0.0.1", $global:PORT, $null, $null)
        $wait = $connect.AsyncWaitHandle.WaitOne(200, $false)
        if (-not $wait) { $tcp.Close(); return $false }
        $tcp.EndConnect($connect)
        $tcp.Close()
        return $true
    } catch {
        if ($tcp) { $tcp.Close() }
        return $false
    }
}

function Get-ServerPid {
    if (Test-Path $global:PID_FILE) {
        $pidStr = Get-Content $global:PID_FILE -Raw
        $m = [regex]::Match($pidStr, '\d+')
        if ($m.Success) {
            return [int]$m.Value
        }
    }
    # Fallback: find process listening on port
    $netOutput = netstat -ano 2>$null | Select-String ":$global:PORT\s"
    foreach ($line in $netOutput) {
        $lineStr = $line.ToString()
        $m = [regex]::Match($lineStr, '\s+(\d+)\s*$')
        if ($m.Success) {
            return [int]$m.Groups[1].Value
        }
    }
    return $null
}

function Invoke-Paperclip {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Arguments,
        [switch]$NoExitCheck
    )
    Write-Host "[RUN] paperclipai $Arguments -d $($global:DATA_DIR)" -ForegroundColor DarkGray
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    try {
        $parts = $Arguments.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
        # Insert -d DATA_DIR right after the subcommand (first non-option word)
        $subCmd = $parts | Where-Object { $_ -notlike '-*' } | Select-Object -First 1
        $idx = [array]::IndexOf($parts, $subCmd)
        $argList = @()
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $argList += $parts[$i]
            if ($i -eq $idx) {
                $argList += "-d"
                $argList += $global:DATA_DIR
            }
        }
        $proc = Start-Process -FilePath $global:CLI_PATH -ArgumentList $argList -NoNewWindow -Wait -PassThru
        $rc = $proc.ExitCode
    } finally {
    }
    if (-not $NoExitCheck -and $rc -ne 0) {
        Write-Host "[ERROR] paperclipai exited with code $rc" -ForegroundColor Red
    }
    return $rc
}

function Ensure-Dirs {
    if (-not (Test-Path $global:LOG_DIR)) {
        New-Item -ItemType Directory -Path $global:LOG_DIR -Force | Out-Null
    }
    if (-not (Test-Path $global:BACKUP_DIR)) {
        New-Item -ItemType Directory -Path $global:BACKUP_DIR -Force | Out-Null
    }
}

# ==================================================================
# Database Repair (stale PID + residual processes)
# ==================================================================

function Repair-Database {
    param([switch]$Verbose)

    $instanceDir = "$global:DATA_DIR\instances\default"
    $dbDir = Join-Path $instanceDir "db"
    $pidFile = Join-Path $dbDir "postmaster.pid"
    $optsFile = Join-Path $dbDir "postmaster.opts"
    $statTmpDir = Join-Path $dbDir "pg_stat_tmp"
    $logFile = Join-Path $instanceDir "logs\server.log"
    $fixedSomething = $false

    if ($Verbose) { Write-Host "`n[Repair] Checking for database issues..." -ForegroundColor Cyan }

    # 1. Check for stale postmaster.pid
    if (Test-Path $pidFile) {
        $pidContent = Get-Content $pidFile -Raw
        $pidLine = ($pidContent -split "`r?`n")[0]
        Write-Host "[Repair] Found postmaster.pid (PID: $pidLine)" -ForegroundColor Yellow

        $process = Get-Process -Id $pidLine -ErrorAction SilentlyContinue
        if ($process) {
            Write-Host "[Repair] Stopping residual postgres process PID $pidLine..." -ForegroundColor Yellow
            Stop-Process -Id $pidLine -Force
            Start-Sleep -Seconds 2
        } else {
            Write-Host "[Repair] PID $pidLine not running — stale file." -ForegroundColor DarkGray
        }

        Remove-Item $pidFile -Force
        Write-Host "[Repair] Removed stale postmaster.pid" -ForegroundColor Green
        $fixedSomething = $true
    }

    # 2. Check for stale postmaster.opts (embedded-postgres lock file)
    if (Test-Path $optsFile) {
        Write-Host "[Repair] Found stale postmaster.opts (embedded-postgres lock file)" -ForegroundColor Yellow
        Remove-Item $optsFile -Force
        Write-Host "[Repair] Removed postmaster.opts" -ForegroundColor Green
        $fixedSomething = $true
    }

    # 3. Clean pg_stat_tmp temporary files
    if (Test-Path $statTmpDir) {
        $tmpFiles = Get-ChildItem $statTmpDir -File -ErrorAction SilentlyContinue
        if ($tmpFiles -and $tmpFiles.Count -gt 0) {
            Write-Host "[Repair] Cleaning $($tmpFiles.Count) file(s) in pg_stat_tmp..." -ForegroundColor Yellow
            $tmpFiles | Remove-Item -Force -ErrorAction SilentlyContinue
            $fixedSomething = $true
        }
    }

    # 4. Kill lingering postgres processes
    $postgresProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    if ($postgresProcs) {
        Write-Host "[Repair] Stopping $($postgresProcs.Count) residual postgres process(es)..." -ForegroundColor Yellow
        $postgresProcs | Stop-Process -Force
        Start-Sleep -Seconds 2
        $fixedSomething = $true
    }

    # 5. Fix pg_hba.conf auth method (must be trust for embedded-postgres)
    $hbaFile = Join-Path $dbDir "pg_hba.conf"
    if (Test-Path $hbaFile) {
        $hbaContent = Get-Content $hbaFile -Raw
        if ($hbaContent -match "password\s*$") {
            Write-Host "[Repair] Fixing pg_hba.conf auth: password -> trust (required for embedded-postgres)" -ForegroundColor Yellow
            $hbaContent = $hbaContent -replace "\bpassword\b", "trust"
            [System.IO.File]::WriteAllText($hbaFile, $hbaContent, [System.Text.UTF8Encoding]::new($false))
            Write-Host "[Repair] pg_hba.conf updated to trust authentication" -ForegroundColor Green
            $fixedSomething = $true
        }
    }

    if ($Verbose) {
        if ($fixedSomething) {
            Write-Host "[Repair] Database issues fixed." -ForegroundColor Green
        } else {
            Write-Host "[Repair] No database issues detected." -ForegroundColor Green
        }
    }

    return $fixedSomething
}

# ==================================================================
# Server Actions
# ==================================================================

function Action-Start {
    Write-Host "`n[Action] Starting Paperclip server..." -ForegroundColor Green
    Ensure-Dirs

    if (Test-ServerRunning) {
        Write-Host "[INFO] Server is already running at $global:UI_URL" -ForegroundColor Green
        return
    }

    # Always fix stale DB state before launching
    Repair-Database | Out-Null

    # Launch paperclipai run in background (no window)
    Write-Host "[INFO]  Launching: paperclipai run -d $($global:DATA_DIR) --repair (background)" -ForegroundColor DarkGray
    Write-Host "[INFO]  Log: $global:LOG_FILE" -ForegroundColor DarkGray
    Write-Host "[INFO]  Daemon log: $global:LOG_DIR\daemon.log" -ForegroundColor DarkGray

    $proc = Start-PaperclipServer

    # Save PID
    $proc.Id | Out-File -FilePath $global:PID_FILE -Force
    Write-Host "[INFO] Process PID: $($proc.Id)" -ForegroundColor DarkGray

    # Wait for health check
    Write-Host "[INFO] Waiting for server to become ready (max 60s)..." -ForegroundColor DarkGray
    $attempts = 0
    while ($attempts -lt 60) {
        Start-Sleep -Seconds 1
        $attempts++
        if (Test-ServerRunning) {
            Write-Host "`n[SUCCESS] Server is running at $global:UI_URL" -ForegroundColor Green
            return
        }
        $alive = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
        if (-not $alive) {
            Write-Host "`n[ERROR] Server process died during startup." -ForegroundColor Red
            Write-Host "[INFO] Check logs: Get-Content '$global:LOG_FILE' -Tail 40" -ForegroundColor Yellow
            return
        }
        if ($attempts % 10 -eq 0) {
            Write-Host "[INFO] Still waiting... (${attempts}s / 60s)" -ForegroundColor DarkGray
        }
    }

    Write-Host "`n[WARN] Server not responding after 60s." -ForegroundColor Yellow

    # Auto-detect and fix database issues, then retry once
    Write-Host "[INFO] Running database diagnostics..." -ForegroundColor DarkGray
    $fixed = Repair-Database -Verbose
    if ($fixed) {
        Write-Host "`n[INFO] Database issue fixed. Retrying start..." -ForegroundColor Cyan

        # Kill the hung process
        try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
        Start-Sleep -Seconds 2

        # Relaunch
        $proc = Start-PaperclipServer
        $proc.Id | Out-File -FilePath $global:PID_FILE -Force
        Write-Host "[INFO] Relaunched (PID: $($proc.Id)). Waiting (max 30s)..." -ForegroundColor DarkGray

        $attempts = 0
        while ($attempts -lt 30) {
            Start-Sleep -Seconds 1
            $attempts++
            if (Test-ServerRunning) {
                Write-Host "`n[SUCCESS] Server is running at $global:UI_URL" -ForegroundColor Green
                return
            }
            $alive = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
            if (-not $alive) {
                Write-Host "`n[ERROR] Server process died again." -ForegroundColor Red
                $diedDuringRetry = $true
                break
            }
            if ($attempts % 10 -eq 0) {
                Write-Host "[INFO] Still waiting... (${attempts}s / 30s)" -ForegroundColor DarkGray
            }
        }
    }

    Write-Host "[INFO] Check logs: Get-Content '$global:LOG_FILE' -Tail 40" -ForegroundColor Yellow
    Write-Host "[INFO] Or run standalone fix: .\paperclip-if-fix-db.ps1" -ForegroundColor Yellow
}

function Stop-PostgresGracefully {
    <#
    .SYNOPSIS
    Gracefully stop PostgreSQL via pg_ctl, which sends SIGINT to postgres,
    waits for a clean shutdown, and removes postmaster.pid itself.
    Also cleans up postmaster.opts (embedded-postgres lock file that pg_ctl ignores).
    Returns $true if PG was stopped gracefully, $false otherwise.
    #>
    if (-not (Test-Path $global:PG_CTL_EXE)) {
        Write-Host "[INFO] pg_ctl.exe not found — skipping graceful PG stop." -ForegroundColor DarkGray
        return $false
    }
    if (-not (Test-Path $global:DB_DIR)) {
        Write-Host "[INFO] DB dir not found — skipping graceful PG stop." -ForegroundColor DarkGray
        return $false
    }
    if (-not (Test-Path (Join-Path $global:DB_DIR "PG_VERSION"))) {
        return $false
    }

    Write-Host "[INFO] Gracefully stopping PostgreSQL via pg_ctl..." -ForegroundColor DarkGray
    try {
        $result = & $global:PG_CTL_EXE stop -D $global:DB_DIR -m fast -w 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[INFO] PostgreSQL stopped gracefully." -ForegroundColor Green
            # pg_ctl cleans postmaster.pid but NOT postmaster.opts (embedded-postgres lock file)
            $optsFile = Join-Path $global:DB_DIR "postmaster.opts"
            if (Test-Path $optsFile) {
                Remove-Item $optsFile -Force
            }
            return $true
        } else {
            Write-Host "[WARN] pg_ctl exited with code ${LASTEXITCODE}: $result" -ForegroundColor Yellow
            return $false
        }
    } catch {
        Write-Host "[WARN] pg_ctl failed to execute: $_" -ForegroundColor Yellow
        return $false
    }
}

function Action-Stop {
    Write-Host "`n[Action] Stopping Paperclip server..." -ForegroundColor DarkGray

    if (-not (Test-ServerRunning)) {
        Write-Host "[INFO] Server is already stopped." -ForegroundColor Gray
        Remove-Item -Path $global:PID_FILE -Force -ErrorAction SilentlyContinue
        return
    }

    # 1. Gracefully stop PostgreSQL first (pg_ctl sends real SIGINT on Windows too)
    #    This is the key improvement: PG shuts down cleanly and removes postmaster.pid itself.
    #    Doing this BEFORE killing Node means embedded-postgres won't leave stale lock files.
    $pgStopped = Stop-PostgresGracefully

    if (-not $pgStopped) {
        Write-Host "[INFO] pg_ctl graceful stop not available. Will clean up below." -ForegroundColor DarkGray
    }

    # 2. Stop the Node.js server process
    $serverPid = Get-ServerPid
    if ($serverPid) {
        try {
            $proc = Get-Process -Id $serverPid -ErrorAction SilentlyContinue
            if ($proc -and -not $proc.HasExited) {
                Write-Host "[INFO] Stopping server process PID $serverPid..." -ForegroundColor DarkGray
                $proc.Kill()
                Start-Sleep -Seconds 2
            }
        } catch {
            Write-Host "[INFO] PID $serverPid not reachable (already exited)." -ForegroundColor DarkGray
        }
    }

    # 3. Fallback: kill any process holding port 3100
    if (Test-ServerRunning) {
        Write-Host "[INFO] Checking for processes on port $global:PORT..." -ForegroundColor DarkGray
        $netOutput = netstat -ano 2>$null | Select-String ":$global:PORT\b"
        foreach ($match in $netOutput) {
            $lineStr = $match.ToString()
            $m = [regex]::Match($lineStr, 'LISTENING\s+(\d+)$')
            if ($m.Success) {
                $portPid = [int]$m.Groups[1].Value
                if ($portPid -gt 0) {
                    try {
                        Stop-Process -Id $portPid -Force -ErrorAction SilentlyContinue
                        Write-Host "[INFO] Force stopped PID $portPid holding port $global:PORT" -ForegroundColor DarkGray
                    } catch { }
                }
            }
        }
        Start-Sleep -Seconds 1
    }

    # 4. Kill any remaining paperclipai node processes
    $nodeProcs = Get-Process -Name "node" -ErrorAction SilentlyContinue
    foreach ($np in $nodeProcs) {
        try {
            $cmdLine = (Get-CimInstance Win32_Process -Filter "ProcessId = $($np.Id)").CommandLine
            if ($cmdLine -match 'paperclipai') {
                Write-Host "[INFO] Killing paperclipai node process PID $($np.Id)..." -ForegroundColor DarkGray
                Stop-Process -Id $np.Id -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }

    # 5. Kill any remaining postgres processes (if pg_ctl didn't work)
    $postgresProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    if ($postgresProcs) {
        Write-Host "[INFO] Stopping $($postgresProcs.Count) residual postgres process(es)..." -ForegroundColor DarkGray
        $postgresProcs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    # 6. Clean up any remaining lock files (safety net if pg_ctl missed something)
    Write-Host "[INFO] Cleaning up database lock files..." -ForegroundColor DarkGray
    Repair-Database -Verbose | Out-Null

    # Verify
    Start-Sleep -Seconds 1
    if (Test-ServerRunning) {
        Write-Host "`n[WARN] Server may still be running. Check manually." -ForegroundColor Yellow
    } else {
        Write-Host "`n[SUCCESS] Server stopped." -ForegroundColor Green
        Remove-Item -Path $global:PID_FILE -Force -ErrorAction SilentlyContinue
    }
}

function Action-Restart {
    Write-Host "`n[Action] Restarting Paperclip server..." -ForegroundColor Yellow
    Action-Stop
    Start-Sleep -Seconds 1
    Action-Start
}

# ==================================================================
# Auto-Start (Windows Scheduled Task)
# ==================================================================
$global:AUTO_TASK_NAME = "PaperclipServer"

function Action-InstallAutoStart {
    Write-Host "`n[Action] Enable Windows auto-start (hidden at logon)..." -ForegroundColor Magenta

    $daemonPath = Join-Path $PSScriptRoot "paperclip-daemon.ps1"
    if (-not (Test-Path $daemonPath)) {
        Write-Host "[ERROR] Daemon script not found: $daemonPath" -ForegroundColor Red
        Write-Host "        paperclip-daemon.ps1 must be in the same folder as this script." -ForegroundColor Red
        return
    }

    # Check if already registered
    $existing = schtasks /query /tn $global:AUTO_TASK_NAME 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[INFO] Scheduled task '$global:AUTO_TASK_NAME' already exists." -ForegroundColor Yellow
        $choice = Read-Host "Overwrite? (y/N)"
        if ($choice -ne "y" -and $choice -ne "Y") { return }
        schtasks /delete /tn $global:AUTO_TASK_NAME /f 2>$null | Out-Null
        Write-Host "[INFO] Removed existing task." -ForegroundColor DarkGray
    }

    # Create task: trigger at user logon, run hidden, highest available privs
    # /it = interactive (run only when user is logged on)
    # sc onlogon = trigger at logon
    $action = "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$daemonPath`""
    schtasks /create /tn $global:AUTO_TASK_NAME /tr $action /sc onlogon /it /f 2>&1 | Out-Null

    if ($LASTEXITCODE -eq 0) {
        Write-Host "[SUCCESS] Auto-start enabled." -ForegroundColor Green
        Write-Host "[INFO] Paperclip will start hidden when you log into Windows." -ForegroundColor DarkGray
        Write-Host "[INFO] Task name: $global:AUTO_TASK_NAME" -ForegroundColor DarkGray
        Write-Host "[INFO] Daemon log: $global:LOG_DIR\daemon.log" -ForegroundColor DarkGray
    } else {
        Write-Host "[ERROR] Failed to create scheduled task. Try running as Administrator." -ForegroundColor Red
    }
}

function Action-RemoveAutoStart {
    Write-Host "`n[Action] Disable Windows auto-start..." -ForegroundColor Magenta

    $existing = schtasks /query /tn $global:AUTO_TASK_NAME 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[INFO] Scheduled task '$global:AUTO_TASK_NAME' not found. Nothing to remove." -ForegroundColor Yellow
        return
    }

    schtasks /delete /tn $global:AUTO_TASK_NAME /f 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[SUCCESS] Auto-start removed." -ForegroundColor Green
    } else {
        Write-Host "[ERROR] Failed to remove scheduled task." -ForegroundColor Red
    }
}

function Test-AutoStartEnabled {
    $existing = schtasks /query /tn $global:AUTO_TASK_NAME 2>$null
    return ($LASTEXITCODE -eq 0)
}

# ==================================================================
# Diagnostics & Config
# ==================================================================

function Action-Status {
    Write-Host "`n[Status] ============================================" -ForegroundColor Cyan

    # --- Server ---
    if (Test-ServerRunning) {
        Write-Host "  Server:   RUNNING  $global:UI_URL" -ForegroundColor Green
        $serverPid = Get-ServerPid
        if ($serverPid) {
            try {
                $proc = Get-Process -Id $serverPid -ErrorAction SilentlyContinue
                Write-Host "  PID:      $serverPid ($($proc.ProcessName)), started $($proc.StartTime)" -ForegroundColor DarkGray
                Write-Host "  CPU:      $([math]::Round($proc.CPU,1)) s  |  Memory: $([math]::Round($proc.WorkingSet64/1MB,1)) MB" -ForegroundColor DarkGray
            } catch {
                Write-Host "  PID:      $serverPid (exited)" -ForegroundColor Yellow
            }
        }
    } else {
        Write-Host "  Server:   STOPPED" -ForegroundColor Red
    }

    # --- Environment ---
    Write-Host "  Node:     $(node --version 2>$null)  |  PS: $($PSVersionTable.PSVersion)" -ForegroundColor DarkGray
    Write-Host "  npm:      $(npm --version 2>$null)  |  OS: Windows $([System.Environment]::OSVersion.Version)" -ForegroundColor DarkGray

    # --- CLI ---
    Write-Host -NoNewline "  CLI:      "
    if (Test-Path $global:CLI_PATH) {
        $ver = & cmd /c "$($global:CLI_PATH) --version" 2>&1
        Write-Host "paperclipai $ver (local)" -ForegroundColor Green
    } else {
        Write-Host "NOT INSTALLED  (run [I] Install)" -ForegroundColor Red
    }

    Write-Host "  App Dir:  $global:APP_DIR" -ForegroundColor DarkGray

    # --- Data ---
    $dataExists = Test-Path "$global:DATA_DIR\instances\default"
    Write-Host -NoNewline "  Data:     "
    if ($dataExists) {
        $dataSize = "{0:N1} MB" -f ((Get-ChildItem -Path "$global:DATA_DIR\instances\default" -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum / 1MB)
        Write-Host "EXISTS ($dataSize)  $global:DATA_DIR" -ForegroundColor Green
    } else {
        Write-Host "MISSING  $global:DATA_DIR" -ForegroundColor Yellow
    }
    Write-Host "  Backup:   $global:BACKUP_DIR" -ForegroundColor DarkGray

    Write-Host "=====================================================" -ForegroundColor Cyan
    Write-Host ""
}

function Action-Doctor {
    Write-Host "`n[Action] Running Paperclip doctor..." -ForegroundColor Magenta
    Write-Host "  [1] Quick check (doctor)" -ForegroundColor Cyan
    Write-Host "  [2] Check + Repair (doctor --repair --yes)" -ForegroundColor Cyan
    Write-Host "  [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $mode = Read-Host "Select mode"
    switch ($mode) {
        "1" { $null = Invoke-Paperclip -Arguments "doctor" }
        "2" { $null = Invoke-Paperclip -Arguments "doctor --repair --yes" }
        "0" { return }
        default { Write-Host "Invalid option." -ForegroundColor Red }
    }
}

function Action-Configure {
    Write-Host "`n[Action] Opening Paperclip configuration..." -ForegroundColor Yellow
    $null = Invoke-Paperclip -Arguments "configure"
}

function Action-Onboard {
    Write-Host "`n[Action] Running first-time setup (paperclipai onboard --yes)..." -ForegroundColor DarkYellow
    Write-Host "[INFO] This creates $global:DATA_DIR with embedded PostgreSQL." -ForegroundColor DarkGray
    Write-Host ""
    Ensure-Dirs
    $rc = Invoke-Paperclip -Arguments "onboard --yes" -NoExitCheck

    if ($rc -eq 0) {
        Write-Host "`n[SUCCESS] Onboarding complete." -ForegroundColor Green
        Write-Host "[INFO] Data stored at: $global:DATA_DIR\instances\default\" -ForegroundColor DarkGray
    } else {
        Write-Host "`n[ERROR] Onboarding failed with exit code $rc." -ForegroundColor Red
    }
}

# ==================================================================
# App Management (Install / Uninstall)
# ==================================================================

function Action-InstallApp {
    Write-Host "`n[Action] Installing / updating Paperclip to $global:APP_DIR..." -ForegroundColor Green

    # Ensure directories
    if (-not (Test-Path $global:APP_DIR)) {
        New-Item -ItemType Directory -Path $global:APP_DIR -Force | Out-Null
    }
    if (-not (Test-Path $global:BACKUP_DIR)) {
        New-Item -ItemType Directory -Path $global:BACKUP_DIR -Force | Out-Null
    }

    # Version check: compare installed vs latest
    $currentVer = ""
    if (Test-CliAvailable) {
        $currentVer = (& cmd /c "$($global:CLI_PATH) --version" 2>&1).Trim()
    }

    Write-Host "[Step 1/5] Checking latest version..." -ForegroundColor DarkGray
    $latestVer = (npm view paperclipai version 2>&1).Trim()

    if ($currentVer) {
        Write-Host "  Current: $currentVer  ->  Latest: $latestVer" -ForegroundColor Cyan
    } else {
        Write-Host "  Current: (not installed)  ->  Latest: $latestVer" -ForegroundColor Cyan
    }

    if ($currentVer -and $currentVer -eq $latestVer) {
        Write-Host "[INFO] Already at latest version ($currentVer). Skipping install." -ForegroundColor Green
        Write-Host "[INFO]  Data directory:   $global:DATA_DIR" -ForegroundColor DarkGray
        Write-Host "[INFO]  Backup directory: $global:BACKUP_DIR" -ForegroundColor DarkGray
        return
    }

    # Stop server before install to avoid file locks on Windows
    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[Step 2/6] Stopping server before update..." -ForegroundColor DarkGray
        Action-Stop
    }

    # Init package.json if missing
    if (-not (Test-Path "$global:APP_DIR\package.json")) {
        Write-Host "[Step 3/6] Initialising npm project..." -ForegroundColor DarkGray
        Push-Location $global:APP_DIR
        npm init -y 2>&1 | Out-Null
        Pop-Location
    }

    # Install paperclipai
    Write-Host "[Step 4/6] Installing paperclipai@$latestVer..." -ForegroundColor DarkGray
    Push-Location $global:APP_DIR
    npm install paperclipai@latest 2>&1
    $rc = $LASTEXITCODE
    Pop-Location

    if ($rc -ne 0) {
        Write-Host "`n[ERROR] npm install failed with exit code $rc." -ForegroundColor Red
        if ($wasRunning) {
            Write-Host "[INFO] Server was stopped for update. Restart with: .\paperclip-npm-win.ps1 start" -ForegroundColor Yellow
        }
        return $rc
    }

    # Step 5: Rebuild native modules (sqlite3, embedded-postgres)
    Write-Host "[Step 5/6] Rebuilding native modules..." -ForegroundColor DarkGray
    Push-Location $global:APP_DIR
    npm rebuild sqlite3 @embedded-postgres/windows-x64 2>&1
    $rebuildOk = ($LASTEXITCODE -eq 0)
    Pop-Location

    # Post-rebuild: verify sqlite3 native bindings and fix if missing
    # node-sqlite3 v5.1.7 does NOT ship prebuilt binaries for Node.js v24+ (napi-v137).
    # On systems without Visual Studio C++ build tools, npm rebuild fails silently
    # because prebuild-install gets a 404 and node-gyp cannot compile from source.
    # We detect this and download the available napi-v6 binary (NAPI is forward-compatible).
    if (-not (Test-Sqlite3Binding)) {
        Write-Host "[WARN] sqlite3 native binding not found after rebuild." -ForegroundColor Yellow
        Write-Host "[FIX]  Downloading compatible prebuilt binary (napi-v6 -> napi-v137)..." -ForegroundColor DarkGray
        $fixed = Repair-Sqlite3Binding
        if (-not $fixed) {
            Write-Host "[ERROR] Could not install sqlite3 native binding." -ForegroundColor Red
            Write-Host "[INFO]  Install Visual Studio Build Tools (C++ workload) and reinstall:" -ForegroundColor Yellow
            Write-Host "[INFO]    https://visualstudio.microsoft.com/downloads/#build-tools-for-visual-studio-2022" -ForegroundColor Yellow
            if ($wasRunning) {
                Write-Host "[INFO] Server was stopped for update. Restart with: .\paperclip-npm-win.ps1 start" -ForegroundColor Yellow
            }
            return 1
        }
        Write-Host "[FIX]  sqlite3 native binding installed from prebuilt binary." -ForegroundColor Green
    }

    # Verify CLI binary exists
    if (Test-CliAvailable) {
        Write-Host "[Step 6/6] Verifying installation..." -ForegroundColor DarkGray
        $newVer = (& cmd /c "$($global:CLI_PATH) --version" 2>&1).Trim()
        Write-Host "[SUCCESS] paperclipai $newVer installed at $global:APP_DIR" -ForegroundColor Green
        Write-Host "[INFO]  Data directory:   $global:DATA_DIR" -ForegroundColor DarkGray
        Write-Host "[INFO]  Backup directory: $global:BACKUP_DIR" -ForegroundColor DarkGray
    } else {
        Write-Host "`n[ERROR] paperclipai binary not found after install." -ForegroundColor Red
        if ($wasRunning) {
            Write-Host "[INFO] Server was stopped for update. Restart with: .\paperclip-npm-win.ps1 start" -ForegroundColor Yellow
        }
        return 1
    }

    # Restart server if it was running before
    if ($wasRunning) {
        Write-Host "[INFO] Checking database before restart..." -ForegroundColor DarkGray
        Repair-Database -Verbose | Out-Null
        Write-Host "[INFO] Restarting server after update..." -ForegroundColor DarkGray
        Action-Start
    }
}

function Action-UninstallApp {
    Write-Host "`n[Action] Uninstalling Paperclip from $global:APP_DIR..." -ForegroundColor Magenta

    $serverRunning = Test-ServerRunning
    if ($serverRunning) {
        Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
        Action-Stop
    }

    Write-Host "[Step 2/3] Removing app directory..." -ForegroundColor DarkGray
    Remove-Item -Path "$global:APP_DIR\node_modules" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "$global:APP_DIR\package.json" -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "$global:APP_DIR\package-lock.json" -Force -ErrorAction SilentlyContinue

    Write-Host "[Step 3/3] Removing data..." -ForegroundColor DarkGray
    Remove-Item -Path $global:DATA_DIR -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $global:PID_FILE -Force -ErrorAction SilentlyContinue

    Write-Host "`n[SUCCESS] Uninstall complete." -ForegroundColor Green
}

# ==================================================================
# Data Management
# ==================================================================

function Action-Backup {
    Write-Host "`n[Action] Backing up Paperclip data..." -ForegroundColor Green

    $dataPath = "$global:DATA_DIR\instances\default"
    if (-not (Test-Path $dataPath)) {
        Write-Host "[ERROR] No data found at $dataPath" -ForegroundColor Red
        Write-Host "        Run [9] First-Time Setup first." -ForegroundColor Red
        return
    }

    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[Step 1/4] Stopping server for consistent backup..." -ForegroundColor DarkGray
        Action-Stop
    }

    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $filename = "paperclip-data-$timestamp.tar.gz"
    $backupFile = "$global:BACKUP_DIR\$filename"

    Write-Host "[Step 2/4] Creating backup: $backupFile" -ForegroundColor DarkGray
    Ensure-Dirs

    # Archive from within DATA_DIR so tar entries are ./instances/... etc.
    # Restore extracts back to DATA_DIR — no parent/leaf path assumptions.
    $prevDir = Get-Location
    Set-Location $global:DATA_DIR
    & $global:TAR_EXE -czf "$backupFile" `
        --exclude="instances/default/workspaces/*/node_modules" `
        --exclude="instances/default/workspaces/*/apps/*/node_modules" `
        --exclude="instances/default/workspaces/*/.github" `
        "."
    Set-Location $prevDir

    if (Test-Path $backupFile) {
        $size = "{0:N1} MB" -f ((Get-Item $backupFile).Length / 1MB)
        Write-Host "[Step 3/4] Backup created: $size" -ForegroundColor Green
    } else {
        Write-Host "[ERROR] Backup file was not created." -ForegroundColor Red
        Set-Location $prevDir
        return
    }

    if ($wasRunning) {
        Write-Host "[Step 4/4] Restarting server..." -ForegroundColor DarkGray
        Action-Start
    }

    Write-Host "`n[SUCCESS] Backup saved to: $backupFile" -ForegroundColor Green
}

function Action-Restore {
    Write-Host "`n[Action] Restore Paperclip data" -ForegroundColor Magenta

    if (-not (Test-Path $global:BACKUP_DIR)) {
        Write-Host "[ERROR] Backup directory not found: $global:BACKUP_DIR" -ForegroundColor Red
        return
    }

    $backups = Get-ChildItem -Path $global:BACKUP_DIR -Filter "paperclip-*.tar.gz" -File |
        Sort-Object LastWriteTime -Descending

    if ($backups.Count -eq 0) {
        Write-Host "[INFO] No backup files found in $global:BACKUP_DIR" -ForegroundColor Yellow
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

    $selected = $backups[$idx].FullName
    Write-Host "`n[Restoring] $($backups[$idx].Name)" -ForegroundColor Green

    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
        Action-Stop
    }

    Write-Host "[Step 2/3] Extracting backup to $global:DATA_DIR..." -ForegroundColor DarkGray
    Ensure-Dirs
    $prevDir = Get-Location
    Set-Location $global:DATA_DIR
    & $global:TAR_EXE -xzf "$selected"
    Set-Location $prevDir
    Write-Host "[INFO] Restore complete." -ForegroundColor Green

    if ($wasRunning) {
        Write-Host "[Step 3/3] Restarting server..." -ForegroundColor DarkGray
        Action-Start
    }

    Write-Host "`n[SUCCESS] Data restored from $($backups[$idx].Name)" -ForegroundColor Green
}

# ==================================================================
# Package Management & Logs
# ==================================================================

# ==================================================================
# Alias Installation (PowerShell Profile + Git-Bash .bashrc)
# ==================================================================

function Action-InstallAliases {
    Write-Host "`n[Action] Installing Paperclip shell aliases..." -ForegroundColor Magenta

    $pwshProfileDir  = Split-Path $PROFILE -Parent
    $pwshProfile     = $PROFILE
    $bashrcPath      = Join-Path $HOME '.bashrc'

    $pwshBlock = @'

# === Paperclip aliases (auto-generated by paperclip-npm-win.ps1) ===
$PaperclipBin = '{0}'
$PcScriptDir  = '{1}'
$PcLogFile    = '{2}'

function paperclipai {{ & $PaperclipBin @args }}

function pc-start  {{ & "$PcScriptDir\paperclip-npm-win.ps1" start }}
function pc-stop   {{ & "$PcScriptDir\paperclip-npm-win.ps1" stop }}
function pc-status {{ & "$PcScriptDir\paperclip-npm-win.ps1" status }}
function pc-fix-db {{ & "$PcScriptDir\paperclip-if-fix-db.ps1" @args }}
function pc-logs   {{ Get-Content $PcLogFile -Tail 40 -Wait }}
function pc-menu   {{ & "$PcScriptDir\paperclip-npm-win.ps1" }}
'@ -f $global:CLI_PATH, $PSScriptRoot, $global:LOG_FILE

    $bashBlock = @'
# === Paperclip aliases (auto-generated by paperclip-npm-win.ps1) ===
alias paperclipai='{0}'
alias pc-start='pwsh -ExecutionPolicy Bypass -File "{1}\paperclip-npm-win.ps1" start'
alias pc-stop='pwsh -ExecutionPolicy Bypass -File "{1}\paperclip-npm-win.ps1" stop'
alias pc-status='pwsh -ExecutionPolicy Bypass -File "{1}\paperclip-npm-win.ps1" status'
alias pc-fix-db='pwsh -ExecutionPolicy Bypass -File "{1}\paperclip-if-fix-db.ps1"'
alias pc-logs='pwsh -ExecutionPolicy Bypass -Command "Get-Content {2} -Tail 40 -Wait"'
alias pc-menu='pwsh -ExecutionPolicy Bypass -File "{1}\paperclip-npm-win.ps1"'
'@ -f ($global:CLI_PATH -replace '\\', '/'), ($PSScriptRoot -replace '\\', '/'), ($global:LOG_FILE -replace '\\', '/')

    $marker = '# === Paperclip aliases'

    # --- PowerShell Profile ---
    if (-not (Test-Path $pwshProfileDir)) {
        New-Item -ItemType Directory -Path $pwshProfileDir -Force | Out-Null
    }
    $existingPwsh = if (Test-Path $pwshProfile) { Get-Content $pwshProfile -Raw } else { '' }
    if ($existingPwsh -match [regex]::Escape($marker)) {
        $updatedPwsh = $existingPwsh -replace "(?s)$([regex]::Escape($marker)).*?(?=\n# ===|\n*$)", $pwshBlock.TrimEnd()
        [System.IO.File]::WriteAllText($pwshProfile, $updatedPwsh, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [UPDATED] PowerShell: $pwshProfile" -ForegroundColor Green
    } else {
        $sep = if ($existingPwsh -and $existingPwsh[-1] -ne "`n") { "`n`n" } else { "`n" }
        [System.IO.File]::AppendAllText($pwshProfile, $sep + $pwshBlock + "`n", [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [CREATED] PowerShell: $pwshProfile" -ForegroundColor Green
    }

    # --- Git-Bash .bashrc ---
    $existingBash = if (Test-Path $bashrcPath) { Get-Content $bashrcPath -Raw } else { '' }
    if ($existingBash -match [regex]::Escape($marker)) {
        $updatedBash = $existingBash -replace "(?s)$([regex]::Escape($marker)).*?(?=\n# ===|\n*$)", $bashBlock.TrimEnd()
        [System.IO.File]::WriteAllText($bashrcPath, $updatedBash, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [UPDATED] Git-Bash:   $bashrcPath" -ForegroundColor Green
    } else {
        $sep = if ($existingBash -and $existingBash[-1] -ne "`n") { "`n`n" } else { "`n" }
        [System.IO.File]::AppendAllText($bashrcPath, $sep + $bashBlock + "`n", [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [CREATED] Git-Bash:   $bashrcPath" -ForegroundColor Green
    }

    Write-Host ""
    Write-Host "  Aliases installed:" -ForegroundColor Cyan
    Write-Host "    paperclipai        CLI direct invocation" -ForegroundColor Gray
    Write-Host "    pc-start           Start server (background)" -ForegroundColor Gray
    Write-Host "    pc-stop            Stop server" -ForegroundColor Gray
    Write-Host "    pc-status          Server + env overview" -ForegroundColor Gray
    Write-Host "    pc-fix-db          Repair database state" -ForegroundColor Gray
    Write-Host "    pc-logs            Tail server log" -ForegroundColor Gray
    Write-Host "    pc-menu            Interactive menu" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  Reload shell or run:" -ForegroundColor Yellow
    Write-Host "    PowerShell:  . `$PROFILE" -ForegroundColor Gray
    Write-Host "    Git-Bash:    source ~/.bashrc" -ForegroundColor Gray
}

function Action-Logs {
    Write-Host "`n[Action] Viewing Paperclip server logs..." -ForegroundColor DarkGray

    if (-not (Test-Path $global:LOG_FILE)) {
        Write-Host "[INFO] Log file does not exist yet: $global:LOG_FILE" -ForegroundColor Yellow
        Write-Host "[INFO] Start the server first to generate logs." -ForegroundColor Yellow
        return
    }

    Write-Host "[INFO] Showing tail of $global:LOG_FILE (Press Ctrl+C to stop)" -ForegroundColor DarkGray
    Write-Host ""
    Get-Content -Path $global:LOG_FILE -Wait -Tail 50
}

# ==================================================================
# Test Suite (CLI Test Mode)
# ==================================================================

function Invoke-Test {
    param(
        [string]$Target = "all"
    )

    Write-Host "`n========================================" -ForegroundColor Magenta
    Write-Host "  Paperclip NPM Manager — Test Suite" -ForegroundColor Magenta
    Write-Host "========================================" -ForegroundColor Magenta
    Write-Host ""

    $results = [System.Collections.Generic.List[object]]::new()

    function Run-Test {
        param([string]$Name, [scriptblock]$Test, [bool]$Required = $true)
        Write-Host -NoNewline "  [$Name] ... " -ForegroundColor Cyan
        try {
            $result = & $Test
            if ($result) {
                Write-Host "PASS" -ForegroundColor Green
                $results.Add([PSCustomObject]@{Name=$Name;Result='PASS'})
            } else {
                if ($Required) {
                    Write-Host "FAIL" -ForegroundColor Red
                    $results.Add([PSCustomObject]@{Name=$Name;Result='FAIL'})
                } else {
                    Write-Host "SKIP (optional)" -ForegroundColor Yellow
                    $results.Add([PSCustomObject]@{Name=$Name;Result='SKIP'})
                }
            }
        } catch {
            Write-Host "ERROR: $_" -ForegroundColor Red
            $results.Add([PSCustomObject]@{Name=$Name;Result='FAIL'})
        }
    }

    # Environment tests
    Write-Host "[Environment Checks]" -ForegroundColor Cyan
    Run-Test "node >= 20 installed" { Test-NodeInstalled }
    if (Test-NodeInstalled) {
        Run-Test "npm available" { Test-NpmAvailable }
    } else {
        Write-Host "  [npm available] ... SKIP (no node)" -ForegroundColor Yellow
        $results.Add([PSCustomObject]@{Name='npm available';Result='SKIP'})
    }

    # CLI test
    Write-Host "`n[CLI Checks]" -ForegroundColor Cyan
    Run-Test "paperclipai available (npx)" { Test-CliAvailable } -Required $false

    # Port test
    Write-Host "`n[Port Check]" -ForegroundColor Cyan
    Run-Test "port $global:PORT not blocked" { -not (Test-ServerRunning) } -Required $false

    # Config tests
    Write-Host "`n[Config Checks]" -ForegroundColor Cyan
    Run-Test "DATA_DIR path valid" { Test-Path $global:DATA_DIR }
    Run-Test "BACKUP_DIR exists or creatable" {
        try { Ensure-Dirs; Test-Path $global:BACKUP_DIR } catch { $false }
    }

    # Function existence tests
    Write-Host "`n[Function Checks]" -ForegroundColor Cyan
    $funcs = @(
        "Test-NodeInstalled", "Test-NpmAvailable", "Test-CliAvailable",
        "Test-ServerRunning", "Get-ServerPid", "Ensure-Dirs",
        "Invoke-Paperclip", "Write-Banner", "Write-Menu",
        "Action-Start", "Action-Stop", "Action-Restart",
        "Action-Status", "Action-Doctor", "Action-Configure", "Action-Onboard",
        "Action-Backup", "Action-Restore",
        "Action-Logs", "Action-InstallApp", "Action-UninstallApp",
        "Action-InstallAutoStart", "Action-RemoveAutoStart", "Test-AutoStartEnabled",
        "Invoke-Test"
    )
    foreach ($f in $funcs) {
        Run-Test "function $f defined" { $null -ne (Get-Command $f -ErrorAction SilentlyContinue) }
    }

    # Summary
    $passCount = ($results | Where-Object { $_.Result -eq 'PASS' }).Count
    $failCount = ($results | Where-Object { $_.Result -eq 'FAIL' }).Count
    $skipCount = ($results | Where-Object { $_.Result -eq 'SKIP' }).Count

    Write-Host "`n========================================" -ForegroundColor Magenta
    Write-Host "  Results: $passCount passed, $failCount failed, $skipCount skipped" -ForegroundColor $(if ($failCount -eq 0) { 'Green' } else { 'Red' })
    Write-Host "========================================" -ForegroundColor Magenta
    Write-Host ""
}

# ==================================================================
# Banner & Menu
# ==================================================================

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
    Write-Host "  Paperclip NPM Manager (Windows)        " -ForegroundColor Cyan
    Write-Host "  Status: $statusText                        " -ForegroundColor $statusColor
    Write-Host "  UI:     $global:UI_URL                 " -ForegroundColor DarkGray
    Write-Host "  Data:   $global:DATA_DIR" -ForegroundColor DarkGray
    if (Test-AutoStartEnabled) {
        Write-Host "  Boot:   AUTO-START ENABLED             " -ForegroundColor Green
    } else {
        Write-Host "  Boot:   manual start only              " -ForegroundColor DarkGray
    }
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}

function Write-Menu {
    Write-Host "  [1] Start Server        - paperclipai run (background)" -ForegroundColor Cyan
    Write-Host "  [2] Stop Server         - pg_ctl graceful PG stop + stop Node" -ForegroundColor Cyan
    Write-Host "  [3] Restart Server      - stop then start" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [4] Check Status        - server, env, data overview" -ForegroundColor Yellow
    Write-Host "  [5] Run Doctor          - paperclipai doctor (diagnostics)" -ForegroundColor Yellow
    Write-Host "  [6] Configure           - paperclipai configure (edit settings)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  [7] Backup Data         - stop, tar.gz data, restart" -ForegroundColor Green
    Write-Host "  [8] Restore Data        - pick a backup to restore" -ForegroundColor Green
    Write-Host ""
    Write-Host "  [9] First-Time Setup    - paperclipai onboard --yes" -ForegroundColor DarkYellow
    Write-Host "  [L] View Server Logs    - tail server log" -ForegroundColor DarkYellow
    Write-Host ""
    Write-Host "  [I] Install / Update App - npm install paperclipai to $global:APP_DIR" -ForegroundColor Green
    Write-Host "  [U] Uninstall App        - remove app + data" -ForegroundColor Red
    Write-Host ""
    Write-Host "  [A] Enable Auto-Start   - start server hidden at Windows logon" -ForegroundColor Magenta
    Write-Host "  [D] Disable Auto-Start  - remove scheduled task" -ForegroundColor Magenta
    Write-Host ""
    Write-Host "  [S] Setup Aliases       - install paperclip aliases (pwsh + git-bash)" -ForegroundColor Magenta
    Write-Host "  [T] Run Test Suite      - verify all functions work" -ForegroundColor Magenta
    Write-Host "  [0] Exit                - quit menu" -ForegroundColor Gray
    Write-Host ""
}
# ==================================================================
# Interactive Menu
# ==================================================================

function Show-InteractiveMenu {
    while ($true) {
        Clear-Host
        Write-Banner
        Write-Menu

        $choice = Read-Host "Select an option"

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
            { $_ -eq "L" -or $_ -eq "l" } { Action-Logs; break }
            { $_ -eq "I" -or $_ -eq "i" } { Action-InstallApp; break }
            { $_ -eq "U" -or $_ -eq "u" } { Action-UninstallApp; break }
            { $_ -eq "A" -or $_ -eq "a" } { Action-InstallAutoStart; break }
            { $_ -eq "D" -or $_ -eq "d" } { Action-RemoveAutoStart; break }
            { $_ -eq "S" -or $_ -eq "s" } { Action-InstallAliases; break }
            { $_ -eq "T" -or $_ -eq "t" } { Invoke-Test; break }
            "0" {
                Write-Host "`nGoodbye!" -ForegroundColor Cyan
                exit 0
            }
            default {
                Write-Host "`nInvalid option. Choose 0-9, I, L, A, D, U, T, S." -ForegroundColor Red
            }
        }

        Write-Host "`nPress Enter to return to menu..." -ForegroundColor DarkGray
        Read-Host | Out-Null
    }
}

# ==================================================================
# One-Shot Mode
# ==================================================================

function Run-OneShot {
    param([string]$Cmd)

    switch ($Cmd.ToLower()) {
        "start"       { Action-Start; break }
        "stop"        { Action-Stop; break }
        "restart"     { Action-Restart; break }
        "status"      { Action-Status; break }
        "doctor"      { Action-Doctor; break }
        "configure"   { Action-Configure; break }
        "onboard"     { Action-Onboard; break }
        "backup"      { Action-Backup; break }
        "restore"     { Action-Restore; break }
        "install"     { Action-InstallApp; break }
        "uninstall"   { Action-UninstallApp; break }
        "logs"        { Action-Logs; break }
        "test"        { Invoke-Test; break }
        "autostart"   { Action-InstallAutoStart; break }
        "noautostart" { Action-RemoveAutoStart; break }
        "aliases"     { Action-InstallAliases; break }
        default {
            Write-Host "Unknown command: $Cmd" -ForegroundColor Red
            Write-Host "Valid: start, stop, restart, status, doctor, configure, onboard, backup, restore, install, uninstall, logs, test, autostart, noautostart, aliases" -ForegroundColor Gray
            exit 1
        }
    }
}

# ==================================================================
# Main
# ==================================================================

if (-not (Test-NodeInstalled)) {
    Write-Host "ERROR: Node.js 20+ not found. Install it from https://nodejs.org" -ForegroundColor Red
    exit 1
}

if ($Command) {
    Run-OneShot -Cmd $Command
} else {
    Show-InteractiveMenu
}
