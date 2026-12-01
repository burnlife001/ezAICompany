# Paperclip Daemon (Source Version) - Hidden Launcher
# ==================================================================
# Purpose:  Start the Paperclip server hidden, then exit.
#           The server (paperclipai run) runs independently.
# Called by: paperclip-src-win.ps1 Action-Start, or Task Scheduler.
# ==================================================================
# Design note:
#   "Start hidden, exit immediately" avoids the paradox of needing to
#   both run in background and terminate yourself.
#   The daemon launches the server, waits for health check, then exits.
#   The server process lives on independently. No lingering daemon.

param(
    [switch]$Stop,
    [switch]$NoWait
)

# ── Diagnostic heartbeat ───────────────────────────────────────────
# Uses hardcoded paths because no variables/functions are defined yet.
# If this entry is missing from daemon.log after a reboot, the script
# was never executed by pwsh at all (likely pwsh not found in PATH at
# shell:startup time).
try {
    $hbLogDir = "E:\__work\__paperclip\app\data\instances\default\logs"
    $hbLogFile = "$hbLogDir\daemon.log"
    if (-not (Test-Path $hbLogDir)) {
        New-Item -ItemType Directory -Path $hbLogDir -Force | Out-Null
    }
    $hbTs = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $hbNode = (Get-Command node -ErrorAction SilentlyContinue).Source
    if (-not $hbNode) { $hbNode = "NOT-FOUND" }
    "[$hbTs] == DAEMON STARTED (PID=$PID, user=$env:USERNAME, node=$hbNode, PATH_head=$($env:PATH.Substring(0, [Math]::Min(200, $env:PATH.Length)))) ==" | Out-File -FilePath $hbLogFile -Append -Encoding utf8
} catch {}

$REPO_DIR = "E:\__work\__github\__cc_opc\01.paperclip"
$APP_DIR  = "E:\__work\__paperclip\app"
$DATA_DIR = "$APP_DIR\data"
$PID_FILE = "$DATA_DIR\paperclip.pid"
$LOG_DIR  = "$DATA_DIR\instances\default\logs"
$PORT     = 3100

$DB_DIR           = "$DATA_DIR\instances\default\db"
$NODE_MODULES      = "$REPO_DIR\node_modules"
$APP_NODE_MODULES  = "$APP_DIR\node_modules"

# Run compiled JS (built by `pnpm --filter paperclipai build`) — but launched
# THROUGH tsx. Why: the compiled CLI imports @paperclipai/server, whose workspace
# package.json exports point at TypeScript source (server/src/index.ts). Only the
# npm-published server ships compiled dist. Plain node dies on the first
# `./x.js` -> `x.ts` import inside server/src; the tsx loader resolves and
# transpiles them. The 2.4MB CLI bundle itself is plain JS, so tsx passes it
# through with negligible cost — we keep compiled-mode CLI startup speed while
# gaining tsx's TS resolution for the server subtree.
$CLI_JS  = "$REPO_DIR\cli\dist\index.js"
$TSX_CLI = "$REPO_DIR\cli\node_modules\tsx\dist\cli.mjs"

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
function Test-ServerRunning {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $connect = $tcp.BeginConnect("127.0.0.1", $PORT, $null, $null)
        $wait = $connect.AsyncWaitHandle.WaitOne(200, $false)
        if (-not $wait) { $tcp.Close(); return $false }
        $tcp.EndConnect($connect)
        $tcp.Close()
        return $true
    } catch {
        if ($tcp) { try { $tcp.Close() } catch {} }
        return $false
    }
}

function Write-Log {
    param([string]$Msg)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    if (-not (Test-Path $LOG_DIR)) {
        New-Item -ItemType Directory -Path $LOG_DIR -Force | Out-Null
    }
    "[$ts] $Msg" | Out-File -FilePath "$LOG_DIR\daemon.log" -Append -Encoding utf8
}

function Ensure-NodeModulesJunction {
    <#
    .SYNOPSIS
    Create a directory junction from APP_DIR\node_modules -> REPO_DIR\node_modules.
    This lets the server find dependencies when its WorkingDirectory is $APP_DIR.
    Same logic as paperclip-src-win.ps1's Ensure-NodeModulesJunction.
    #>
    if (Test-Path $APP_NODE_MODULES) {
        $item = Get-Item $APP_NODE_MODULES -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            return $true
        }
        Remove-Item $APP_NODE_MODULES -Recurse -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }
    if (-not (Test-Path $APP_DIR)) {
        New-Item -ItemType Directory -Path $APP_DIR -Force | Out-Null
    }
    try {
        New-Item -ItemType Junction -Path $APP_NODE_MODULES -Target $NODE_MODULES -Force | Out-Null
        return $true
    } catch {
        return $false
    }
}

function Repair-Database {
    <#
    .SYNOPSIS
    Clean stale PostgreSQL state before starting the server.
    Mirrors the core logic from paperclip-src-win.ps1's Repair-Database.
    #>
    $fixed = $false

    # 1. Stale postmaster.pid
    $pidFile = Join-Path $DB_DIR "postmaster.pid"
    if (Test-Path $pidFile) {
        $pidContent = Get-Content $pidFile -Raw
        $pidLine = ($pidContent -split "`r?`n")[0]
        $proc = Get-Process -Id $pidLine -ErrorAction SilentlyContinue
        if ($proc) { Stop-Process -Id $pidLine -Force; Start-Sleep -Seconds 2 }
        Remove-Item $pidFile -Force
        $fixed = $true
    }

    # 2. Stale postmaster.opts (embedded-postgres lock)
    $optsFile = Join-Path $DB_DIR "postmaster.opts"
    if (Test-Path $optsFile) {
        Remove-Item $optsFile -Force
        $fixed = $true
    }

    # 3. Kill residual postgres processes
    $pgProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
    if ($pgProcs) {
        $pgProcs | Stop-Process -Force
        Start-Sleep -Seconds 2
        $fixed = $true
    }

    # 4. Fix pg_hba.conf auth method (must be trust for embedded-postgres)
    $hbaFile = Join-Path $DB_DIR "pg_hba.conf"
    if (Test-Path $hbaFile) {
        $hba = Get-Content $hbaFile -Raw
        if ($hba -match "password\s*$") {
            $hba = $hba -replace "\bpassword\b", "trust"
            [System.IO.File]::WriteAllText($hbaFile, $hba, [System.Text.UTF8Encoding]::new($false))
            $fixed = $true
        }
    }

    if ($fixed) { Write-Log "repair: cleaned stale database state" }
}

