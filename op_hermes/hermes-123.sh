#!/usr/bin/env bash
# Hermes Remote Manager — 192.168.1.123
# Usage:
#   ./hermes-menu.sh              # Interactive menu
#   ./hermes-menu.sh start        # One-shot command
#   ./hermes-menu.sh status       # One-shot command
#
# Requirements: SSH access to yg@192.168.1.123, hermes-cli installed remotely

set -euo pipefail

# ------------------------------------------------------------------
# Config
# ------------------------------------------------------------------
REMOTE_HOST="yg@192.168.1.123"
REMOTE_HERMES_BIN="/home/yg/.local/bin/hermes"
REMOTE_BAK_DIR="/home/yg/__work/bak_hermes_123"

# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------
_ssh() {
    ssh -q "${REMOTE_HOST}" "$@"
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

_banner() {
    local status_text status_color
    if _test_gateway_running; then
        status_text="RUNNING"
        status_color="\033[32m"
    else
        status_text="STOPPED"
        status_color="\033[31m"
    fi
    echo ""
    echo -e "\033[36m========================================\033[0m"
    echo -e "\033[36m  Hermes Remote Manager (192.168.1.123) \033[0m"
    echo -e "  Status: ${status_color}${status_text}\033[0m"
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
    echo -e "  \033[33m[9] Update Hermes       - hermes update --yes\033[0m"
    echo -e "  \033[33m[10] Check Version       - hermes version\033[0m"
    echo ""
    echo -e "  \033[35m[11] Install Hermes      - curl install script\033[0m"
    echo -e "  \033[35m[12] Hermes Setup        - hermes setup + gateway install\033[0m"
    echo ""
    echo -e "  \033[90m[0] Exit                - Quit menu\033[0m"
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

    # Ensure directory exists
    _ssh "mkdir -p '${REMOTE_BAK_DIR}'"

    # Generate timestamped backup
    local ts
    ts=$(date +%Y%m%d_%H%M%S)
    local bak_file="${REMOTE_BAK_DIR}/hermes-backup-${ts}.zip"

    echo ""
    echo -e "\033[32m[Step 1/2] Creating backup with hermes-cli...\033[0m"
    _hermes backup --output "${bak_file}"

    echo -e "\033[32m[Step 2/2] Restarting gateway if it was running...\033[0m"
    if [[ "$was_running" == true ]]; then
        action_start
    fi

    echo ""
    echo -e "\033[32m[SUCCESS] Backup saved to ${bak_file}\033[0m"
}

action_restore() {
    echo -e "\n\033[90m[Action] Fetching available backups...\033[0m"
    echo -e "  Path: ${REMOTE_BAK_DIR}\033[0m"

    local list_json
    list_json=$(_ssh "ls -1t '${REMOTE_BAK_DIR}'/hermes-backup-*.zip 2>/dev/null || true")

    if [[ -z "$list_json" ]]; then
        echo -e "\033[33m  No backup files found.\033[0m"
        return
    fi

    local backups=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && backups+=("$line")
    done <<< "$list_json"

    echo ""
    local i=1
    for b in "${backups[@]}"; do
        local name size_human
        name=$(basename "$b")
        size_human=$(_ssh "du -h '${b}' | cut -f1")
        local mtime
        mtime=$(_ssh "stat -c '%y' '${b}' | cut -d'.' -f1")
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

    local selected="${backups[$idx]}"
    local selected_name
    selected_name=$(basename "$selected")

    echo -e "\n\033[32m[Restoring] ${selected_name}\033[0m"

    local was_running=false
    if _test_gateway_running; then
        was_running=true
        action_stop
    fi

    echo ""
    echo -e "\033[32m[Step 1/2] Restoring backup with hermes import...\033[0m"
    _hermes import --force "${selected}"

    echo -e "\033[32m[Step 2/2] Restarting gateway if it was running...\033[0m"
    if [[ "$was_running" == true ]]; then
        action_start
    fi

    echo ""
    echo -e "\033[32m[SUCCESS] Restore completed.\033[0m"
}

action_delete_backup() {
    while true; do
        echo -e "\n\033[90m[Action] Fetching available backups...\033[0m"
        echo -e "  Path: ${REMOTE_BAK_DIR}\033[0m"

        local list_json
        list_json=$(_ssh "ls -1t '${REMOTE_BAK_DIR}'/hermes-backup-*.zip 2>/dev/null || true")

        if [[ -z "$list_json" ]]; then
            echo -e "\033[33m  No backup files found.\033[0m"
            return
        fi

        local backups=()
        while IFS= read -r line; do
            [[ -n "$line" ]] && backups+=("$line")
        done <<< "$list_json"

        echo ""
        local i=1
        for b in "${backups[@]}"; do
            local name size_human
            name=$(basename "$b")
            size_human=$(_ssh "du -h '${b}' | cut -f1")
            local mtime
            mtime=$(_ssh "stat -c '%y' '${b}' | cut -d'.' -f1")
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
        _ssh "rm -f '${selected}'"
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
    # so progress output is visible (lazy_deps._venv_pip_install uses
    # capture_output=True which hides everything).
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

    # Pre-PM installs wrote ~/.local/bin/hermes exec'ing venv/bin/hermes.
    # The new installer's ownership guard (_launchers.py _owns_launcher)
    # doesn't recognize that path, silently skips overwriting it, and the
    # stale launcher dangles. Move it aside so the installer can publish.
    _ssh "if grep -q 'venv/bin/hermes' \"\$HOME/.local/bin/hermes\" 2>/dev/null; then
        mv -f \"\$HOME/.local/bin/hermes\" \"\$HOME/.local/bin/hermes.stale.\$(date +%Y%m%d%H%M%S)\" && \
        echo '  -> stale venv-era launcher moved aside (~/.local/bin/hermes.stale.*)';
    fi"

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

# ------------------------------------------------------------------
# Setup Sub-Menu
# ------------------------------------------------------------------
show_setup_submenu() {
    while true; do
        clear
        echo ""
        echo -e "\033[35m========================================\033[0m"
        echo -e "\033[35m  Hermes Setup (192.168.1.123)\033[0m"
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

        read -rp "Select an option (0-12): " choice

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
            0)
                echo -e "\n\033[36mGoodbye!\033[0m"
                exit 0
                ;;
            *)
                echo -e "\n\033[31mInvalid option. Please choose 0-12.\033[0m"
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
        *)
            echo -e "\033[31mUnknown command: $cmd\033[0m"
            echo -e "\033[90mValid commands: start, stop, restart, status, doctor, backup, restore, delete, update, version, install, setup, gateway-install\033[0m"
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
    echo -e "\033[31mERROR: Cannot connect to ${REMOTE_HOST} via SSH.\033[0m"
    echo -e "\033[90m       Ensure SSH key is configured or passwordless auth is set up.\033[0m"
    exit 1
fi

if [[ $# -ge 1 ]]; then
    run_oneshot "$1"
else
    show_interactive_menu
fi
