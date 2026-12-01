# Paperclip Source-Code Manager (Windows Native)
#
# Usage:
#   .\paperclip-src-win.ps1              # Interactive menu
#   .\paperclip-src-win.ps1 start        # One-shot command
#   .\paperclip-src-win.ps1 test         # Run test suite
#
# Requirements: Node.js 20+, pnpm, Windows 10+
# Source repo must be at $REPO_DIR

#requires -Version 7

param(
    [Parameter(Mandatory = $false)]
    [string]$Command
)

$ErrorActionPreference = "Stop"

# ==================================================================
# Path Setup (Windows needs sh from Git for pnpm lifecycle scripts)
# ==================================================================
$gitUsrBin = "C:\Program Files\Git\usr\bin"
if (Test-Path "$gitUsrBin\sh.exe") {
    $env:PATH = "$gitUsrBin;$env:PATH"
}

# Repo pins pnpm via packageManager (corepack). pnpm install output is captured
# into a variable, which would hide corepack's "download? [Y/n]" prompt and hang
# forever waiting on stdin. Auto-accept corepack downloads instead.
$env:COREPACK_ENABLE_DOWNLOAD_PROMPT = "0"

# ==================================================================
# Config
# ==================================================================
$global:REPO_DIR   = "E:\__work\__github\__cc_opc\01.paperclip"
$global:APP_DIR    = "E:\__work\__paperclip\app"
$global:DATA_DIR   = "$global:APP_DIR\data"
$global:BACKUP_DIR = "E:\__work\__paperclip\backup"
$global:LOG_DIR    = "$global:DATA_DIR\instances\default\logs"
$global:LOG_FILE   = "$global:LOG_DIR\server.log"
$global:PID_FILE   = "$global:DATA_DIR\paperclip.pid"
$global:PORT       = 3100
$global:UI_URL     = "http://127.0.0.1:$global:PORT"
$global:TAR_EXE    = if (Test-Path "C:\Windows\System32\tar.exe") { "C:\Windows\System32\tar.exe" } else { "tar" }

# Source-specific paths (native modules live in repo pnpm store)
# node_modules is linked from APP_DIR to REPO_DIR via junction
$global:CLI_JS             = "$global:REPO_DIR\cli\dist\index.js"
$global:CLI_TSX            = "$global:REPO_DIR\cli\node_modules\tsx\dist\cli.mjs"
$global:CLI_SRC            = "$global:REPO_DIR\cli\src\index.ts"
$global:NODE_MODULES       = "$global:REPO_DIR\node_modules"
$global:APP_NODE_MODULES   = "$global:APP_DIR\node_modules"
$global:DB_DIR             = "$global:DATA_DIR\instances\default\db"

# Dynamically resolve native module paths (pnpm uses .pnpm virtual store)
function Resolve-NativeModulePath {
    param([string]$PackageName, [string]$RelativePath)
    # First try root node_modules (npm / hoisted pnpm)
    $rootPath = "$global:NODE_MODULES\$PackageName\$RelativePath"
    if (Test-Path $rootPath) { return $rootPath }
    # Try .pnpm virtual store (strict pnpm isolation)
    # pnpm converts / to + in package directory names
    $pnpmDir = "$global:NODE_MODULES\.pnpm"
    if (Test-Path $pnpmDir) {
        $pnpmPkgName = $PackageName.Replace('/', '+')
        $dirs = Get-ChildItem -Path $pnpmDir -Directory -Filter "${pnpmPkgName}@*" -ErrorAction SilentlyContinue
        foreach ($d in $dirs) {
            $nestedPath = "$($d.FullName)\node_modules\$PackageName\$RelativePath"
            if (Test-Path $nestedPath) { return $nestedPath }
        }
    }
    # Fallback: try root path anyway
    return $rootPath
}
$global:PG_CTL_EXE = Resolve-NativeModulePath -PackageName "@embedded-postgres/windows-x64" -RelativePath "native\bin\pg_ctl.exe"

# ==================================================================
# Node_modules Junction
# ==================================================================

function Ensure-NodeModulesJunction {
    <#
    .SYNOPSIS
    Create a directory junction from APP_DIR\node_modules -> REPO_DIR\node_modules.
    This lets the app directory have its own node_modules without duplicating files.
    #>
    if (Test-Path $global:APP_NODE_MODULES) {
        # Already exists — verify it's a junction/reparse point
        $item = Get-Item $global:APP_NODE_MODULES -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            return $true
        }
        # Exists but not a junction — remove and recreate
        Write-Host "[INFO] Removing stale node_modules at $global:APP_NODE_MODULES..." -ForegroundColor DarkGray
        Remove-Item $global:APP_NODE_MODULES -Recurse -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    # Ensure APP_DIR exists
    if (-not (Test-Path $global:APP_DIR)) {
        New-Item -ItemType Directory -Path $global:APP_DIR -Force | Out-Null
    }

    Write-Host "[INFO] Creating junction: $global:APP_NODE_MODULES -> $global:NODE_MODULES" -ForegroundColor DarkGray
    try {
        New-Item -ItemType Junction -Path $global:APP_NODE_MODULES -Target $global:NODE_MODULES -Force | Out-Null
        Write-Host "[INFO] Junction created." -ForegroundColor Green
        return $true
    } catch {
        Write-Host "[WARN] Could not create junction: $_" -ForegroundColor Yellow
        Write-Host "[INFO]  Try running as Administrator, or create manually:" -ForegroundColor Yellow
        Write-Host "[INFO]    cmd /c mklink /J `"$global:APP_NODE_MODULES`" `"$global:NODE_MODULES`"" -ForegroundColor Yellow
        return $false
    }
}

# ==================================================================
# Core Helpers
# ==================================================================

function Start-PaperclipServer {
    <#
    .SYNOPSIS
    Launch paperclipai via paperclip-daemon-src.ps1 (the single, canonical
    launch path). The daemon does pre-flight (junction, DB repair, CLI/node
    checks), sets required child env vars, writes the PID file, and exits.
    We then read the PID back so callers can keep their own health checks.

    We invoke the daemon with Start-Process -Wait rather than `& pwsh -File`
    because in an interactive pwsh session the latter can hang on inherited
    stdin/stdout handles even after the child has exited — Start-Process
    waits explicitly on the spawned PID and returns as soon as the daemon
    process is gone, regardless of pipe state.
    #>
    $daemonScript = Join-Path $PSScriptRoot "paperclip-daemon-src.ps1"
    if (-not (Test-Path $daemonScript)) {
        throw "Daemon launcher not found: $daemonScript"
    }

    $daemonProc = Start-Process -FilePath pwsh `
                                -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$daemonScript`"", "-NoWait") `
                                -PassThru `
                                -WindowStyle Hidden
    # -Wait blocks until the *daemon pwsh* process exits; the node child it
    # spawned lives on independently (we redirected node's stdio via the
    # daemon's Start-Process call so it doesn't share the daemon's pipes).
    $daemonProc | Wait-Process -Timeout 60 -ErrorAction SilentlyContinue
    if (-not $daemonProc.HasExited) {
        try { Stop-Process -Id $daemonProc.Id -Force -ErrorAction SilentlyContinue } catch {}
        throw "Daemon launcher did not exit within 60s — see $global:LOG_DIR\daemon.log"
    }

    $pidRaw = Get-Content $global:PID_FILE -Raw -ErrorAction SilentlyContinue
    $m = [regex]::Match("$pidRaw", '\d+')
    if (-not $m.Success) {
        throw "Daemon did not write a PID to $global:PID_FILE — see $global:LOG_DIR\daemon.log"
    }
    $proc = Get-Process -Id ([int]$m.Value) -ErrorAction SilentlyContinue
    if (-not $proc) {
        throw "Daemon-launched server PID $($m.Value) is not running — see $global:LOG_DIR\daemon.log"
    }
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

