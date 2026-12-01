#!/usr/bin/env bash
# Paperclip NPM Manager for WSL
# Usage: ./paperclip-npm-manager.sh {start|stop|restart|status|doctor|configure|onboard|backup|restore|upgrade|logs}
#
# Environment: WSL Ubuntu 24.04
# Install:     npm install -g paperclipai
# Server URL:  http://127.0.0.1:3100

set -euo pipefail

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
DATA_DIR="$HOME/.paperclip"
LOG_DIR="$DATA_DIR/instances/default/logs"
LOG_FILE="$LOG_DIR/paperclip-server.log"
PID_FILE="$DATA_DIR/paperclip.pid"
PORT=3100

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

check_cli() {
    # Detection: use npm list -g (works regardless of PATH)
    if ! npm list -g paperclipai >/dev/null 2>&1; then
        log "ERROR: paperclipai CLI not found."
        log "       Install it: npm install -g paperclipai"
        log "       Then run:   paperclip-npm-manager.sh onboard"
        exit 1
    fi

    # Ensure npm global bin is in PATH for subsequent paperclipai calls
    local npm_prefix
    npm_prefix=$(npm config get prefix 2>/dev/null || echo "/usr/local")
    export PATH="$npm_prefix/bin:$PATH"

    if ! command -v node &>/dev/null; then
        log "ERROR: Node.js not found. Install it first."
        exit 1
    fi
}

is_running() {
    if ss -tlnp 2>/dev/null | grep -q ":${PORT} "; then
        return 0
    fi
    if netstat -tlnp 2>/dev/null | grep -q ":${PORT} "; then
        return 0
    fi
    return 1
}

get_pid() {
    ss -tlnp 2>/dev/null | grep ":${PORT} " | grep -oP 'pid=\K[0-9]+' || true
}

ensure_log_dir() {
    mkdir -p "$LOG_DIR"
}

# ------------------------------------------------------------------
# Commands
# ------------------------------------------------------------------
cmd_start() {
    check_cli

    if is_running; then
        log "INFO: Paperclip server is already running on port $PORT"
        log "      UI: http://127.0.0.1:$PORT"
        return 0
    fi

    ensure_log_dir

    log "INFO: Starting Paperclip server..."
    log "      Log:  $LOG_FILE"

    cd "$HOME"
    nohup paperclipai run --repair > "$LOG_FILE" 2>&1 &
    local bg_pid=$!
    echo "$bg_pid" > "$PID_FILE"

    local attempts=0
    local max_attempts=30
    while ! curl -sf "http://127.0.0.1:$PORT/api/health" >/dev/null 2>&1; do
        sleep 1
        ((attempts++))
        if (( attempts % 5 == 0 )); then
            log "INFO: Still starting... (${attempts}s / ${max_attempts}s)"
        fi
        if [[ $attempts -ge $max_attempts ]]; then
            log "WARN: Server did not respond within ${max_attempts}s."
            log "      Check: tail -f $LOG_FILE"
            return 1
        fi
        # If the process died while we were waiting, fail fast
        if ! kill -0 "$bg_pid" 2>/dev/null; then
            log "ERROR: Server process died during startup."
            log "       Check: tail -f $LOG_FILE"
            return 1
        fi
    done

    log "INFO: Paperclip server is UP!"
    log "      UI:   http://127.0.0.1:$PORT"
    log "      API:  http://127.0.0.1:$PORT/api"
    log "      Log:  $LOG_FILE"
    log "      Data: $DATA_DIR/instances/default/"
}

