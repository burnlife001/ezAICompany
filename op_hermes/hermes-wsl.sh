#!/usr/bin/env bash
# Hermes Remote Manager — 127.0.0.1
# Usage:
#   ./hermes-menu.sh              # Interactive menu
#   ./hermes-menu.sh start        # One-shot command
#   ./hermes-menu.sh status       # One-shot command
#
# Requirements: SSH access to yg@127.0.0.1, hermes-cli installed remotely

set -euo pipefail

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
REMOTE_HOST="yg@127.0.0.1"
REMOTE_HERMES_BIN="/home/yg/.local/bin/hermes"
REMOTE_BAK_DIR="/home/yg/__work/bak_hermes_wsl"

# Detect Windows path prefix: WSL uses /mnt/e, Git Bash/MSYS uses /e
if [[ -d "/mnt/e" ]]; then
    LOCAL_WIN_BAK_DIR="/mnt/e/bak_hermes_wsl"
elif [[ -d "/e" ]]; then
    LOCAL_WIN_BAK_DIR="/e/bak_hermes_wsl"
else
    echo -e "\033[31mERROR: Cannot find Windows E: drive mount point.\033[0m"
    echo -e "\033[90m       Expected /mnt/e (WSL) or /e (Git Bash).\033[0m"
    exit 1
fi

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
_ssh() {
    # ServerAliveInterval: send keepalive every 15s to detect stalled connections
    # ServerAliveCountMax: disconnect after 4 failed keepalives (60s total)
    ssh -q -o ServerAliveInterval=15 -o ServerAliveCountMax=4 "${REMOTE_HOST}" "$@"
}

_hermes() {
    _ssh "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && \"${REMOTE_HERMES_BIN}\" $*"
}

_test_gateway_running() {
    local out
    out=$(_hermes gateway status 2>/dev/null) || true
    if echo "$out" | grep -q "active (running)"; then
        return 0
    fi
    return 1
}

# Echo the WebUI URL (e.g. http://127.0.0.1:7860) if `hermes serve` is running
# on the remote host; returns 1 otherwise. Tries the serve log first (most
# reliable — hermes itself prints the bound URL at startup), then falls back
# to ss to discover the listening port, then to a process-only check.
_get_webui_url() {
    # Process must be running — never trust stale log files
    if ! _ssh "pgrep -af '[h]ermes serve' >/dev/null 2>&1"; then
        return 1
    fi

    local log_file="/tmp/hermes-webui/serve.log"

    # Try 1: read a full URL from the log (e.g. http://127.0.0.1:9119)
    local url
    url=$(_ssh "grep -oE 'https?://127\\.0\\.0\\.1:[0-9]+' '${log_file}' 2>/dev/null | head -n1" 2>/dev/null) || true
    if [[ -n "$url" ]]; then
        echo "$url"
        return 0
    fi

    # Try 2: parse port from HERMES_DASHBOARD_READY port=XXXX
    local port
    port=$(_ssh "grep -oE 'HERMES_DASHBOARD_READY port=[0-9]+' '${log_file}' 2>/dev/null | head -n1 | sed 's/.*port=//'" 2>/dev/null) || true
    if [[ -n "$port" ]]; then
        echo "http://127.0.0.1:${port}"
        return 0
    fi

    # Try 3: discover listening port via ss
    port=$(_ssh "ss -ltnp 2>/dev/null | grep -E 'hermes' | grep -oE '127\\.0\\.0\\.1:[0-9]+' | head -n1 | cut -d: -f2" 2>/dev/null) || true
    if [[ -n "$port" ]]; then
        echo "http://127.0.0.1:${port}"
    else
        return 1
    fi
}

_banner() {
    local status_text status_color
    if _test_gateway_running; then
        status_text="RUNNING"
        status_color="\033[32m"
    else
        status_text="STOPPED"
        status_color="\033[31m"
    fi

    local webui_text="stopped" webui_color="\033[90m"
    local webui_url
    if webui_url=$(_get_webui_url); then
        webui_text="${webui_url}"
        webui_color="\033[36m"
    fi

    echo ""
    echo -e "\033[36m========================================\033[0m"
    echo -e "\033[36m  Hermes Remote Manager (127.0.0.1) \033[0m"
    echo -e "  Status: ${status_color}${status_text}\033[0m  WebUI: ${webui_color}${webui_text}\033[0m"
    echo -e "\033[36m========================================\033[0m"
    echo ""
}

