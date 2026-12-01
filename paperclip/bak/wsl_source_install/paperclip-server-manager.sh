#!/usr/bin/env bash
# Paperclip Server Manager for WSL
# Usage: ./paperclip-server-manager.sh {start|stop|restart|status|logs|open|onboard|configure|doctor|pullbuild}
#
# Environment: WSL Ubuntu 24.04
# Project: /home/yg/paperclip
# Server URL: http://127.0.0.1:3100

set -euo pipefail

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
REPO_DIR="/home/yg/paperclip"
LOG_DIR="$HOME/.paperclip/instances/default/logs"
LOG_FILE="$LOG_DIR/paperclip-server.log"
PID_FILE="$HOME/.paperclip/paperclip.pid"
PORT=3100

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

check_repo() {
    if [[ ! -d "$REPO_DIR" ]]; then
        log "ERROR: Project directory not found: $REPO_DIR"
        log "Please clone paperclip to $REPO_DIR first:"
        log "  git clone https://github.com/paperclipai/paperclip.git $REPO_DIR"
        exit 1
    fi
    if [[ ! -f "$REPO_DIR/package.json" ]]; then
        log "ERROR: package.json not found in $REPO_DIR"
        exit 1
    fi
}

check_deps() {
    if ! command -v node &>/dev/null; then
        log "ERROR: Node.js not found. Install it first."
        exit 1
    fi
    if ! command -v pnpm &>/dev/null; then
        log "ERROR: pnpm not found. Installing via npm..."
        npm install -g pnpm
    fi
    local node_version
    node_version=$(node --version | sed 's/v//')
    log "Node.js: $node_version | pnpm: $(pnpm --version)"
}

is_running() {
    # Port check only — fast and reliable since we always start on port 3100.
    # Avoids pnpm invocations which are slow on 9P mounts (WSL2 ↔ Windows).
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
    check_repo
    check_deps

    if is_running; then
        log "INFO: Paperclip server is already running on port $PORT"
        log "      UI: http://127.0.0.1:$PORT"
        return 0
    fi

    if [[ ! -f "$REPO_DIR/server/dist/index.js" ]]; then
        log "ERROR: Build output not found: server/dist/index.js"
        log "       The server needs a one-time build first."
        log "       Run: ./paperclip-server-manager.sh pullbuild"
        return 1
    fi

    ensure_log_dir

    log "INFO: Starting Paperclip server..."
    log "      Repo: $REPO_DIR"
    log "      Log:  $LOG_FILE"

    cd "$REPO_DIR/server"
    # script -q allocates a pseudo-TTY (Node.js can hang without one when
    # stdin=/dev/null). setsid detaches from the shell session.
    # node --import tsx runs pre-compiled dist/index.js; the tsx loader
    # handles .ts imports from workspace packages (db, shared, etc.).
    setsid bash -c "PAPERCLIP_UI_DEV_MIDDLEWARE=true PAPERCLIP_MIGRATION_AUTO_APPLY=true TERM=xterm script -q -c 'node --import tsx dist/index.js' '$LOG_FILE' > /dev/null 2>&1" &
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
    done

    log "INFO: Paperclip server is UP!"
    log "      UI:   http://127.0.0.1:$PORT"
    log "      API:  http://127.0.0.1:$PORT/api"
    log "      Log:  $LOG_FILE"
    log "      Data: $HOME/.paperclip/instances/default/"
}