function Test-PnpmAvailable {
    try {
        $null = Get-Command pnpm -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Test-CliAvailable {
    # Check if CLI is runnable (tsx source mode is always available if repo is set up)
    return (Test-Path $global:CLI_TSX) -and (Test-Path $global:CLI_SRC)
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
        $nodeBin = (Get-Command node).Source
        # Default: tsx source mode (most reliable in pnpm workspace)
        $argList = @($global:CLI_TSX, $global:CLI_SRC)
        $parts = $Arguments.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
        $subCmd = $parts | Where-Object { $_ -notlike '-*' } | Select-Object -First 1
        $idx = [array]::IndexOf($parts, $subCmd)
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $argList += $parts[$i]
            if ($i -eq $idx) {
                $argList += "-d"
                $argList += $global:DATA_DIR
            }
        }
        $proc = Start-Process -FilePath $nodeBin -ArgumentList $argList -NoNewWindow -Wait -PassThru -WorkingDirectory $global:APP_DIR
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

    # The embedded postgres belongs to the Paperclip app. It is only legitimately
    # in use when the APP itself (HTTP port) is serving. If the app port is DOWN,
    # any running postgres / paperclip node process is an orphan from a crashed
    # start and MUST be cleaned — otherwise it permanently blocks restart.
    $appHealthy = Test-ServerRunning
    if ($appHealthy) {
        Write-Host "[Repair] Paperclip app is serving on port $($global:PORT) — preserving live database." -ForegroundColor Green
    }

    if ($Verbose) { Write-Host "`n[Repair] Checking for database issues..." -ForegroundColor Cyan }

    # 1. Check for stale postmaster.pid
    if (Test-Path $pidFile) {
        $pidContent = Get-Content $pidFile -Raw
        $pidLine = ($pidContent -split "`r?`n")[0]
        Write-Host "[Repair] Found postmaster.pid (PID: $pidLine)" -ForegroundColor Yellow

        $process = Get-Process -Id $pidLine -ErrorAction SilentlyContinue
        if ($process) {
            # Postgres is only "live" if the Paperclip app (HTTP port) is serving.
            # A postmaster listening on its own port while the app is down is an
            # orphan from a crashed start and blocks the next launch — kill it.
            if ($appHealthy) {
                Write-Host "[Repair] App serving on port $($global:PORT) — postgres PID $pidLine is live, skipping kill." -ForegroundColor Green
            } else {
                Write-Host "[Repair] App port $($global:PORT) down — postgres PID $pidLine is an orphan, stopping (tree kill)..." -ForegroundColor Yellow
                # Fix 3: Stop-Process -Force kills only the postmaster and orphans its child
                # postgres workers on Windows (no process-tree kill). taskkill /T /F kills the
                # whole tree so children don't accumulate across restarts.
                & taskkill /PID ($pidLine.Trim()) /T /F 2>&1 | Out-Null
                Start-Sleep -Seconds 2
            }
        } else {
            Write-Host "[Repair] PID $pidLine not running - stale file." -ForegroundColor DarkGray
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

    # 4. Kill lingering postgres processes (orphans when the app port is down)
    $postgresProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    if ($postgresProcs) {
        if ($appHealthy) {
            Write-Host "[Repair] $($postgresProcs.Count) postgres process(es) running and app is serving on port $($global:PORT) — skipping kill." -ForegroundColor Green
        } else {
            Write-Host "[Repair] App port $($global:PORT) down — stopping $($postgresProcs.Count) orphaned postgres process(es) (tree kill)..." -ForegroundColor Yellow
            foreach ($pp in $postgresProcs) { & taskkill /PID $pp.Id /T /F 2>&1 | Out-Null }
            Start-Sleep -Seconds 2
            $fixedSomething = $true
        }
    }

    # 4b. Kill orphaned paperclipai node processes (stuck 'run --repair' from
    #     failed starts). Only when the app port is down, so a healthy server is
    #     never disturbed. These keep the orphaned postmaster alive otherwise.
    if (-not $appHealthy) {
        foreach ($np in (Get-Process -Name "node" -ErrorAction SilentlyContinue)) {
            try {
                $cmdLine = (Get-CimInstance Win32_Process -Filter "ProcessId = $($np.Id)").CommandLine
                if ($cmdLine -match 'cli[/\\](?:dist[/\\]index\.js|src[/\\]index\.ts)') {
                    Write-Host "[Repair] Stopping orphaned paperclipai node process PID $($np.Id)..." -ForegroundColor Yellow
                    Stop-Process -Id $np.Id -Force -ErrorAction SilentlyContinue
                    $fixedSomething = $true
                }
            } catch { }
        }
        if ($fixedSomething) { Start-Sleep -Seconds 1 }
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
    Write-Host "`n[Action] Starting Paperclip server (source mode)..." -ForegroundColor Green
    Ensure-Dirs

    # Ensure node_modules junction exists (server needs it in APP_DIR)
    if (-not (Test-Path $global:APP_NODE_MODULES)) {
        Ensure-NodeModulesJunction | Out-Null
    }

    if (Test-ServerRunning) {
        Write-Host "[INFO] Server is already running at $global:UI_URL" -ForegroundColor Green
        return
    }

    # Always fix stale DB state before launching
    Repair-Database | Out-Null

    # Fresh-rebuild detection: sync/rebuild (git reset --hard + pnpm install +
    # esbuild) rewrites the whole repo tree minutes before this launch, so every
    # file node touches is "new" to Defender's on-access scan. First boot then
    # sits blocked in I/O with ~zero node/esbuild CPU and zero log output — the
    # 45s stall window false-kills a healthy cold start, and the retry dies the
    # same way (killing doesn't scan anything). Observed scan penalty: ~100s.
    # Widen the window past it.
    $freshBuild = $false
    foreach ($f in @($global:CLI_JS, (Join-Path $global:NODE_MODULES ".modules.yaml"))) {
        if ((Test-Path $f) -and (Get-Item $f).LastWriteTime -gt (Get-Date).AddMinutes(-15)) {
            $freshBuild = $true
            break
        }
    }
    $stallWindow = if ($freshBuild) { 150 } else { 45 }
    if ($freshBuild) {
        Write-Host "[INFO] Rebuilt within the last 15 min - first boot pays a Defender on-access scan penalty; stall window = ${stallWindow}s." -ForegroundColor DarkYellow
    }

    # Launch paperclipai run in background (no window)
    Write-Host "[INFO]  Launching: paperclipai run -d $($global:DATA_DIR) --repair (background)" -ForegroundColor DarkGray
    Write-Host "[INFO]  Log: $global:LOG_FILE" -ForegroundColor DarkGray
    Write-Host "[INFO]  Daemon log: $global:LOG_DIR\daemon.log" -ForegroundColor DarkGray

    $proc = Start-PaperclipServer

    # Save PID
    $proc.Id | Out-File -FilePath $global:PID_FILE -Force
    Write-Host "[INFO] Process PID: $($proc.Id)" -ForegroundColor DarkGray

    # Wait for health check — with stall detection. Known failure mode: the app
    # spawns embedded PG but never observes its stderr "ready" line (seen after
    # unclean postmaster kills). Process stays alive but idle, port never opens,
    # log goes silent. Detect via log-file + CPU inactivity and recover with a
    # full clean sweep instead of waiting out the full timeout.
    function Wait-ServerUp {
        param([int]$ProcId, [int]$MaxSeconds, [int]$StallSeconds = 45)
        $lastLogWrite = [DateTime]::MinValue
        $lastCpu = 0
        $lastProgress = Get-Date
        for ($i = 1; $i -le $MaxSeconds; $i++) {
            Start-Sleep -Seconds 1
            if (Test-ServerRunning) { return $true }
            $p = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
            if (-not $p) { return $false }
            if (Test-Path $global:LOG_FILE) {
                $w = (Get-Item $global:LOG_FILE).LastWriteTime
                if ($w -gt $lastLogWrite) { $lastLogWrite = $w; $lastProgress = Get-Date }
            }
            # CPU advancing means real work (e.g. vite re-optimize with silent log)
            if ($p.CPU -gt $lastCpu + 0.5) { $lastCpu = $p.CPU; $lastProgress = Get-Date }
            if (((Get-Date) - $lastProgress).TotalSeconds -ge $StallSeconds) {
                Write-Host "[WARN] Startup stalled: no log/CPU progress for ${StallSeconds}s." -ForegroundColor Yellow
                return $false
            }
            if ($i % 10 -eq 0) {
                Write-Host "[INFO] Still waiting... (${i}s / ${MaxSeconds}s)" -ForegroundColor DarkGray
            }
        }
        return $false
    }

    Write-Host "[INFO] Waiting for server to become ready (max 150s; first boot after a deps change re-optimizes vite)..." -ForegroundColor DarkGray
    $up = Wait-ServerUp -ProcId $proc.Id -MaxSeconds 150 -StallSeconds $stallWindow
    if ($up) {
        Write-Host "`n[SUCCESS] Server is running at $global:UI_URL" -ForegroundColor Green
        return
    }

    $alive = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
    if ($alive) {
        Write-Host "[INFO] Killing stalled process tree (PID $($proc.Id))..." -ForegroundColor DarkGray
        & taskkill /PID $proc.Id /T /F 2>&1 | Out-Null
        Start-Sleep -Seconds 2
    } else {
        Write-Host "`n[ERROR] Server process died during startup." -ForegroundColor Red
    }

    # Full sweep (orphaned PG/node + lock files), then retry once
    Write-Host "[INFO] Running database diagnostics and clean sweep..." -ForegroundColor DarkGray
    Repair-Database -Verbose | Out-Null

    $retryMax = if ($freshBuild) { 150 } else { 90 }
    Write-Host "`n[INFO] Retrying start (max ${retryMax}s)..." -ForegroundColor Cyan
    $proc = Start-PaperclipServer
    $proc.Id | Out-File -FilePath $global:PID_FILE -Force
    $up = Wait-ServerUp -ProcId $proc.Id -MaxSeconds $retryMax -StallSeconds $stallWindow
    if ($up) {
        Write-Host "`n[SUCCESS] Server is running at $global:UI_URL" -ForegroundColor Green
        return
    }

    Write-Host "`n[ERROR] Server failed to start after clean-sweep retry." -ForegroundColor Red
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
        Write-Host "[INFO] pg_ctl.exe not found - skipping graceful PG stop." -ForegroundColor DarkGray
        return $false
    }
    if (-not (Test-Path $global:DB_DIR)) {
        Write-Host "[INFO] DB dir not found - skipping graceful PG stop." -ForegroundColor DarkGray
        return $false
    }
    if (-not (Test-Path (Join-Path $global:DB_DIR "PG_VERSION"))) {
        return $false
    }

    # Pre-check: if postmaster.pid exists but its PID is dead, pg_ctl -w would
    # wait the full timeout in vain (Windows may recycle the PID). Skip straight
    # to the fallback path, which cleans up the stale files.
    $pidFile = Join-Path $global:DB_DIR "postmaster.pid"
    if (Test-Path $pidFile) {
        $pgPid = [int](Get-Content $pidFile -TotalCount 1).Trim()
        $pgProc = Get-Process -Id $pgPid -ErrorAction SilentlyContinue
        if (-not $pgProc -or $pgProc.ProcessName -ne 'postgres') {
            # Dead, or PID recycled by an unrelated process - pg_ctl -w would
            # wait in vain. Fall through to the cleanup path instead.
            Write-Host "[INFO] postmaster.pid PID $pgPid is not a live postgres process - skipping pg_ctl, cleanup will handle it." -ForegroundColor DarkGray
            return $false
        }
    } else {
        Write-Host "[INFO] No postmaster.pid - PostgreSQL not running, skipping pg_ctl." -ForegroundColor DarkGray
        return $false
    }

    Write-Host "[INFO] Gracefully stopping PostgreSQL via pg_ctl..." -ForegroundColor DarkGray
    try {
        # -t 10: cap the wait at 10s instead of the 60s default so a wedged
        # server falls through to force-kill quickly.
        $result = & $global:PG_CTL_EXE stop -D $global:DB_DIR -m fast -w -t 10 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[INFO] PostgreSQL stopped gracefully." -ForegroundColor Green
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

    # 1. Gracefully stop PostgreSQL first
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

    # 3. Fallback: kill any process holding port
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
            if ($cmdLine -match 'paperclipai|cli[/\\]dist[/\\]index\.js|cli[/\\]src[/\\]index\.ts') {
                Write-Host "[INFO] Killing paperclipai node process PID $($np.Id)..." -ForegroundColor DarkGray
                Stop-Process -Id $np.Id -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }

    # 5. Kill any remaining postgres processes
    $postgresProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    if ($postgresProcs) {
        Write-Host "[INFO] Stopping $($postgresProcs.Count) residual postgres process(es) (tree kill)..." -ForegroundColor DarkGray
        foreach ($pp in $postgresProcs) { & taskkill /PID $pp.Id /T /F 2>&1 | Out-Null }
        Start-Sleep -Seconds 1
    }

    # 6. Clean up any remaining lock files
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
# App Management (Source Install / Uninstall)
# ==================================================================

function Action-InstallSrc {
    Write-Host "`n[Action] Rebuilding Paperclip from source (repo: $global:REPO_DIR)..." -ForegroundColor Green
    Write-Host "[INFO] Source repo: $global:REPO_DIR" -ForegroundColor DarkGray

    # --- Pre-flight checks ---
    if (-not (Test-NodeInstalled)) {
        Write-Host "[ERROR] Node.js 20+ required." -ForegroundColor Red
        return 1
    }
    if (-not (Test-PnpmAvailable)) {
        Write-Host "[ERROR] pnpm not found. Install: npm install -g pnpm" -ForegroundColor Red
        return 1
    }
    if (-not (Test-Path $global:REPO_DIR)) {
        Write-Host "[ERROR] Source repo not found: $global:REPO_DIR" -ForegroundColor Red
        return 1
    }

    # --- Ensure directories ---
    if (-not (Test-Path $global:APP_DIR)) {
        New-Item -ItemType Directory -Path $global:APP_DIR -Force | Out-Null
        Write-Host "[INFO] Created app directory: $global:APP_DIR" -ForegroundColor DarkGray
    }
    if (-not (Test-Path $global:BACKUP_DIR)) {
        New-Item -ItemType Directory -Path $global:BACKUP_DIR -Force | Out-Null
    }
    Ensure-Dirs

    # --- Version comparison ---
    $repoPkg = Get-Content "$global:REPO_DIR\package.json" -Raw | ConvertFrom-Json
    $repoVer = $repoPkg.version
    Write-Host "[INFO] Repo version: $repoVer" -ForegroundColor Cyan

    # --- Stop server before install ---
    # Fix 1: always sweep orphaned PG/node before a rebuild. A flaky port probe can
    # report "not running" while a stale postmaster/node from the pre-upgrade instance
    # is still alive — it then locks native .node files during rebuild and collides
    # with the post-build restart (the crash-loop this script hit after [P0]).
    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[Step 1/5] Stopping server before update..." -ForegroundColor DarkGray
        Action-Stop
    } else {
        Write-Host "[Step 1/5] Server not running — sweeping any orphaned PG/node before rebuild..." -ForegroundColor DarkGray
        Repair-Database | Out-Null
    }

    # --- pnpm install (ensure all deps are present) ---
    # confirm-modules-purge=false: when node_modules was installed by a different
    # pnpm version (e.g. repo pins 9.x, global is 11.x), pnpm asks an interactive
    # "remove modules and reinstall? (Y/n)" — output is captured below, so the
    # prompt is invisible and stdin never answers = infinite hang. Auto-confirm.
    # Stream output live instead of capturing into a variable: a captured
    # invocation hides pnpm's lock-wait/prompt lines, and any stall then looks
    # like a dead hang (hit once at p2 with zero diagnostics). CI=true also
    # suppresses any residual interactive prompt paths.
    Write-Host "[Step 2/5] Installing dependencies (pnpm install)..." -ForegroundColor DarkGray
    Push-Location $global:REPO_DIR
    $prevCI = $env:CI
    $env:CI = 'true'
    pnpm install --config.confirm-modules-purge=false --reporter=append-only
    $pnpmRc = $LASTEXITCODE
    $env:CI = $prevCI
    Pop-Location
    if ($pnpmRc -ne 0) {
        Write-Host "[ERROR] pnpm install failed with exit code $pnpmRc." -ForegroundColor Red
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return $pnpmRc
    }
    Write-Host "[INFO] pnpm install complete." -ForegroundColor Green

    # --- Build CLI only (full pnpm build may fail on Windows due to shell scripts) ---
    Write-Host "[Step 3/5] Building CLI package (pnpm --filter paperclipai build)..." -ForegroundColor DarkGray
    Push-Location $global:REPO_DIR
    $prevCI = $env:CI
    $env:CI = 'true'
    pnpm --reporter=append-only --filter paperclipai build
    $buildRc = $LASTEXITCODE
    $env:CI = $prevCI
    Pop-Location
    if ($buildRc -ne 0) {
        Write-Host "[WARN] CLI build failed with exit code $buildRc." -ForegroundColor Yellow
        if (Test-CliAvailable) {
            Write-Host "[INFO] Existing cli/dist/index.js found - using that." -ForegroundColor DarkGray
        } else {
            Write-Host "[ERROR] No CLI dist found and build failed." -ForegroundColor Red
            Write-Host "[INFO] Try: cd $global:REPO_DIR && pnpm build:npm" -ForegroundColor Yellow
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return $buildRc
        }
    } else {
        Write-Host "[INFO] CLI build complete." -ForegroundColor Green
    }

    # --- Rebuild native modules ---
    Push-Location $global:REPO_DIR
    pnpm rebuild @embedded-postgres/windows-x64 2>&1 | Out-Null
    Pop-Location

    # --- Create node_modules junction in APP_DIR ---
    Write-Host "[Step 4/5] Linking node_modules to app directory..." -ForegroundColor DarkGray
    $junctionOk = Ensure-NodeModulesJunction

    # --- Verify CLI ---
    Write-Host "[Step 5/5] Verifying installation..." -ForegroundColor DarkGray
    if (Test-CliAvailable) {
        try {
            $verOutput = & node $global:CLI_TSX $global:CLI_SRC --version 2>&1
            if ($verOutput -is [string]) {
                $newVer = $verOutput.Trim()
            } else {
                $newVer = "$verOutput".Trim()
            }
        } catch {
            $newVer = "(version check failed, but CLI files exist)"
        }
        Write-Host "[SUCCESS] paperclipai $newVer (source/tsx mode) ready" -ForegroundColor Green
        Write-Host "[INFO]  Source repo:     $global:REPO_DIR" -ForegroundColor DarkGray
        Write-Host "[INFO]  App directory:   $global:APP_DIR" -ForegroundColor DarkGray
        Write-Host "[INFO]  Node_modules:    $global:APP_NODE_MODULES" -ForegroundColor $(if ($junctionOk) { 'Green' } else { 'Yellow' })
        if (-not $junctionOk) {
            Write-Host "[INFO]  (junction failed — using repo node_modules directly)" -ForegroundColor DarkGray
        }
        Write-Host "[INFO]  Data directory:  $global:DATA_DIR" -ForegroundColor DarkGray
        Write-Host "[INFO]  Backup directory: $global:BACKUP_DIR" -ForegroundColor DarkGray
    } else {
        Write-Host "[WARN] CLI tsx/source not found." -ForegroundColor Yellow
        Write-Host "[INFO]  Run 'pnpm install' in the repo first." -ForegroundColor DarkGray
    }

    # --- Auto-initialize database if needed ---
    $dbInitialized = (Test-Path (Join-Path $global:DB_DIR "PG_VERSION"))
    if (-not $dbInitialized) {
        Write-Host ""
        Write-Host "[INFO] Database not initialized. Running onboard..." -ForegroundColor DarkYellow
        $rc = Invoke-Paperclip -Arguments "onboard --yes" -NoExitCheck
        if ($rc -eq 0) {
            Write-Host "[INFO] Database initialized at $global:DB_DIR" -ForegroundColor Green
        } else {
            Write-Host "[WARN] Onboard returned exit code $rc (may need LLM config)." -ForegroundColor Yellow
        }
    }

    # --- Restart server ---
    if ($wasRunning) {
        Write-Host "[INFO] Checking database before restart..." -ForegroundColor DarkGray
        Repair-Database -Verbose | Out-Null
        Write-Host "[INFO] Restarting server after update..." -ForegroundColor DarkGray
        Action-Start
    }
}

function Action-UninstallApp {
    Write-Host "`n[Action] Uninstalling Paperclip (source version)..." -ForegroundColor Magenta

    Write-Host "[INFO] Source repo at $global:REPO_DIR is NOT removed." -ForegroundColor DarkGray

    $serverRunning = Test-ServerRunning
    if ($serverRunning) {
        Write-Host "[Step 1/3] Stopping server..." -ForegroundColor DarkGray
        Action-Stop
    }

    Write-Host "[Step 2/3] Removing data directory..." -ForegroundColor DarkGray
    Write-Host "[WARN] This will remove: $global:DATA_DIR" -ForegroundColor Yellow
    $confirm = Read-Host "Type 'yes' to confirm removal of data"
    if ($confirm -eq "yes") {
        Remove-Item -Path $global:DATA_DIR -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "[INFO] Data removed." -ForegroundColor Green
    } else {
        Write-Host "[INFO] Data kept." -ForegroundColor DarkGray
    }

    Write-Host "[Step 3/3] Cleaning PID file..." -ForegroundColor DarkGray
    Remove-Item -Path $global:PID_FILE -Force -ErrorAction SilentlyContinue

    Write-Host "`n[SUCCESS] Uninstall complete." -ForegroundColor Green
    Write-Host "[INFO] Source repo at $global:REPO_DIR was NOT modified." -ForegroundColor DarkGray
    Write-Host "[INFO] To clean build artifacts in repo: cd $global:REPO_DIR && pnpm -r clean" -ForegroundColor DarkGray
}

# ==================================================================
# Source Build & Update
# ==================================================================

function Action-GitPull {
    $targetBranch = "feature/burnlife001"

    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[INFO] Stopping server before sync..." -ForegroundColor DarkGray
        Action-Stop
    }

    Push-Location $global:REPO_DIR

    $branch = git branch --show-current 2>&1

    # Ensure we are on the target branch
    if ($branch -ne $targetBranch) {
        Write-Host "`n[Action] Sync local & Rebuild ($branch -> $targetBranch)..." -ForegroundColor Red

        # Safety: refuse switch if tracked files have uncommitted changes
        $dirty = git status --porcelain 2>&1 | Select-String -NotMatch '^\?\?'
        if ($dirty) {
            Write-Host "[ERROR] Tracked files have uncommitted changes — refusing to switch." -ForegroundColor Red
            Write-Host "[INFO] Use git stash to move changes across branches:" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash" -ForegroundColor Yellow
            Write-Host "[INFO]   git checkout $targetBranch" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash pop" -ForegroundColor Yellow
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }

        Write-Host "[WARN] Switching from $branch -> $targetBranch ..." -ForegroundColor Red
        git checkout $targetBranch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] Cannot switch to $targetBranch." -ForegroundColor Red
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }
        $branch = $targetBranch
        Write-Host "[INFO] Now on $branch." -ForegroundColor Green
    } else {
        Write-Host "`n[Action] Sync local & Rebuild ($branch)..." -ForegroundColor Green
    }

    # Step 1: Fetch upstream/master to local ref
    Write-Host "[Step 1/3] Fetching upstream master..." -ForegroundColor DarkGray
    git fetch upstream master
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git fetch upstream failed. Is 'upstream' remote configured?" -ForegroundColor Red
        Write-Host "[INFO] Add it: git remote add upstream <upstream-url>" -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    # Step 2: Rebase current branch onto local upstream/master (local only)
    Write-Host "[Step 2/3] Rebasing $branch onto upstream/master (local only)..." -ForegroundColor DarkGray
    git rebase upstream/master
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] Rebase failed — likely conflicts." -ForegroundColor Red
        Write-Host "[INFO] Resolve conflicts manually, then run:" -ForegroundColor Yellow
        Write-Host "[INFO]   git rebase --continue   (or git rebase --abort to cancel)" -ForegroundColor Yellow
        Write-Host "[INFO]   .\paperclip-src-win.ps1 install" -ForegroundColor Yellow
        Pop-Location
        return
    }

    Pop-Location

    Write-Host "[Step 3/3] Rebuild..." -ForegroundColor DarkGray
    Action-InstallSrc

    Write-Host "[INFO] Local sync complete. Use [C] to push to origin when ready." -ForegroundColor DarkGray
}