_menu() {
    echo -e "  \033[36m[1] Start Gateway       - hermes gateway start\033[0m"
    echo -e "  \033[36m[2] Stop Gateway        - hermes gateway stop\033[0m"
    echo -e "  \033[36m[3] Restart Gateway     - stop then start\033[0m"
    echo ""
    echo -e "  \033[33m[4] Check Status        - hermes status + gateway status\033[0m"
    echo -e "  \033[33m[5] Run Doctor          - hermes doctor\033[0m"
    echo ""
    echo -e "  \033[32m[6] Backup Data         - stop, backup, restart\033[0m"
    echo -e "  \033[32m[7] Restore Data        - pick backup, import\033[0m"
    echo -e "  \033[31m[8] Delete Backup       - pick backup, delete\033[0m"
    echo ""
    echo -e "  \033[33m[9]  Update Hermes       - hermes update --yes\033[0m"
    echo -e "  \033[33m[10] Check Version       - hermes version\033[0m"
    echo ""
    echo -e "  \033[35m[11] Install Hermes      - curl install script\033[0m"
    echo -e "  \033[35m[12] Hermes Setup        - hermes setup + gateway install\033[0m"
    echo ""
    echo -e "  \033[36m[13] Start WebUI         - hermes serve (background)\033[0m"
    echo -e "  \033[36m[14] Stop WebUI          - hermes dashboard --stop\033[0m"
    echo ""
    echo -e "  \033[35m[15] Cleanup Sessions    - delete all sessions\033[0m"
    echo ""
    echo -e "  \033[90m[0]  Exit                - Quit menu\033[0m"
    echo ""
}

_pause() {
    echo ""
    read -rp "Press Enter to return to menu..."
}

# ------------------------------------------------------------------
# Menu Actions
# ------------------------------------------------------------------
action_start() {
    echo -e "\n\033[32m[Action] Starting Hermes gateway...\033[0m"
    _hermes gateway start
    echo ""
    local attempts=0
    while [[ $attempts -lt 15 ]]; do
        sleep 1
        attempts=$((attempts + 1))
        if _test_gateway_running; then
            echo -e "\n\033[32m[SUCCESS] Gateway is running.\033[0m"
            return
        fi
    done
    echo -e "\n\033[33m[WARN] Gateway not responding yet. Use [4] to check status in a few seconds.\033[0m"
}

action_stop() {
    echo -e "\n\033[31m[Action] Stopping Hermes gateway...\033[0m"
    _hermes gateway stop
    local attempts=0
    while [[ $attempts -lt 8 ]]; do
        sleep 1
        attempts=$((attempts + 1))
        if ! _test_gateway_running; then
            echo -e "\n\033[32m[SUCCESS] Gateway stopped.\033[0m"
            return
        fi
    done
    echo -e "\n\033[33m[WARN] Gateway may still be running. Use [4] to check status.\033[0m"
}

action_restart() {
    echo -e "\n\033[33m[Action] Restarting Hermes gateway...\033[0m"
    _hermes gateway restart
    sleep 2
    if _test_gateway_running; then
        echo -e "\n\033[32m[SUCCESS] Gateway is running.\033[0m"
    else
        echo -e "\n\033[33m[WARN] Gateway not responding yet. Use [4] to check status.\033[0m"
    fi
}

action_status() {
    echo -e "\n\033[36m[Action] Hermes status...\033[0m"
    _hermes status
    echo ""
    echo -e "\033[36m[Action] Gateway status...\033[0m"
    _hermes gateway status
}

action_doctor() {
    echo -e "\n\033[35m[Action] Running Hermes doctor...\033[0m"
    _hermes doctor
}