cmd_stop() {
    check_repo
    cd "$REPO_DIR"

    log "INFO: Stopping Paperclip server..."

    # Try graceful stop via dev-service first
    if pnpm --silent dev:stop 2>/dev/null; then
        log "INFO: Graceful stop via dev-service succeeded."
    else
        log "WARN: dev:stop failed or no services registered."
    fi

    # Kill any remaining server processes (node dist/index.js in server/)
    local pids
    pids=$(pgrep -f "dist/index\.js" || true)
    if [[ -n "$pids" ]]; then
        log "INFO: Killing server processes: $pids"
        echo "$pids" | xargs kill -TERM 2>/dev/null || true
        sleep 2
        echo "$pids" | xargs kill -KILL 2>/dev/null || true
    fi

    # Kill by PID file (nohup shell)
    if [[ -f "$PID_FILE" ]]; then
        local pid
        pid=$(cat "$PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            log "INFO: Killing PID $pid from pidfile"
            kill -TERM "$pid" 2>/dev/null || true
            sleep 1
            kill -KILL "$pid" 2>/dev/null || true
        fi
        rm -f "$PID_FILE"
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
        log "      lsof -i :$PORT  OR  ss -tlnp | grep $PORT"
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

        # Show dev-service registry
        if cd "$REPO_DIR" 2>/dev/null; then
            pnpm --silent dev:list 2>/dev/null || true
        fi

        # Show port listener
        local listener
        listener=$(ss -tlnp 2>/dev/null | grep ":${PORT} " || true)
        if [[ -n "$listener" ]]; then
            log "      Listener: $listener"
        fi
    else
        log "INFO: Paperclip server is NOT running."
        log "      Run: ./paperclip-server-manager.sh start"
    fi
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

cmd_open() {
    log "INFO: Paperclip UI: http://127.0.0.1:$PORT"
    # Try to open browser in WSL (WSLg or xdg-open)
    if command -v xdg-open >/dev/null 2>&1; then
        xdg-open "http://127.0.0.1:$PORT" >/dev/null 2>&1 || true
    elif command -v wslview >/dev/null 2>&1; then
        wslview "http://127.0.0.1:$PORT" >/dev/null 2>&1 || true
    else
        log "INFO: Please open http://127.0.0.1:$PORT in your browser."
    fi
}

cmd_onboard() {
    check_repo
    check_deps
    cd "$REPO_DIR"
    ensure_log_dir

    if [[ ! -f cli/node_modules/tsx/dist/cli.mjs ]]; then
        log "ERROR: Dependencies not installed (cli/node_modules/tsx missing)."
        log "       Run './paperclip-server-manager.sh pullbuild' first,"
        log "       or use option [R] Fresh Install / [8] Pull & Build."
        return 1
    fi

    local onboard_log="$LOG_DIR/paperclip-onboard.log"

    log "INFO: Running Paperclip onboarding..."
    log "INFO: Onboard log: $onboard_log"

    # Run onboard directly (foreground). The CLI starts a dev server during
    # setup, performs onboarding, then exits. After this, the bridge script
    # will call start to launch the server normally.
    # Use the locally built CLI (via tsx) instead of "npx paperclipai" because
    # npx downloads @paperclipai/server from npm, which may not have all
    # dependencies (e.g. vite) needed when PAPERCLIP_UI_DEV_MIDDLEWARE=true.
    local rc=0
    PAPERCLIP_UI_DEV_MIDDLEWARE=true PAPERCLIP_MIGRATION_AUTO_APPLY=true TERM=xterm \
        node cli/node_modules/tsx/dist/cli.mjs cli/src/index.ts onboard --yes "$@" \
        2>&1 | tee -a "$onboard_log" || rc=$?

    if [[ $rc -ne 0 ]]; then
        log "ERROR: Onboarding failed with exit code $rc."
        log "--- Last 40 lines of onboard log ($onboard_log) ---"
        tail -n 40 "$onboard_log" 2>/dev/null || true
        log "--- End onboard log ---"
        return 1
    fi

    log "INFO: Onboarding complete."
    log "      Data: $HOME/.paperclip/instances/default/"
}

cmd_configure() {
    check_repo
    cd "$REPO_DIR"
    log "INFO: Opening Paperclip configuration..."
    node cli/node_modules/tsx/dist/cli.mjs cli/src/index.ts configure
}

cmd_doctor() {
    check_repo
    cd "$REPO_DIR"
    log "INFO: Running Paperclip doctor..."
    node cli/node_modules/tsx/dist/cli.mjs cli/src/index.ts doctor
}

cmd_pullbuild() {
    check_repo
    check_deps
    cd "$REPO_DIR"

    log "INFO: Pulling latest changes..."
    git pull

    log "INFO: Installing dependencies..."
    pnpm install

    log "INFO: Building all packages..."
    pnpm run preflight:workspace-links 2>/dev/null || true
    pnpm -r build

    # Wipe dist check so next start picks up new build
    if [[ -f "$REPO_DIR/server/dist/index.js" ]]; then
        log "INFO: Pull & build complete."
        log "      Server ready to start."
    else
        log "ERROR: Build failed — server/dist/index.js not found."
        return 1
    fi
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

cmd_list_backups() {
    local backup_dir="${1:-$HOME/paperclip-backups}"
    if [[ ! -d "$backup_dir" ]]; then
        echo "No backups found."
        return
    fi

    # shellcheck disable=SC2206
    local files=("$backup_dir"/paperclip-*.tar.gz)
    if [[ ${#files[@]} -eq 0 || ! -e "${files[0]}" ]]; then
        echo "No backups found."
        return
    fi

    echo "Available backups in $backup_dir:"
    echo "------------------"
    local i=1
    for f in "$backup_dir"/paperclip-*.tar.gz; do
        [[ -f "$f" ]] || continue
        local name size date
        name=$(basename "$f")
        size=$(du -h "$f" | cut -f1)
        date=$(stat -c '%y' "$f" | cut -d. -f1)
        printf "  [%d] %s  (%s, %s)\n" "$i" "$(basename "$f")" "$date" "$size"
        i=$((i + 1))
    done
}

cmd_restore() {
    local backup_file="$1"

    if [[ -z "$backup_file" ]]; then
        log "ERROR: No backup file specified."
        return 1
    fi

    # Accept bare filename (resolve to ~/paperclip-backups/) or absolute path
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

# ------------------------------------------------------------------
# Help
# ------------------------------------------------------------------
show_help() {
    cat <<'EOF'
Paperclip Server Manager

Usage:
  ./paperclip-server-manager.sh <command> [args]

Commands:
  start        Start the Paperclip server (background)
  stop         Stop the Paperclip server
  restart      Restart the server
  status       Check if the server is running
  logs         Tail the server log file
  open         Print URL and try to open browser
  onboard      Run first-time setup (paperclipai onboard)
  configure    Edit config interactively
  doctor       Run health check
  pullbuild    Git pull + pnpm install + pnpm -r build
  backup       Stop server, create data backup, restart
  list-backups Show available backups
  restore      Restore from a backup file

Examples:
  ./paperclip-server-manager.sh start
  ./paperclip-server-manager.sh logs
  ./paperclip-server-manager.sh stop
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
        logs)        cmd_logs "$@" ;;
        open)        cmd_open "$@" ;;
        onboard)     cmd_onboard "$@" ;;
        configure)   cmd_configure "$@" ;;
        doctor)      cmd_doctor "$@" ;;
        pullbuild)   cmd_pullbuild "$@" ;;
        backup)      cmd_backup "$@" ;;
        restore)     cmd_restore "$@" ;;
        list-backups) cmd_list_backups "$@" ;;
        help|--help|-h) show_help ;;
        *)
            echo "Unknown command: $cmd"
            show_help
            exit 1
            ;;
    esac
}

main "$@"