function Action-GitPullStable {
    $targetBranch = "feature/burnlife001"

    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[INFO] Stopping server before sync..." -ForegroundColor DarkGray
        Action-Stop
    }

    Push-Location $global:REPO_DIR

    $branch = git branch --show-current 2>&1

    # Ensure we are on the target branch
    if ($branch -ne $targetBranch) {
        Write-Host "`n[Action] Sync local & Rebuild with stable ($branch -> $targetBranch)..." -ForegroundColor Red

        # Safety: refuse switch if tracked files have uncommitted changes
        $dirty = git status --porcelain 2>&1 | Select-String -NotMatch '^\?\?'
        if ($dirty) {
            Write-Host "[ERROR] Tracked files have uncommitted changes — refusing to switch." -ForegroundColor Red
            Write-Host "[INFO] Use git stash to move changes across branches:" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash" -ForegroundColor Yellow
            Write-Host "[INFO]   git checkout $targetBranch" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash pop" -ForegroundColor Yellow
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }

        Write-Host "[WARN] Switching from $branch -> $targetBranch ..." -ForegroundColor Red
        git checkout $targetBranch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] Cannot switch to $targetBranch." -ForegroundColor Red
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }
        $branch = $targetBranch
        Write-Host "[INFO] Now on $branch." -ForegroundColor Green
    } else {
        Write-Host "`n[Action] Sync local & Rebuild with stable ($branch)..." -ForegroundColor Green
    }

    # Step 1: Fetch upstream with tags
    Write-Host "[Step 1/3] Fetching upstream (with tags)..." -ForegroundColor DarkGray
    git fetch upstream master --tags
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git fetch upstream failed. Is 'upstream' remote configured?" -ForegroundColor Red
        Write-Host "[INFO] Add it: git remote add upstream <upstream-url>" -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    # Step 2: Find latest stable release tag and rebase onto it
    Write-Host "[Step 2/3] Finding latest stable release..." -ForegroundColor DarkGray

    $allTags = git tag --sort=-v:refname 2>&1
    $stableRef = $null

    # Priority 1: highest semver tag without pre-release suffix (e.g. v1.2.3)
    foreach ($tag in $allTags) {
        if ($tag -match '^v?\d+\.\d+\.\d+$') {
            $stableRef = $tag
            break
        }
    }

    # Priority 2: upstream/stable branch
    if (-not $stableRef) {
        Write-Host "[INFO] No stable semver tag found. Trying upstream/stable branch..." -ForegroundColor DarkGray
        git fetch upstream stable 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $stableRef = "upstream/stable"
        }
    }

    # Priority 3: fallback to upstream/master (same as [P])
    if (-not $stableRef) {
        Write-Host "[INFO] No stable tag or branch found. Falling back to upstream/master..." -ForegroundColor DarkGray
        $stableRef = "upstream/master"
    }

    Write-Host "[INFO] Stable ref: $stableRef" -ForegroundColor Cyan

    Write-Host "[INFO] Hard-resetting $branch to $stableRef (local only)..." -ForegroundColor DarkGray
    git reset --hard $stableRef
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git reset --hard $stableRef failed." -ForegroundColor Red
        Write-Host "[INFO] Check for uncommitted changes or permission issues." -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    Pop-Location

    Write-Host "[Step 3/3] Rebuild..." -ForegroundColor DarkGray
    Action-InstallSrc

    Write-Host "[INFO] Local sync with stable complete. Use [C] to push to origin when ready." -ForegroundColor DarkGray
}