# ------------------------------------------------------------------
# Stop mode
# ------------------------------------------------------------------
if ($Stop) {
    if (Test-Path $PID_FILE) {
        $pidStr = Get-Content $PID_FILE -Raw
        if ($pidStr -match '\d+') {
            $savedPid = [int]$Matches[0]
            try { Stop-Process -Id $savedPid -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
    Remove-Item -Path $PID_FILE -Force -ErrorAction SilentlyContinue
    Write-Log "daemon stop requested"
    exit 0
}

# ------------------------------------------------------------------
# Start mode
# ------------------------------------------------------------------
if (Test-ServerRunning) {
    Write-Log "server already running on port $PORT, nothing to do"
    exit 0
}

# ── Pre-flight 1: ensure node_modules is reachable from APP_DIR ────
# The server process runs with WorkingDirectory = $APP_DIR.
# Without this junction, Node cannot resolve any dependencies.
if (-not (Test-Path $APP_NODE_MODULES)) {
    Write-Log "creating node_modules junction: $APP_NODE_MODULES -> $NODE_MODULES"
    $junctionOk = Ensure-NodeModulesJunction
    if (-not $junctionOk) {
        Write-Log "FATAL: failed to create node_modules junction"
        exit 1
    }
}

# ── Pre-flight 2: clean stale database state ────────────────────────
Repair-Database

# ── Pre-flight 3: verify CLI compiled output exists ─────────────────
if (-not (Test-Path $CLI_JS)) {
    Write-Log "FATAL: CLI compiled output not found at $CLI_JS (run 'pnpm --filter paperclipai build' in repo)"
    exit 1
}

# ── Pre-flight 4: verify node ───────────────────────────────────────
$nodeBin = (Get-Command node -ErrorAction SilentlyContinue).Source
if (-not $nodeBin) {
    Write-Log "FATAL: node not found"
    exit 1
}

# ── Pre-flight 5: verify tsx (required to load server's TS source) ──
if (-not (Test-Path $TSX_CLI)) {
    Write-Log "FATAL: tsx not found at $TSX_CLI — run [I] Rebuild (pnpm install) to restore cli devDependencies"
    exit 1
}

Write-Log "daemon starting paperclipai (compiled, via tsx loader)..."

# Launch: this is the single canonical launch path. paperclip-src-win.ps1's
# Start-PaperclipServer delegates here; Task Scheduler calls this directly.
#
# We use Start-Process (not Process.Start with ProcessStartInfo) because
# Start-Process fully detaches the child from our stdio handles, returning
# immediately and letting the daemon exit without leaving a phantom pipe that
# hangs the caller. Stdout/stderr are redirected to sibling files (server
# writes its real logs via pino into server.log; stderr is captured for
# diagnosing startup failures).
$stdoutLog = Join-Path $LOG_DIR "server-stdout.log"
$stderrLog = Join-Path $LOG_DIR "server-stderr.log"
# Truncate stderr on each launch so failures are easy to find.
if (Test-Path $stderrLog) { Remove-Item $stderrLog -Force }

$nodeArgs = @(
    "`"$TSX_CLI`""
    "`"$CLI_JS`""
    "run"
    "-d"
    "`"$DATA_DIR`""
    "--repair"
)
$envBlock = @{
    PAPERCLIP_MIGRATION_AUTO_APPLY     = "true"
    # acpx isolates user-tier Claude settings (settingSources=["project","local"]),
    # which drops ~/.claude/settings.json env (ANTHROPIC_BASE_URL/AUTH_TOKEN) and
    # breaks claude_local agents with "Authentication required". Opt back in.
    ACPX_CLAUDE_INCLUDE_USER_SETTINGS  = "1"
}
try {
    $proc = Start-Process -FilePath $nodeBin `
                          -ArgumentList $nodeArgs `
                          -WorkingDirectory $APP_DIR `
                          -WindowStyle Hidden `
                          -RedirectStandardOutput $stdoutLog `
                          -RedirectStandardError  $stderrLog `
                          -PassThru `
                          -Environment $envBlock
} catch {
    Write-Log "FATAL: failed to start - $_"
    exit 1
}

# Save PID
$proc.Id | Out-File -FilePath $PID_FILE -Force -NoNewline
Write-Log "launched PID=$($proc.Id)"

if ($NoWait) {
    Write-Log "no-wait mode: launched and exiting immediately"
    exit 0
}

# Health check loop (max 60s)
$attempts = 0
while ($attempts -lt 60) {
    Start-Sleep -Seconds 1
    $attempts++

    if (Test-ServerRunning) {
        Write-Log "server ready on port $PORT (after ${attempts}s)"
        exit 0
    }

    $alive = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
    if (-not $alive) {
        Write-Log "FATAL: process PID=$($proc.Id) died during startup"
        exit 1
    }
}

Write-Log "WARN: server not responding after 60s (may still be starting)"
exit 0