action_backup() {
    echo -e "\n\033[32m[Action] Backing up Hermes data...\033[0m"
    echo -e "\033[90m[NOTE] Server will be stopped during backup, then restarted.\033[0m"

    local was_running=false
    if _test_gateway_running; then
        was_running=true
        action_stop
    fi

    # Ensure remote directory exists
    _ssh "mkdir -p '${REMOTE_BAK_DIR}'"

    # Generate timestamped backup on remote
    local ts
    ts=$(date +%Y%m%d_%H%M%S)
    local remote_bak_file="${REMOTE_BAK_DIR}/hermes-backup-${ts}.zip"
    local local_bak_file="${LOCAL_WIN_BAK_DIR}/hermes-backup-${ts}.zip"

    echo ""
    echo -e "\033[32m[Step 1/3] Creating backup with hermes-cli on remote...\033[0m"
    _hermes backup --output "${remote_bak_file}" | grep -v "^Restore with:"

    echo -e "\033[32m[Step 2/3] Copying backup to Windows directory ${LOCAL_WIN_BAK_DIR}...\033[0m"
    mkdir -p "${LOCAL_WIN_BAK_DIR}"
    scp -q "${REMOTE_HOST}:${remote_bak_file}" "${local_bak_file}"

    echo -e "\033[32m[Step 3/3] Cleaning up remote zip and restarting gateway...\033[0m"
    _ssh "rm -f '${remote_bak_file}'"
    if [[ "$was_running" == true ]]; then
        action_start
    fi

    echo ""
    echo -e "\033[32m[SUCCESS] Backup saved to ${local_bak_file}\033[0m"
}