function Action-GitPullHistory {
    $targetBranch = "feature/burnlife001"

    $wasRunning = Test-ServerRunning
    if ($wasRunning) {
        Write-Host "[INFO] Stopping server before sync..." -ForegroundColor DarkGray
        Action-Stop
    }

    Push-Location $global:REPO_DIR

    $branch = git branch --show-current 2>&1

    # Ensure we are on the target branch (refuse if dirty)
    if ($branch -ne $targetBranch) {
        Write-Host "`n[Action] Sync & Rebuild from stable history ($branch -> $targetBranch)..." -ForegroundColor Green

        $dirty = git status --porcelain 2>&1 | Select-String -NotMatch '^\?\?'
        if ($dirty) {
            Write-Host "[ERROR] Tracked files have uncommitted changes — refusing to switch." -ForegroundColor Red
            Write-Host "[INFO] Use git stash:" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash" -ForegroundColor Yellow
            Write-Host "[INFO]   git checkout $targetBranch" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash pop" -ForegroundColor Yellow
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }

        Write-Host "[WARN] Switching from $branch -> $targetBranch ..." -ForegroundColor Red
        git checkout $targetBranch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] Cannot switch to $targetBranch." -ForegroundColor Red
            Pop-Location
            if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
            return
        }
        $branch = $targetBranch
        Write-Host "[INFO] Now on $branch." -ForegroundColor Green
    } else {
        Write-Host "`n[Action] Sync & Rebuild from stable history ($branch)..." -ForegroundColor Green
    }

    # Step 1: Fetch upstream tags (no branch ref needed — we browse tags only)
    Write-Host "[Step 1/3] Fetching upstream tags..." -ForegroundColor DarkGray
    git fetch upstream --tags 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git fetch upstream failed. Is 'upstream' remote configured?" -ForegroundColor Red
        Write-Host "[INFO] Add it: git remote add upstream <upstream-url>" -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    # Step 2: Scan stable semver tags + show menu
    Write-Host "[Step 2/3] Scanning stable release history..." -ForegroundColor DarkGray
    # One bulk for-each-ref beats N git-log calls: tag|date|subject (subject truncated to 60 chars).
    $tagLines = git for-each-ref --sort=-v:refname --format='%(refname:short)|%(committerdate:short)|%(subject)' refs/tags 2>&1
    $stableEntries = [System.Collections.Generic.List[object]]::new()
    foreach ($line in $tagLines) {
        $parts = $line -split '\|', 3
        if ($parts.Count -lt 3) { continue }
        $tag = $parts[0].Trim()
        # Stable = clean semver, no pre-release suffix (matches Action-GitPullStable priority 1)
        if ($tag -match '^v?\d+\.\d+\.\d+$') {
            $date = $parts[1].Trim()
            $subject = $parts[2].Trim()
            if ($subject.Length -gt 60) {
                $subject = $subject.Substring(0, 57) + "..."
            }
            $stableEntries.Add([PSCustomObject]@{ Tag = $tag; Date = $date; Subject = $subject })
        }
    }

    if ($stableEntries.Count -eq 0) {
        Write-Host "[ERROR] No stable semver tags found in upstream." -ForegroundColor Red
        Write-Host "[INFO]  Use [P1] to fall back to the latest stable / upstream/master." -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    # Display menu (cap at 20 for terminal readability)
    Write-Host ""
    $maxShow = [Math]::Min($stableEntries.Count, 20)
    for ($i = 0; $i -lt $maxShow; $i++) {
        $e = $stableEntries[$i]
        Write-Host ("  [{0,2}] {1,-12} ({2}) {3}" -f ($i + 1), $e.Tag, $e.Date, $e.Subject) -ForegroundColor Cyan
    }
    if ($stableEntries.Count -gt $maxShow) {
        Write-Host ("       ... and {0} more older stable releases (showing newest {1})" -f ($stableEntries.Count - $maxShow), $maxShow) -ForegroundColor DarkGray
    }
    Write-Host "   [0] Cancel" -ForegroundColor Gray
    Write-Host ""

    $choice = Read-Host "Select stable release to rebase onto"
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq "0") {
        Write-Host "[INFO] Cancelled." -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    $idx = 0
    if (-not [int]::TryParse($choice, [ref]$idx)) {
        Write-Host "[ERROR] Invalid selection." -ForegroundColor Red
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }
    $idx -= 1
    if ($idx -lt 0 -or $idx -ge $maxShow) {
        Write-Host "[ERROR] Invalid selection." -ForegroundColor Red
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    $selectedTag = $stableEntries[$idx].Tag
    Write-Host "[INFO] Selected: $selectedTag ($($stableEntries[$idx].Date))" -ForegroundColor Cyan

    # Hard-reset to the picked tag (true rollback, not just history reshuffle)
    Write-Host "[INFO] Hard-resetting $branch to $selectedTag (local only)..." -ForegroundColor DarkGray
    git reset --hard $selectedTag
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git reset --hard $selectedTag failed." -ForegroundColor Red
        Write-Host "[INFO] Check for uncommitted changes or permission issues." -ForegroundColor Yellow
        Pop-Location
        if ($wasRunning) { Write-Host "[INFO] Restart with: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow }
        return
    }

    Pop-Location

    # Step 3: Rebuild
    Write-Host "[Step 3/3] Rebuild..." -ForegroundColor DarkGray
    Action-InstallSrc

    Write-Host "[INFO] Local sync onto $selectedTag complete. Use [C] to push to origin when ready." -ForegroundColor DarkGray
}

function Action-PushChanges {
    $targetBranch = "feature/burnlife001"

    Push-Location $global:REPO_DIR

    $branch = git branch --show-current 2>&1

    # Title first — red if switching, green if already on target
    if ($branch -ne $targetBranch) {
        Write-Host "`n[Action] Commit & Push changes ($branch -> $targetBranch)..." -ForegroundColor Red

        # Safety: refuse switch if tracked files have uncommitted changes
        $dirty = git status --porcelain 2>&1 | Select-String -NotMatch '^\?\?'
        if ($dirty) {
            Write-Host "[ERROR] Tracked files have uncommitted changes — refusing to switch." -ForegroundColor Red
            Write-Host "[INFO] Use git stash to move changes across branches:" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash" -ForegroundColor Yellow
            Write-Host "[INFO]   git checkout $targetBranch" -ForegroundColor Yellow
            Write-Host "[INFO]   git stash pop" -ForegroundColor Yellow
            Pop-Location
            return
        }

        Write-Host "[WARN] Switching from $branch -> $targetBranch ..." -ForegroundColor Red
        git checkout $targetBranch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] Cannot switch to $targetBranch." -ForegroundColor Red
            Pop-Location
            return
        }
        $branch = $targetBranch
        Write-Host "[INFO] Now on $branch." -ForegroundColor Green
    } else {
        Write-Host "`n[Action] Commit & Push changes ($branch)..." -ForegroundColor Green
    }

    $status = git status --porcelain 2>&1
    if (-not $status) {
        Write-Host "[INFO] No changes to commit." -ForegroundColor DarkGray
        Pop-Location
        return
    }

    Write-Host "[INFO] Changes detected:" -ForegroundColor Cyan
    Write-Host $status

    Write-Host ""
    $commitMsg = Read-Host "Enter commit message (or empty to skip)"
    if ([string]::IsNullOrWhiteSpace($commitMsg)) {
        Write-Host "[INFO] Commit skipped." -ForegroundColor Yellow
        Pop-Location
        return
    }

    Write-Host "[INFO] Staging all changes..." -ForegroundColor DarkGray
    git add -A
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git add failed." -ForegroundColor Red
        Pop-Location
        return
    }

    Write-Host "[INFO] Committing to $branch..." -ForegroundColor DarkGray
    git commit -m "$commitMsg"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] git commit failed." -ForegroundColor Red
        Pop-Location
        return
    }

    Write-Host "[INFO] Pushing all branches to origin..." -ForegroundColor DarkGray
    git push origin --all --force-with-lease
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] Push failed — remote may have newer commits." -ForegroundColor Red
        Write-Host "[INFO] Run [P] to sync first, then retry." -ForegroundColor Yellow
        Pop-Location
        return
    }

    Pop-Location
    Write-Host "[SUCCESS] All branches pushed to origin." -ForegroundColor Green
}

