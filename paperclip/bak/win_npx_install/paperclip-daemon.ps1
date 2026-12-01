# Paperclip Daemon — Hidden Launcher
# ==================================================================
# Purpose:  Start the Paperclip server hidden, then exit.
#           The server (paperclipai run) runs independently.
# Called by: paperclip-npm-win.ps1 Action-Start, or Task Scheduler.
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

$DATA_DIR = "E:\__work\__paperclip\app\data"
$PID_FILE = "$DATA_DIR\paperclip.pid"
$LOG_DIR = "$DATA_DIR\instances\default\logs"
$PORT    = 3100

$APP_DIR = "E:\__work\__paperclip\app"
$PAPERCLIP_CLI = "$APP_DIR\node_modules\.bin\paperclipai.cmd"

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

# Pre-flight: verify CLI exists
if (-not (Test-Path $PAPERCLIP_CLI)) {
    Write-Log "FATAL: paperclipai.cmd not found at $PAPERCLIP_CLI"
    exit 1
}

# Pre-flight: verify WorkingDirectory exists
if (-not (Test-Path $APP_DIR)) {
    Write-Log "FATAL: app dir not found at $APP_DIR"
    exit 1
}

Write-Log "daemon starting paperclipai..."

# Launch paperclipai run --repair, fully hidden (no window flash)
try {
    $proc = Start-Process -FilePath $PAPERCLIP_CLI `
        -ArgumentList "run", "-d", $DATA_DIR, "--repair" `
        -WindowStyle Hidden `
        -PassThru `
        -WorkingDirectory $HOME
} catch {
    Write-Log "FATAL: failed to start paperclipai.cmd — $_"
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