action_restore() {
    echo -e "\n\033[90m[Action] Fetching available backups from Windows directory...\033[0m"
    echo -e "  Path: ${LOCAL_WIN_BAK_DIR}\033[0m"

    if [[ ! -d "${LOCAL_WIN_BAK_DIR}" ]]; then
        echo -e "\033[33m  Windows backup directory does not exist.\033[0m"
        return
    fi

    local list_files
    list_files=$(ls -1t "${LOCAL_WIN_BAK_DIR}"/hermes-backup-*.zip 2>/dev/null || true)

    if [[ -z "$list_files" ]]; then
        echo -e "\033[33m  No backup files found.\033[0m"
        return
    fi

    local backups=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && backups+=("$line")
    done <<< "$list_files"

    local selected selected_name
    if [[ ${#backups[@]} -eq 1 ]]; then
        selected="${backups[0]}"
        selected_name=$(basename "$selected")
        echo -e "  \033[90mFound single backup: ${selected_name}\033[0m"
    else
        echo ""
        local i=1
        for b in "${backups[@]}"; do
            local name size_human mtime
            name=$(basename "$b")
            size_human=$(du -h "$b" | cut -f1)
            mtime=$(stat -c '%y' "$b" | cut -d'.' -f1)
            echo -e "  \033[36m[$i] ${name}  (${mtime}, ${size_human})\033[0m"
            i=$((i + 1))
        done
        echo -e "  \033[90m[0] Cancel\033[0m"
        echo ""

        read -rp "Select backup to restore: " choice
        if [[ -z "$choice" || "$choice" == "0" ]]; then
            return
        fi

        local idx=$((choice - 1))
        if [[ $idx -lt 0 || $idx -ge ${#backups[@]} ]]; then
            echo -e "\033[31m  Invalid selection.\033[0m"
            return
        fi

        selected="${backups[$idx]}"
        selected_name=$(basename "$selected")
    fi

    local remote_selected="${REMOTE_BAK_DIR}/${selected_name}"

    echo -e "\n\033[32m[Restoring] ${selected_name}\033[0m"

    local was_running=false
    if _test_gateway_running; then
        was_running=true
        action_stop
    fi

    echo ""
    echo -e "\033[32m[Step 1/3] Copying backup to remote ${REMOTE_BAK_DIR}...\033[0m"
    _ssh "mkdir -p '${REMOTE_BAK_DIR}'"
    scp -q "$selected" "${REMOTE_HOST}:${remote_selected}"

    echo -e "\033[32m[Step 2/3] Restoring backup with hermes import...\033[0m"
    _hermes import --force "${remote_selected}"

    echo -e "\033[32m[Step 3/3] Cleaning up remote temp files and restarting gateway...\033[0m"
    _ssh "rm -f '${REMOTE_BAK_DIR}'/hermes-backup-*.zip"
    if [[ "$was_running" == true ]]; then
        action_start
    fi

    echo ""
    echo -e "\033[32m[SUCCESS] Restore completed.\033[0m"
}

action_delete_backup() {
    while true; do
        echo -e "\n\033[90m[Action] Fetching available backups from Windows directory...\033[0m"
        echo -e "  Path: ${LOCAL_WIN_BAK_DIR}\033[0m"

        if [[ ! -d "${LOCAL_WIN_BAK_DIR}" ]]; then
            echo -e "\033[33m  Windows backup directory does not exist.\033[0m"
            return
        fi

        local list_files
        list_files=$(ls -1t "${LOCAL_WIN_BAK_DIR}"/hermes-backup-*.zip 2>/dev/null || true)

        if [[ -z "$list_files" ]]; then
            echo -e "\033[33m  No backup files found.\033[0m"
            return
        fi

        local backups=()
        while IFS= read -r line; do
            [[ -n "$line" ]] && backups+=("$line")
        done <<< "$list_files"

        echo ""
        local i=1
        for b in "${backups[@]}"; do
            local name size_human mtime
            name=$(basename "$b")
            size_human=$(du -h "$b" | cut -f1)
            mtime=$(stat -c '%y' "$b" | cut -d'.' -f1)
            echo -e "  \033[36m[$i] ${name}  (${mtime}, ${size_human})\033[0m"
            i=$((i + 1))
        done
        echo -e "  \033[90m[0] Return to menu\033[0m"
        echo ""

        read -rp "Select backup to delete: " choice
        if [[ -z "$choice" || "$choice" == "0" ]]; then
            return
        fi

        local idx=$((choice - 1))
        if [[ $idx -lt 0 || $idx -ge ${#backups[@]} ]]; then
            echo -e "\033[31m  Invalid selection.\033[0m"
            continue
        fi

        local selected="${backups[$idx]}"
        local selected_name
        selected_name=$(basename "$selected")

        echo -e "\n\033[90m[Deleting] ${selected_name}...\033[0m"
        rm -f "$selected"
        echo -e "\033[32m[SUCCESS] Backup deleted.\033[0m"
    done
}

action_update() {
    echo -e "\n\033[33m[Action] Updating Hermes...\033[0m"
    local HERMES_DIR="/home/yg/.hermes/hermes-agent"
    local VENV_PYTHON="${HERMES_DIR}/venv/bin/python3"

    # Step 1: git pull (combined fetch+merge, faster than hermes update's
    # separate fetch negotiation).  Use tee to show real-time progress
    # while still capturing output for the "Already up to date" check.
    echo -e "\033[90m  → git pull...\033[0m"
    local pull_tmp
    pull_tmp=$(_ssh "mktemp /tmp/hermes-pull.XXXXXX") || true
    _ssh "cd '${HERMES_DIR}' && git pull --ff-only --progress 2>&1 | tee '${pull_tmp}'" || true
    local pull_out
    pull_out=$(_ssh "cat '${pull_tmp}' 2>/dev/null") || true
    _ssh "rm -f '${pull_tmp}'" 2>/dev/null

    if echo "$pull_out" | grep -q "Already up to date"; then
        echo -e "\033[90m  (already up to date)\033[0m"
    fi

    # Step 2: update venv dependencies
    echo -e "\033[90m  → updating venv...\033[0m"
    _ssh "rm -f '${HERMES_DIR}/venv/.lock'" 2>/dev/null
    _ssh "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && cd '${HERMES_DIR}' && export ELECTRON_SKIP_BINARY_DOWNLOAD=1 && export VIRTUAL_ENV='${HERMES_DIR}/venv' && uv pip install -e .[all] 2>&1" || {
        echo -e "\n\033[31m[FAILED] venv update failed.\033[0m"
        return
    }

    # Step 3: refresh lazy backends
    # Use Python only to detect what's missing; run uv pip install directly
    # from shell so progress output is visible (lazy_deps._venv_pip_install
    # uses capture_output=True which hides everything).
    echo -e "\033[90m  → refreshing lazy backends...\033[0m"
    _ssh "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && cd '${HERMES_DIR}' && '${VENV_PYTHON}' -c \"
import subprocess as _sp, sys; sys.path.insert(0, '.')
from tools import lazy_deps

features = lazy_deps.active_features()
total = len(features)
refreshed = current = failed = 0

for i, feat in enumerate(features):
    missing = lazy_deps.feature_missing(feat)
    if not missing:
        current += 1
        continue
    pkgs = ' '.join(lazy_deps.feature_specs(feat))
    print(f'  [{i+1}/{total}] {feat}: installing {pkgs} ...', flush=True)
    venv = sys.exec_prefix
    r = _sp.run(['uv', 'pip', 'install'] + list(missing),
                env={**__import__('os').environ, 'VIRTUAL_ENV': venv, 'PATH': '/home/yg/.local/bin:/usr/bin:/bin'},
                timeout=300)
    if r.returncode == 0:
        print(f'  [{i+1}/{total}] {feat}: OK', flush=True)
        refreshed += 1
    else:
        err = (r.stderr or r.stdout or b'').decode()[-200:]
        print(f'  [{i+1}/{total}] {feat}: FAILED — {err}', flush=True)
        failed += 1

print(f'  {refreshed} refreshed, {current} current, {failed} failed', flush=True)
\"" || true

    echo -e "\n\033[32m[SUCCESS] Hermes updated.\033[0m"
    echo -e "\033[90m  → Run [3] Restart Gateway to load the new version\033[0m"
}

action_version() {
    echo -e "\n\033[33m[Action] Hermes version...\033[0m"
    _hermes version
}

action_install() {
    echo -e "\n\033[35m[Action] Installing Hermes...\033[0m"
    echo -e "\033[90m  curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash\033[0m"
    echo ""
    _ssh "curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash"
    echo ""
    echo -e "\033[32m[SUCCESS] Installation complete. Run [10] to verify.\033[0m"
}

action_setup() {
    echo -e "\n\033[35m[Action] Running Hermes setup...\033[0m"
    ssh -t "${REMOTE_HOST}" "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && \"${REMOTE_HERMES_BIN}\" setup"
    echo ""
    echo -e "\033[32m[SUCCESS] Hermes setup completed.\033[0m"
}

action_gateway_install() {
    echo -e "\n\033[35m[Action] Running Hermes gateway install...\033[0m"
    ssh -t "${REMOTE_HOST}" "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && \"${REMOTE_HERMES_BIN}\" gateway install"
    echo ""
    echo -e "\033[32m[SUCCESS] Hermes gateway install completed.\033[0m"
}

action_start_webui() {
    echo -e "\n\033[36m[Action] Starting Hermes webui (hermes serve)...\033[0m"
    local log_dir="/tmp/hermes-webui"
    local log_file="${log_dir}/serve.log"
    # Kill existing instance, then launch hermes serve in background.
    # Use --skip-build to avoid npm build dependency — serve the existing dist.
    _ssh "mkdir -p '${log_dir}' && pkill -f '[h]ermes serve' >/dev/null 2>&1; sleep 1; nohup '${REMOTE_HERMES_BIN}' serve --skip-build > '${log_file}' 2>&1 & disown" 2>/dev/null || true

    # Wait up to 10s for the process to start and port to be listening
    local attempts=0
    local ok=false
    while [[ $attempts -lt 10 ]]; do
        sleep 1
        attempts=$((attempts + 1))
        if _ssh "ss -ltnp 2>/dev/null | grep -Eq 'hermes.*:9119'" 2>/dev/null; then
            ok=true
            break
        fi
        # Also check the log for the ready message
        if _ssh "grep -q 'HERMES_DASHBOARD_READY' '${log_file}'" 2>/dev/null; then
            ok=true
            break
        fi
    done

    echo ""
    if $ok; then
        echo -e "\033[32m[SUCCESS] Hermes webui is running (http://127.0.0.1:9119).\033[0m"
    else
        local log_tail
        log_tail=$(_ssh "tail -5 '${log_file}' 2>/dev/null") || true
        if [[ -n "$log_tail" ]]; then
            echo -e "\033[33m[WARN] 'hermes serve' may not be running. Last log lines:\033[0m"
            echo -e "\033[90m${log_tail}\033[0m"
        else
            echo -e "\033[31m[FAILED] No log output. Check remote manually: ssh ${REMOTE_HOST} 'tail -f ${log_file}'\033[0m"
        fi
    fi
    echo -e "\033[90m  Log: ${REMOTE_HOST}:${log_file}\033[0m"
    echo -e "\033[90m  Tail: ssh ${REMOTE_HOST} 'tail -f ${log_file}'\033[0m"
}

action_stop_webui() {
    echo -e "\n\033[36m[Action] Stopping Hermes webui (hermes dashboard --stop)...\033[0m"
    _hermes dashboard --stop
    local attempts=0
    while [[ $attempts -lt 5 ]]; do
        sleep 1
        attempts=$((attempts + 1))
        if ! _ssh "pgrep -af '[h]ermes serve' >/dev/null 2>&1"; then
            echo -e "\n\033[32m[SUCCESS] Webui process is down.\033[0m"
            return
        fi
    done
    # Fallback: dashboard --stop didn't work, use pkill directly
    echo -e "\n\033[33m[INFO] 'hermes dashboard --stop' did not stop 'hermes serve'. Falling back to pkill...\033[0m"
    _ssh "pkill -f '[h]ermes serve' >/dev/null 2>&1" || true
    sleep 1
    if ! _ssh "pgrep -af '[h]ermes serve' >/dev/null 2>&1"; then
        echo -e "\n\033[32m[SUCCESS] Webui process is down (forced).\033[0m"
    else
        echo -e "\n\033[31m[FAIL] Unable to stop 'hermes serve'. Check remote manually.\033[0m"
        echo -e "       Run on remote:  pkill -f 'hermes serve'"
    fi
}

action_cleanup_sessions() {
    echo -e "\n\033[35m[Action] Cleaning up Hermes sessions...\033[0m"
    echo ""
    echo -e "  \033[90mThis will delete ALL sessions from the remote session store.\033[0m"
    echo -e "  \033[90mUseful when conversations get stuck with stale identity/model info.\033[0m"
    echo ""

    local stats_before stats_after count_before count_after
    stats_before=$(_hermes sessions stats 2>/dev/null || true)
    count_before=$(echo "$stats_before" | grep -E '^Total sessions:' | awk '{print $3}')
    [[ -z "$count_before" ]] && count_before="?"
    echo -e "  \033[90mTotal sessions: ${count_before}\033[0m"

    if [[ "$count_before" == "0" ]]; then
        echo ""
        echo -e "\033[32m[SUCCESS] No sessions to clean up.\033[0m"
        return
    fi

    echo ""
    read -rp "  Delete ALL sessions? [y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo -e "\n\033[90m[CANCELLED] No sessions were deleted.\033[0m"
        return
    fi

    echo ""
    echo -e "\033[90m  → deleting all sessions...\033[0m"

    local ids id deleted_count
    deleted_count=0
    ids=$(_hermes sessions list --limit 10000 2>/dev/null | grep -oE '[0-9]{8}_[0-9]{6}_[a-f0-9]+' | sort -u || true)

    if [[ -z "$ids" ]]; then
        echo -e "\033[33m[WARN] Could not enumerate session IDs; falling back to prune.\033[0m"
        _hermes sessions prune --yes 2>/dev/null || true
    else
        for id in $ids; do
            if _hermes sessions delete --yes "$id" >/dev/null 2>&1; then
                deleted_count=$((deleted_count + 1))
            else
                echo -e "\033[33m[WARN] Failed to delete session ${id}\033[0m"
            fi
        done
    fi

    stats_after=$(_hermes sessions stats 2>/dev/null || true)
    count_after=$(echo "$stats_after" | grep -E '^Total sessions:' | awk '{print $3}')
    [[ -z "$count_after" ]] && count_after="?"

    echo ""
    echo -e "\033[32m[SUCCESS] Cleaned up ${deleted_count} sessions. Remaining: ${count_after}\033[0m"
    echo -e "\033[90m  → Restart gateway if the active conversation was affected.\033[0m"
}

# ------------------------------------------------------------------
# Setup Sub-Menu
# ------------------------------------------------------------------
show_setup_submenu() {
    while true; do
        clear
        echo ""
        echo -e "\033[35m========================================\033[0m"
        echo -e "\033[35m  Hermes Setup (127.0.0.1)\033[0m"
        echo -e "\033[35m========================================\033[0m"
        echo ""
        echo -e "  \033[35m[1] Hermes Setup           - hermes setup\033[0m"
        echo -e "  \033[35m[2] Hermes Gateway Install - hermes gateway install\033[0m"
        echo ""
        echo -e "  \033[90m[0] Back to Main Menu\033[0m"
        echo ""

        read -rp "Select an option (0-2): " choice

        case "$choice" in
            1) action_setup ;;
            2) action_gateway_install ;;
            0) return ;;
            *)
                echo -e "\n\033[31mInvalid option. Please choose 0-2.\033[0m"
                ;;
        esac

        _pause
    done
}

# ------------------------------------------------------------------
# Interactive Mode
# ------------------------------------------------------------------
show_interactive_menu() {
    while true; do
        clear
        _banner
        _menu

        read -rp "Select an option (0-15): " choice

        case "$choice" in
            1) action_start ;;
            2) action_stop ;;
            3) action_restart ;;
            4) action_status ;;
            5) action_doctor ;;
            6) action_backup ;;
            7) action_restore ;;
            8) action_delete_backup ;;
            9) action_update ;;
            10) action_version ;;
            11) action_install ;;
            12) show_setup_submenu ;;
            13) action_start_webui ;;
            14) action_stop_webui ;;
            15) action_cleanup_sessions ;;
            0)
                echo -e "\n\033[36mGoodbye!\033[0m"
                exit 0
                ;;
            *)
                echo -e "\n\033[31mInvalid option. Please choose 0-15.\033[0m"
                ;;
        esac

        _pause
    done
}