function Action-CreatePR {
    Write-Host "`n[Action] Creating Pull Request..." -ForegroundColor Green

    Push-Location $global:REPO_DIR

    $branch = git branch --show-current 2>&1
    if ($branch -eq "master" -or $branch -eq "main") {
        Write-Host "[ERROR] You are on $branch. Switch to a feature branch first." -ForegroundColor Red
        Pop-Location
        return
    }

    # Check if already pushed
    $remote = git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[INFO] Branch not pushed yet. Pushing first..." -ForegroundColor DarkGray
        git push origin $branch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] Push failed." -ForegroundColor Red
            Pop-Location
            return
        }
    }

    # Check if gh CLI is available
    $ghAvailable = Get-Command gh -ErrorAction SilentlyContinue
    if (-not $ghAvailable) {
        Write-Host "[ERROR] GitHub CLI (gh) not found. Install from: https://cli.github.com" -ForegroundColor Red
        Pop-Location
        return
    }

    Write-Host "[INFO] Creating PR for branch: $branch" -ForegroundColor DarkGray
    $prTitle = Read-Host "PR title"
    if ([string]::IsNullOrWhiteSpace($prTitle)) {
        $prTitle = $branch
    }
    Write-Host "PR description (press Enter twice to finish):" -ForegroundColor DarkGray
    $prBody = Read-Host "Description"

    gh pr create --title "$prTitle" --body "$prBody" --base master 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] PR creation failed." -ForegroundColor Red
        Pop-Location
        return
    }

    Pop-Location
    Write-Host "[SUCCESS] Pull request created." -ForegroundColor Green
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