cmd_stop() {
    log "INFO: Stopping Paperclip server..."

    # Kill by PID file first
    if [[ -f "$PID_FILE" ]]; then
        local pid
        pid=$(cat "$PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            log "INFO: Killing PID $pid from pidfile"
            kill -TERM "$pid" 2>/dev/null || true
            sleep 2
            kill -KILL "$pid" 2>/dev/null || true
        fi
        rm -f "$PID_FILE"
    fi

    # Kill any paperclipai processes
    local pids
    pids=$(pgrep -f "paperclipai" 2>/dev/null || true)
    if [[ -n "$pids" ]]; then
        log "INFO: Killing paperclipai processes: $pids"
        echo "$pids" | xargs kill -TERM 2>/dev/null || true
        sleep 2
        echo "$pids" | xargs kill -KILL 2>/dev/null || true
    fi

    # Fallback: kill by port
    log "INFO: Checking port $PORT..."
    local port_pids
    port_pids=$(lsof -ti:${PORT} 2>/dev/null || fuser ${PORT}/tcp 2>/dev/null || true)
    if [[ -n "$port_pids" ]]; then
        log "INFO: Killing processes on port $PORT: $port_pids"
        echo "$port_pids" | xargs kill -KILL 2>/dev/null || true
        sleep 1
    fi

    # Wait and verify
    local wait_count=0
    while is_running && [[ $wait_count -lt 10 ]]; do
        sleep 1
        ((wait_count++))
    done

    if is_running; then
        log "WARN: Server still appears to be running. Manual check needed."
    else
        log "INFO: Paperclip server stopped."
    fi
}

cmd_restart() {
    cmd_stop
    sleep 1
    cmd_start
}

cmd_status() {
    if is_running; then
        log "INFO: Paperclip server is RUNNING on port $PORT"
        log "      UI: http://127.0.0.1:$PORT"

        local listener
        listener=$(ss -tlnp 2>/dev/null | grep ":${PORT} " || true)
        if [[ -n "$listener" ]]; then
            log "      Listener: $listener"
        fi
    else
        log "INFO: Paperclip server is NOT running."
        log "      Run: paperclip-npm-manager.sh start"
    fi
}

cmd_doctor() {
    check_cli
    log "INFO: Running paperclipai doctor..."

    local doctor_opt="${1:-}"
    if [[ "$doctor_opt" == "--repair" ]]; then
        log "INFO: Repair mode enabled (--repair --yes)"
        paperclipai doctor --repair --yes
    else
        paperclipai doctor
    fi
}

cmd_configure() {
    check_cli
    log "INFO: Opening Paperclip configuration..."
    paperclipai configure
}

cmd_onboard() {
    check_cli
    ensure_log_dir

    local onboard_log="$LOG_DIR/paperclip-onboard.log"

    log "INFO: Running paperclipai onboard --yes..."
    log "INFO: Onboard log: $onboard_log"

    local rc=0
    paperclipai onboard --yes "$@" 2>&1 | tee -a "$onboard_log" || rc=$?

    if [[ $rc -ne 0 ]]; then
        log "ERROR: Onboarding failed with exit code $rc."
        log "--- Last 40 lines of onboard log ($onboard_log) ---"
        tail -n 40 "$onboard_log" 2>/dev/null || true
        log "--- End onboard log ---"
        return 1
    fi

    log "INFO: Onboarding complete."
    log "      Data: $DATA_DIR/instances/default/"
}

cmd_backup() {
    local backup_dir="$HOME/paperclip-backups"
    local win_backup_dir="/mnt/e/__work/bak_paperclip"
    local timestamp
    timestamp=$(date +"%Y%m%d_%H%M%S")
    local filename="paperclip-data-$timestamp.tar.gz"
    local backup_file="$backup_dir/$filename"

    mkdir -p "$backup_dir" "$win_backup_dir"

    log "INFO: Stopping server for backup..."
    cmd_stop

    log "INFO: Creating backup: $backup_file"
    tar -czf "$backup_file" \
      --exclude=".paperclip/instances/default/workspaces/*/node_modules" \
      --exclude=".paperclip/instances/default/workspaces/*/apps/*/node_modules" \
      --exclude=".paperclip/instances/default/workspaces/*/.github" \
      -C "$HOME" .paperclip/

    local size
    size=$(du -h "$backup_file" | cut -f1)
    log "INFO: Backup created: $size"

    log "INFO: Copying to Windows: $win_backup_dir/"
    cp "$backup_file" "$win_backup_dir/"

    log "INFO: Removing temporary local backup..."
    rm -f "$backup_file"

    log "INFO: Backup saved to: $win_backup_dir/$filename"

    log "INFO: Restarting server..."
    cmd_start
}

cmd_restore() {
    local backup_file="$1"

    if [[ -z "$backup_file" ]]; then
        log "ERROR: No backup file specified."
        return 1
    fi

    if [[ "${backup_file:0:1}" != "/" ]]; then
        backup_file="$HOME/paperclip-backups/$backup_file"
    fi

    if [[ ! -f "$backup_file" ]]; then
        log "ERROR: Backup file not found: $backup_file"
        return 1
    fi

    log "INFO: Stopping server for restore..."
    cmd_stop

    log "INFO: Restoring from: $backup_file"
    tar -xzf "$backup_file" -C "$HOME"
    log "INFO: Restore complete."

    log "INFO: Restarting server..."
    cmd_start
}

cmd_upgrade() {
    check_cli

    log "INFO: Checking current version..."
    npm list -g paperclipai 2>/dev/null || true

    log "INFO: Upgrading paperclipai..."
    npm update -g paperclipai

    log "INFO: Upgrade complete."
    npm list -g paperclipai 2>/dev/null || true
}

cmd_logs() {
    ensure_log_dir
    if [[ -f "$LOG_FILE" ]]; then
        log "INFO: Showing last 50 lines of $LOG_FILE (Ctrl+C to exit)"
        tail -n 50 -f "$LOG_FILE"
    else
        log "INFO: No log file yet. Start the server first."
    fi
}

# ------------------------------------------------------------------
# Help
# ------------------------------------------------------------------
show_help() {
    cat <<'EOF'
Paperclip NPM Manager

Usage:
  ./paperclip-npm-manager.sh <command> [args]

Commands:
  start        Start Paperclip server (background, via paperclipai run)
  stop         Stop Paperclip server
  restart      Restart the server
  status       Check if the server is running
  doctor       Run diagnostics (paperclipai doctor)
  configure    Edit configuration (paperclipai configure)
  onboard      Run first-time setup (paperclipai onboard --yes)
  backup       Stop server, create data backup, restart
  restore      Restore from a backup file
  upgrade      Update paperclipai to latest version
  logs         Tail the server log file

Examples:
  ./paperclip-npm-manager.sh start
  ./paperclip-npm-manager.sh status
  ./paperclip-npm-manager.sh logs
EOF
}

# ------------------------------------------------------------------
# Main
# ------------------------------------------------------------------
main() {
    local cmd="${1:-help}"
    shift || true

    case "$cmd" in
        start)       cmd_start "$@" ;;
        stop)        cmd_stop "$@" ;;
        restart)     cmd_restart "$@" ;;
        status)      cmd_status "$@" ;;
        doctor)      cmd_doctor "$@" ;;
        configure)   cmd_configure "$@" ;;
        onboard)     cmd_onboard "$@" ;;
        backup)      cmd_backup "$@" ;;
        restore)     cmd_restore "$@" ;;
        upgrade)     cmd_upgrade "$@" ;;
        logs)        cmd_logs "$@" ;;
        help|--help|-h) show_help ;;
        *)
            echo "Unknown command: $cmd"
            show_help
            exit 1
            ;;
    esac
}

main "$@"