# ------------------------------------------------------------------
# One-Shot Mode
# ------------------------------------------------------------------
run_oneshot() {
    local cmd="$1"
    case "$cmd" in
        start)     action_start ;;
        stop)      action_stop ;;
        restart)   action_restart ;;
        status)    action_status ;;
        doctor)    action_doctor ;;
        backup)    action_backup ;;
        restore)   action_restore ;;
        delete)    action_delete_backup ;;
        update)    action_update ;;
        version)   action_version ;;
        install)   action_install ;;
        setup)     action_setup ;;
        gateway-install) action_gateway_install ;;
        start-webui) action_start_webui ;;
        stop-webui)  action_stop_webui ;;
        cleanup-sessions) action_cleanup_sessions ;;
        *)
            echo -e "\033[31mUnknown command: $cmd\033[0m"
            echo -e "\033[90mValid commands: start, stop, restart, status, doctor, backup, restore, delete, update, version, install, setup, gateway-install, start-webui, stop-webui, cleanup-sessions\033[0m"
            exit 1
            ;;
    esac
}

# ------------------------------------------------------------------
# Main
# ------------------------------------------------------------------
if ! command -v ssh &>/dev/null; then
    echo -e "\033[31mERROR: ssh not found. Please install OpenSSH client first.\033[0m"
    exit 1
fi

# Test SSH connectivity
if ! _ssh "echo 'SSH_OK'" &>/dev/null; then
    echo ""
    echo -e "\033[31mERROR: Cannot connect to ${REMOTE_HOST} via SSH.\033[0m"
    echo -e "\033[90m       Ensure SSH key is configured or passwordless auth is set up.\033[0m"
    echo ""
    read -rp "Press Enter to exit..."
    exit 1
fi

if [[ $# -ge 1 ]]; then
    run_oneshot "$1"
else
    show_interactive_menu
fi