function Action-ResetData {
    Write-Host "`n[Action] Wipe Working Data (issues, history, logs, cache)..." -ForegroundColor Magenta

    if (-not (Test-ServerRunning)) {
        Write-Host "[ERROR] Server must be running (embedded PG needs to be up)." -ForegroundColor Red
        Write-Host "[INFO] Start the server first: .\paperclip-src-win.ps1 start" -ForegroundColor Yellow
        return
    }

    # No confirmation - user already chose [X] from menu
    Write-Host ""
    Write-Host "  [X] Wiping working data (no confirmation)..." -ForegroundColor Red
    Write-Host "    - All issues, comments, approvals, labels (28 related tables)" -ForegroundColor DarkGray
    Write-Host "    - activity_log, agent_wakeup_requests, heartbeat_runs/events" -ForegroundColor DarkGray
    Write-Host "    - documents + document_revisions" -ForegroundColor DarkGray
    Write-Host "    - run-logs/*.ndjson files" -ForegroundColor DarkGray
    Write-Host "    - claude-prompt-cache/* files" -ForegroundColor DarkGray
    Write-Host "  Keeps: agents, companies, projects, environments, settings, skills (full data intact)." -ForegroundColor DarkGray
    Write-Host ""

    # Find PG port from running postgres process
    Write-Host "[Step 1/3] Finding PostgreSQL port..." -ForegroundColor DarkGray
    $pgPid = $null
    $pgPort = $null
    $procs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        $netLines = netstat -ano 2>$null | Select-String "\s+$($p.Id)\s*$"
        foreach ($line in $netLines) {
            if ($line -match ':(\d+)\s+.*LISTENING') {
                $pgPort = $Matches[1]
                $pgPid = $p.Id
                break
            }
        }
        if ($pgPort) { break }
    }
    if (-not $pgPort) {
        Write-Host "[ERROR] Cannot find embedded-postgres listening port." -ForegroundColor Red
        return
    }
    Write-Host "[INFO] PostgreSQL: port=$pgPort pid=$pgPid" -ForegroundColor DarkGray

    # Find postgres-js module in pnpm store
    $pgJsDir = $null
    $pnpmDir = "$global:NODE_MODULES\.pnpm"
    if (Test-Path $pnpmDir) {
        $dirs = Get-ChildItem -Path $pnpmDir -Directory -Filter "postgres@*" -ErrorAction SilentlyContinue
        foreach ($d in $dirs) {
            $nested = "$($d.FullName)\node_modules\postgres"
            if (Test-Path $nested) { $pgJsDir = $nested; break }
        }
    }
    if (-not $pgJsDir) {
        Write-Host "[ERROR] postgres-js module not found in pnpm store." -ForegroundColor Red
        return
    }

    # Run node to truncate tables
    Write-Host "[Step 2/3] Truncating database tables..." -ForegroundColor DarkGray
    $pgUrl = "postgresql://paperclip:paperclip@localhost:$pgPort/paperclip"
    $pgJsDirUnix = $pgJsDir -replace '\\','/'
    $nodeScript = @'
const postgres = require('__PGJSDIR__');
const sql = postgres('__PGURL__', { onnotice: () => {} });
(async () => {
  try {
    await sql.unsafe('TRUNCATE TABLE issues, approvals, labels, activity_log, agent_wakeup_requests, heartbeat_runs, heartbeat_run_events, agent_task_sessions RESTART IDENTITY CASCADE');
    await sql.unsafe('TRUNCATE TABLE documents, document_revisions RESTART IDENTITY CASCADE');
    await sql`UPDATE companies SET issue_counter = 0`;
    const checks = ['issues','approvals','labels','issue_labels','issue_approvals','activity_log','agent_wakeup_requests','heartbeat_runs','heartbeat_run_events','agent_task_sessions','issue_comments','documents','document_revisions'];
    for (const t of checks) {
      const r = await sql.unsafe('SELECT COUNT(*) AS n FROM ' + t);
      console.log('  ' + t.padEnd(28) + ' = ' + r[0].n);
    }
    console.log('  companies.issue_counter      = 0 (reset)');
  } catch (e) {
    console.error('  ERROR:', e.message);
    process.exitCode = 3;
  } finally {
    await sql.end();
  }
})();
'@
    $nodeScript = $nodeScript.Replace('__PGJSDIR__', $pgJsDirUnix).Replace('__PGURL__', $pgUrl)
    $nodeBin = (Get-Command node).Source
    $tempScript = Join-Path $env:TEMP "paperclip-reset-$((Get-Date).ToString('yyyyMMddHHmmss')).cjs"
    [System.IO.File]::WriteAllText($tempScript, $nodeScript, [System.Text.UTF8Encoding]::new($false))
    try {
        Push-Location $global:REPO_DIR
        & $nodeBin $tempScript
        Pop-Location
    } catch {
        Pop-Location
        Remove-Item $tempScript -Force -ErrorAction SilentlyContinue
        Write-Host "[ERROR] Database truncate failed: $_" -ForegroundColor Red
        return
    }
    Remove-Item $tempScript -Force -ErrorAction SilentlyContinue
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] Database truncate failed." -ForegroundColor Red
        return
    }

    # Clean files
    Write-Host "[Step 3/3] Cleaning file caches..." -ForegroundColor DarkGray

    $runLogsDir = "$global:DATA_DIR\instances\default\data\run-logs"
    if (Test-Path $runLogsDir) {
        $ndjsonCount = (Get-ChildItem $runLogsDir -Filter "*.ndjson" -File -ErrorAction SilentlyContinue).Count
        Get-ChildItem $runLogsDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Write-Host "  run-logs: removed $ndjsonCount ndjson files" -ForegroundColor DarkGray
    } else {
        Write-Host "  run-logs: (no dir)" -ForegroundColor DarkGray
    }

    $cacheDirs = Get-ChildItem "$global:DATA_DIR\instances\default\companies" -Directory -Recurse -Filter "claude-prompt-cache" -ErrorAction SilentlyContinue
    if ($cacheDirs) {
        foreach ($c in $cacheDirs) {
            Get-ChildItem $c.FullName -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            Write-Host "  cleared: $($c.FullName)" -ForegroundColor DarkGray
        }
    } else {
        Write-Host "  claude-prompt-cache: (no dirs)" -ForegroundColor DarkGray
    }

    Write-Host ""
    Write-Host "[SUCCESS] Working data wiped. Refresh the UI. (Full data/backup unaffected.)" -ForegroundColor Green
}

# ==================================================================
# Test Suite
# ==================================================================

function Invoke-Test {
    param(
        [string]$Target = "all"
    )

    Write-Host "`n========================================" -ForegroundColor Magenta
    Write-Host "  Paperclip SRC Manager - Test Suite" -ForegroundColor Magenta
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
        Run-Test "pnpm available" { Test-PnpmAvailable }
    } else {
        Write-Host "  [pnpm available] ... SKIP (no node)" -ForegroundColor Yellow
        $results.Add([PSCustomObject]@{Name='pnpm available';Result='SKIP'})
    }

    # Repo tests
    Write-Host "`n[Repo Checks]" -ForegroundColor Cyan
    Run-Test "repo directory exists" { Test-Path $global:REPO_DIR }
    Run-Test "package.json exists" { Test-Path "$global:REPO_DIR\package.json" }
    Run-Test "cli/src/index.ts exists" { Test-Path $global:CLI_SRC }
    Run-Test "cli/dist/index.js exists" { Test-Path $global:CLI_JS }
    Run-Test "node_modules exists" { Test-Path $global:NODE_MODULES }

    # CLI test
    Write-Host "`n[CLI Checks]" -ForegroundColor Cyan
    Run-Test "paperclipai (tsx source) available" { Test-CliAvailable } -Required $false

    # Port test
    Write-Host "`n[Port Check]" -ForegroundColor Cyan
    Run-Test "port $global:PORT not blocked" { -not (Test-ServerRunning) } -Required $false

    # Config tests
    Write-Host "`n[Config Checks]" -ForegroundColor Cyan
    Run-Test "APP_DIR path valid" { Test-Path $global:APP_DIR }
    Run-Test "BACKUP_DIR exists or creatable" {
        try { Ensure-Dirs; Test-Path $global:BACKUP_DIR } catch { $false }
    }

    # Native module tests
    Write-Host "`n[Native Module Checks]" -ForegroundColor Cyan
    Run-Test "pg_ctl.exe exists" { Test-Path $global:PG_CTL_EXE }

    # Function existence tests
    Write-Host "`n[Function Checks]" -ForegroundColor Cyan
    $funcs = @(
        "Test-NodeInstalled", "Test-PnpmAvailable", "Test-CliAvailable",
        "Test-ServerRunning", "Get-ServerPid", "Ensure-Dirs",
        "Invoke-Paperclip", "Write-Banner", "Write-Menu",
        "Action-Start", "Action-Stop", "Action-Restart",
        "Action-Onboard", "Action-ResetData",
        "Action-Backup", "Action-Restore",
        "Action-InstallSrc", "Action-UninstallApp",
        "Action-GitPull", "Action-GitPullStable", "Action-GitPullHistory", "Action-PushChanges", "Action-CreatePR",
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

    $modeText = "tsx"

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Paperclip SRC Manager (Windows)       " -ForegroundColor Cyan
    Write-Host "  Mode:   SOURCE ($modeText)                   " -ForegroundColor Cyan
    Write-Host "  Status: $statusText                        " -ForegroundColor $statusColor
    Write-Host "  UI:     $global:UI_URL                 " -ForegroundColor DarkGray
    Write-Host "  Data:   $global:DATA_DIR" -ForegroundColor DarkGray
    Write-Host "  Repo:   $global:REPO_DIR" -ForegroundColor DarkGray
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}

function Write-Menu {
    Write-Host "  --- Server ---" -ForegroundColor DarkGray
    Write-Host "  [1] Start Server           - paperclipai run (background)" -ForegroundColor Cyan
    Write-Host "  [2] Stop Server            - pg_ctl graceful PG stop + stop Node" -ForegroundColor Cyan
    Write-Host "  [3] Restart Server         - stop then start" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  --- Full Data (backup everything) ---" -ForegroundColor DarkGray
    Write-Host "  [7] Backup Full Data       - stop, tar.gz all data, restart" -ForegroundColor Green
    Write-Host "  [8] Restore Full Data      - pick a backup to restore" -ForegroundColor Green
    Write-Host "  [9] First-Time Setup       - paperclipai onboard --yes" -ForegroundColor DarkYellow
    Write-Host ""
    Write-Host "  --- Working Data (wipe operational data only) ---" -ForegroundColor DarkGray
    Write-Host "  [X] Wipe Working Data      - clear issues, history, logs, cache (keeps config)" -ForegroundColor Red
    Write-Host ""
    Write-Host "  --- Source Management ---" -ForegroundColor DarkGray
    Write-Host "  [I] Rebuild                - pnpm install + build + rebuild native" -ForegroundColor Green
    Write-Host "  [P0] Sync & Rebuild last   - fetch upstream/master, rebase onto latest newer release, rebuild" -ForegroundColor Green
    Write-Host "  [P1] Sync & Rebuild stable - fetch upstream tags, hard-reset to latest stable release, rebuild" -ForegroundColor Green
    Write-Host "  [P2] Sync & Rebuild history - fetch tags, pick any past stable release, hard-reset + rebuild" -ForegroundColor Green
    Write-Host "  [C] Commit & Push          - stage, commit, push to origin" -ForegroundColor Green
    Write-Host "  [R] Create Pull Request    - push + gh pr create" -ForegroundColor Green
    Write-Host "  [U] Uninstall App          - remove app data" -ForegroundColor Red
    Write-Host ""
    Write-Host "  --- System ---" -ForegroundColor DarkGray
    Write-Host "  [T] Run Test Suite         - verify all functions work" -ForegroundColor Magenta
    Write-Host "  [0] Exit                   - quit menu" -ForegroundColor Gray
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
            "7" { Action-Backup; break }
            "8" { Action-Restore; break }
            "9" { Action-Onboard; break }
            { $_ -eq "X" -or $_ -eq "x" } { Action-ResetData; break }
            { $_ -eq "I" -or $_ -eq "i" } { Action-InstallSrc; break }
            { $_ -eq "U" -or $_ -eq "u" } { Action-UninstallApp; break }
            { $_ -eq "T" -or $_ -eq "t" } { Invoke-Test; break }
            { $_ -eq "P0" -or $_ -eq "p0" } { Action-GitPull; break }
            "P1"  { Action-GitPullStable; break }
            "p1"  { Action-GitPullStable; break }
            "P2"  { Action-GitPullHistory; break }
            "p2"  { Action-GitPullHistory; break }
            { $_ -eq "C" -or $_ -eq "c" } { Action-PushChanges; break }
            { $_ -eq "R" -or $_ -eq "r" } { Action-CreatePR; break }
            "0" {
                Write-Host "`nGoodbye!" -ForegroundColor Cyan
                exit 0
            }
            default {
                Write-Host "`nInvalid option. Choose 0-3, 7-9, X, I, U, T, P0, P1, P2, C, R." -ForegroundColor Red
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
        "onboard"     { Action-Onboard; break }
        "backup"      { Action-Backup; break }
        "restore"     { Action-Restore; break }
        "install"     { Action-InstallSrc; break }
        "uninstall"   { Action-UninstallApp; break }
        "test"        { Invoke-Test; break }
        "sync"        { Action-GitPull; break }
        "sync-stable" { Action-GitPullStable; break }
        "sync-history" { Action-GitPullHistory; break }
        "push"        { Action-PushChanges; break }
        "commit"      { Action-PushChanges; break }
        "pr"          { Action-CreatePR; break }
        "reset"       { Action-ResetData; break }
        default {
            Write-Host "Unknown command: $Cmd" -ForegroundColor Red
            Write-Host "Valid: start, stop, restart, onboard, backup, restore, install, uninstall, test, sync, sync-stable, sync-history, push/commit, pr, wipe" -ForegroundColor Gray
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
