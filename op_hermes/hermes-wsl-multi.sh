#!/usr/bin/env bash
# Hermes Remote Manager — 127.0.0.1 (multi-agent / profile edition)
# Usage:
#   ./hermes-wsl-multi.sh                           # Interactive menu
#   ./hermes-wsl-multi.sh start                     # One-shot command
#   ./hermes-wsl-multi.sh status                    # One-shot command
#   ./hermes-wsl-multi.sh update-stable             # Update to latest release tag
#   ./hermes-wsl-multi.sh profile-list              # One-shot profile command
#   ./hermes-wsl-multi.sh profile-use coder         # Switch to profile 'coder'
#   ./hermes-wsl-multi.sh profile-create coder      # Create profile 'coder'
#   ./hermes-wsl-multi.sh profile-export-batch      # Batch export profiles
#   ./hermes-wsl-multi.sh profile-import-batch      # Batch import profiles
#
# Requirements: SSH access to yg@127.0.0.1, hermes-cli installed remotely

set -euo pipefail
# This script is sometimes launched via interactive bash (bash -i / shortcut
# wrappers), where history expansion rewrites '!' inside double quotes and
# kills the parse ("bash: !\033[0m: event not found"). Disable it globally.
set +o histexpand 2>/dev/null || true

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

# Profile archive export directory (shared by export/import batch actions).
# Auto-derived from the detected Windows mount; override by exporting
# HERMES_PROFILE_DIR before running this script (different drive letter
# or custom layout).
REMOTE_PROFILE_EXPORT_DIR="${HERMES_PROFILE_DIR:-${LOCAL_WIN_BAK_DIR}/profiles}"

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
    # With gateway.multiplex_profiles enabled, only the default-profile
    # gateway runs and serves every profile.
    out=$(_hermes -p default gateway status 2>/dev/null) || true
    if echo "$out" | grep -q "active (running)"; then
        return 0
    fi
    return 1
}

# Return the active Hermes profile name (default if none set).
_get_active_profile() {
    _ssh "cat ~/.hermes/active_profile 2>/dev/null || echo default" 2>/dev/null
}

# Echo the WebUI URL (e.g. http://127.0.0.1:7860) if the Hermes dashboard is
# running on the remote host; returns 1 otherwise. Tries the dashboard log
# first (most reliable — hermes itself prints the bound URL at startup), then
# falls back to ss to discover the listening port, then to a process-only check.
_get_webui_url() {
    # Process must be running — never trust stale log files. The dashboard
    # re-execs as either "hermes dashboard" or "hermes serve" depending on
    # whether a named profile launched it, so check for both.
    if ! _ssh "pgrep -af '[h]ermes_cli.main.*(serve|dashboard)' >/dev/null 2>&1"; then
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

    # Try 2: parse port from HERMES_BACKEND_READY port=XXXX
    local port
    port=$(_ssh "grep -oE 'HERMES_BACKEND_READY port=[0-9]+' '${log_file}' 2>/dev/null | head -n1 | sed 's/.*port=//'" 2>/dev/null) || true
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

    local active_profile
    active_profile=$(_get_active_profile)

    echo ""
    echo -e "\033[36m========================================\033[0m"
    echo -e "\033[36m  Hermes Remote Manager (127.0.0.1) \033[0m"
    echo -e "  Profile: \033[33m${active_profile}\033[0m"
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
    echo -e "  \033[33m[9]  Update Hermes          - main branch (git pull)\033[0m"
    echo -e "  \033[33m[10] Update Hermes (stable) - latest release tag\033[0m"
    echo -e "  \033[33m[11] Check Version          - hermes version\033[0m"
    echo ""
    echo -e "  \033[35m[12] Install Hermes         - curl install script\033[0m"
    echo -e "  \033[35m[13] Hermes Setup           - hermes setup + gateway install\033[0m"
    echo ""
    echo -e "  \033[36m[14] Start WebUI            - hermes dashboard (background)\033[0m"
    echo -e "  \033[36m[15] Stop WebUI             - hermes dashboard --stop\033[0m"
    echo ""
    echo -e "  \033[35m[16] Cleanup Sessions       - delete all sessions\033[0m"
    echo ""
    echo -e "  \033[35m[17] Profile Management     - multi-agent profiles\033[0m"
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
    echo -e "\n\033[32m[Action] Starting Hermes gateway (default profile, multiplex)...\033[0m"
    _hermes -p default gateway start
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
    echo -e "\n\033[31m[Action] Stopping Hermes gateway (default profile, multiplex)...\033[0m"
    _hermes -p default gateway stop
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
    echo -e "\n\033[33m[Action] Restarting Hermes gateway (default profile, multiplex)...\033[0m"
    # `hermes gateway restart` waits for the graceful restart to complete and
    # can hang the menu. Use stop + start instead; both return immediately
    # when systemd manages the service.
    _hermes -p default gateway stop
    _hermes -p default gateway start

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

action_status() {
    echo -e "\n\033[36m[Action] Hermes status...\033[0m"
    _hermes status
    echo ""
    echo -e "\033[36m[Action] Gateway status (default profile, multiplex)...\033[0m"
    _hermes -p default gateway status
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

# Steps 2-3 shared by action_update / action_update_stable:
# update venv dependencies, then refresh lazy backends.
_update_venv_and_backends() {
    local HERMES_DIR="/home/yg/.hermes/hermes-agent"
    local VENV_PYTHON="${HERMES_DIR}/venv/bin/python3"

    # Update venv dependencies
    # UV_INDEX_URL 覆盖为 PyPI 官方源: 阿里镜像 simple API 缺 upload-time
    # 字段, pyproject 的 exclude-newer="14 days" 会把无日期包全部过滤,
    # 导致 "no version of cryptography==X" 之类的假解析失败 (2026-08-04).
    echo -e "\033[90m  → updating venv...\033[0m"
    _ssh "rm -f '${HERMES_DIR}/venv/.lock'" 2>/dev/null
    _ssh "export PATH=\"/home/yg/.local/bin:/usr/bin:/bin\" && cd '${HERMES_DIR}' && export ELECTRON_SKIP_BINARY_DOWNLOAD=1 && export VIRTUAL_ENV='${HERMES_DIR}/venv' && export UV_INDEX_URL='https://pypi.org/simple/' && uv pip install -e .[all] 2>&1" || {
        echo -e "\n\033[31m[FAILED] venv update failed.\033[0m"
        return 1
    }

    # Refresh lazy backends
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
                env={**__import__('os').environ, 'VIRTUAL_ENV': venv, 'PATH': '/home/yg/.local/bin:/usr/bin:/bin', 'UV_INDEX_URL': 'https://pypi.org/simple/'},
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
}

action_update() {
    echo -e "\n\033[33m[Action] Updating Hermes (main branch)...\033[0m"
    local HERMES_DIR="/home/yg/.hermes/hermes-agent"

    # Step 1: git pull (combined fetch+merge, faster than hermes update's
    # separate fetch negotiation).  Use tee to show real-time progress
    # while still capturing output for the "Already up to date" check.
    # NOTE: pipeline exit code comes from tee, so propagate git's own code
    # via PIPESTATUS — a dirty tree or non-ff merge must abort, not be
    # silently swallowed (2026-08-04: a local patch blocked pull for weeks).
    #
    # A previous "latest stable" update leaves the repo on a detached HEAD
    # (checked-out tag), where git pull refuses to run — switch back to main.
    local cur_branch
    cur_branch=$(_ssh "cd '${HERMES_DIR}' && git rev-parse --abbrev-ref HEAD" 2>/dev/null) || true
    if [[ "$cur_branch" == "HEAD" ]]; then
        echo -e "\033[90m  → detached HEAD (stable tag); switching back to main...\033[0m"
        if ! _ssh "cd '${HERMES_DIR}' && git checkout main"; then
            echo -e "\n\033[31m[FAILED] git checkout main failed (本地有未提交修改?).\033[0m"
            return 1
        fi
    fi

    echo -e "\033[90m  → git pull...\033[0m"
    local pull_tmp
    pull_tmp=$(_ssh "mktemp /tmp/hermes-pull.XXXXXX") || true
    if ! _ssh "cd '${HERMES_DIR}' && git pull --ff-only --progress 2>&1 | tee '${pull_tmp}'; exit \${PIPESTATUS[0]}"; then
        echo -e "\n\033[31m[FAILED] git pull failed (see output above).\033[0m"
        echo -e "\033[90m  常见原因: 本地有未提交修改挡住 merge。处理:\033[0m"
        echo -e "\033[90m    ssh yg@127.0.0.1 'cd ${HERMES_DIR} && git stash && git pull --ff-only'\033[0m"
        _ssh "rm -f '${pull_tmp}'" 2>/dev/null
        return 1
    fi
    local pull_out
    pull_out=$(_ssh "cat '${pull_tmp}' 2>/dev/null") || true
    _ssh "rm -f '${pull_tmp}'" 2>/dev/null

    if echo "$pull_out" | grep -q "Already up to date"; then
        echo -e "\033[90m  (already up to date)\033[0m"
    fi

    # Step 2-3: venv + lazy backends
    _update_venv_and_backends || return 1

    echo -e "\n\033[32m[SUCCESS] Hermes updated.\033[0m"
    echo -e "\033[90m  → Run [3] Restart Gateway to load the new version\033[0m"
}

action_update_stable() {
    echo -e "\n\033[33m[Action] Updating Hermes to latest stable release...\033[0m"
    local HERMES_DIR="/home/yg/.hermes/hermes-agent"

    # Step 1: fetch tags and check out the latest release tag (detached HEAD).
    echo -e "\033[90m  → fetching tags...\033[0m"
    if ! _ssh "cd '${HERMES_DIR}' && git fetch --tags --prune origin"; then
        echo -e "\n\033[31m[FAILED] git fetch --tags failed.\033[0m"
        return 1
    fi

    local latest_tag
    latest_tag=$(_ssh "cd '${HERMES_DIR}' && git tag --sort=-v:refname | head -n1" 2>/dev/null) || true
    if [[ -z "$latest_tag" ]]; then
        echo -e "\n\033[31m[FAILED] No release tags found in ${HERMES_DIR}.\033[0m"
        return 1
    fi

    local cur_ref
    cur_ref=$(_ssh "cd '${HERMES_DIR}' && git describe --tags --exact-match HEAD 2>/dev/null" 2>/dev/null) || true
    if [[ "$cur_ref" == "$latest_tag" ]]; then
        echo -e "\033[90m  (already on latest stable: ${latest_tag})\033[0m"
    else
        echo -e "\033[90m  → checking out ${latest_tag}...\033[0m"
        if ! _ssh "cd '${HERMES_DIR}' && git checkout --detach '${latest_tag}'"; then
            echo -e "\n\033[31m[FAILED] git checkout ${latest_tag} failed (本地有未提交修改?).\033[0m"
            echo -e "\033[90m  处理: ssh yg@127.0.0.1 'cd ${HERMES_DIR} && git stash && git checkout --detach ${latest_tag}'\033[0m"
            return 1
        fi
    fi

    # Step 2-3: venv + lazy backends
    _update_venv_and_backends || return 1

    echo -e "\n\033[32m[SUCCESS] Hermes updated to latest stable: ${latest_tag}.\033[0m"
    echo -e "\033[90m  → Run [3] Restart Gateway to load the new version\033[0m"
    echo -e "\033[90m  → Use [9] Update Hermes to return to the main branch\033[0m"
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
    echo -e "\n\033[36m[Action] Starting Hermes webui (hermes dashboard)...\033[0m"
    local log_dir="/tmp/hermes-webui"
    local log_file="${log_dir}/serve.log"
    # Kill existing dashboard / headless backend instances, then launch the
    # full web UI in background. Use --skip-build to avoid npm build
    # dependency — serve the existing dist.
    _ssh "mkdir -p '${log_dir}' && \
          pkill -f '[h]ermes_cli.main.*serve' >/dev/null 2>&1; \
          pkill -f '[h]ermes_cli.main.*dashboard' >/dev/null 2>&1; \
          sleep 1; \
          nohup '${REMOTE_HERMES_BIN}' dashboard --skip-build --no-open > '${log_file}' 2>&1 & disown" 2>/dev/null || true

    # Wait up to 10s for the process to start and port to be listening
    local attempts=0
    local ok=false
    while [[ $attempts -lt 10 ]]; do
        sleep 1
        attempts=$((attempts + 1))
        if _ssh "ss -ltnp 2>/dev/null | grep -E 'hermes' | grep -q ':9119'" 2>/dev/null; then
            ok=true
            break
        fi
        # Also check the log for the ready message
        if _ssh "grep -q 'HERMES_BACKEND_READY' '${log_file}'" 2>/dev/null; then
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
            echo -e "\033[33m[WARN] 'hermes dashboard' may not be running. Last log lines:\033[0m"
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
        if ! _ssh "pgrep -af '[h]ermes_cli.main.*(serve|dashboard)' >/dev/null 2>&1"; then
            echo -e "\n\033[32m[SUCCESS] Webui process is down.\033[0m"
            return
        fi
    done
    # Fallback: dashboard --stop didn't work, use pkill directly
    echo -e "\n\033[33m[INFO] 'hermes dashboard --stop' did not stop the web UI. Falling back to pkill...\033[0m"
    _ssh "pkill -f '[h]ermes_cli.main.*serve' >/dev/null 2>&1; pkill -f '[h]ermes_cli.main.*dashboard' >/dev/null 2>&1" || true
    sleep 1
    if ! _ssh "pgrep -af '[h]ermes_cli.main.*(serve|dashboard)' >/dev/null 2>&1"; then
        echo -e "\n\033[32m[SUCCESS] Webui process is down (forced).\033[0m"
    else
        echo -e "\n\033[31m[FAIL] Unable to stop the web UI. Check remote manually.\033[0m"
        echo -e "       Run on remote:  pkill -f 'hermes_cli.main.*serve'"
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
# Profile (Multi-Agent) Actions
# ------------------------------------------------------------------

# Parse `hermes profile list` into PROFILE_NAMES array and PROFILE_ACTIVE name.
# PROFILE_ACTIVE is the profile marked with the ◆ character in the CLI output.
_parse_profiles() {
    PROFILE_NAMES=()
    PROFILE_ACTIVE=""
    local raw line name
    raw=$(_hermes profile list 2>/dev/null) || true
    [[ -z "$raw" ]] && return

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        [[ "$line" =~ ^[[:space:]]*Profile[[:space:]]+Model[[:space:]]+Gateway ]] && continue
        [[ "$line" =~ ^[[:space:]]*─ ]] && continue

        name=$(echo "$line" | sed 's/^[[:space:]]*[◆ ]*[[:space:]]*//' | awk '{print $1}')
        [[ -z "$name" ]] && continue

        PROFILE_NAMES+=("$name")
        if [[ "$line" =~ ◆ ]]; then
            PROFILE_ACTIVE="$name"
        fi
    done <<< "$raw"
}

# Print numbered profile list from a name-reference array. Highlight active profile with ◆.
# Usage: _print_profile_menu names_array_name
_print_profile_menu() {
    local -n _names="$1"
    local i=1 name
    for name in "${_names[@]}"; do
        if [[ "$name" == "$PROFILE_ACTIVE" ]]; then
            echo -e "  \033[33m[$i] ◆ ${name} (active)\033[0m"
        else
            echo -e "  \033[36m[$i] ${name}\033[0m"
        fi
        i=$((i + 1))
    done
}

action_profile_list() {
    echo -e "\n\033[36m[Action] Listing Hermes profiles...\033[0m"
    _hermes profile list
}

action_profile_use() {
    local target="${1:-}"

    if [[ -n "$target" ]]; then
        echo -e "\n\033[36m[Switching] → ${target}\033[0m"
        _hermes profile use "${target}"
        return
    fi

    echo -e "\n\033[36m[Action] Switching Hermes profile...\033[0m"

    _parse_profiles
    if [[ ${#PROFILE_NAMES[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No profiles found.\033[0m"
        return
    fi

    echo ""
    _print_profile_menu PROFILE_NAMES
    echo -e "  \033[90m[0] Cancel\033[0m"
    echo ""

    read -rp "Select profile to activate: " choice
    if [[ -z "$choice" || "$choice" == "0" ]]; then
        return
    fi

    local idx=$((choice - 1))
    if [[ $idx -lt 0 || $idx -ge ${#PROFILE_NAMES[@]} ]]; then
        echo -e "\033[31m  Invalid selection.\033[0m"
        return
    fi

    target="${PROFILE_NAMES[$idx]}"
    echo -e "\n\033[36m[Switching] → ${target}\033[0m"
    _hermes profile use "${target}"
}

action_profile_create() {
    if [[ $# -gt 0 ]]; then
        _hermes profile create "$@"
        return
    fi

    echo -e "\n\033[36m[Action] Create a new Hermes profile...\033[0m"
    read -rp "Profile name (lowercase, alphanumeric): " name
    if [[ -z "$name" ]]; then
        echo -e "\033[31m[ERROR] Profile name is required.\033[0m"
        return
    fi

    local clone_flag=""
    read -rp "Clone config/env/skills from active profile? [y/N]: " clone
    if [[ "$clone" =~ ^[Yy]$ ]]; then
        clone_flag="--clone"
    fi

    local description=""
    read -rp "Description (optional): " description

    local args=("${name}")
    [[ -n "$clone_flag" ]] && args+=("$clone_flag")
    [[ -n "$description" ]] && args+=("--description" "$description")

    _hermes profile create "${args[@]}"
}

action_profile_delete() {
    local target="${1:-}"

    if [[ -n "$target" ]]; then
        echo -e "\n\033[31m[Deleting] ${target}...\033[0m"
        _hermes profile delete --yes "${target}"
        return
    fi

    echo -e "\n\033[31m[Action] Delete a Hermes profile...\033[0m"

    _parse_profiles

    # default profile cannot be deleted
    local names=()
    local name
    for name in "${PROFILE_NAMES[@]}"; do
        [[ "$name" == "default" ]] && continue
        names+=("$name")
    done
    if [[ ${#names[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No deletable named profiles found.\033[0m"
        return
    fi

    echo ""
    _print_profile_menu names
    echo -e "  \033[90m[0] Cancel\033[0m"
    echo ""

    read -rp "Select profile to delete: " choice
    if [[ -z "$choice" || "$choice" == "0" ]]; then
        return
    fi

    local idx=$((choice - 1))
    if [[ $idx -lt 0 || $idx -ge ${#names[@]} ]]; then
        echo -e "\033[31m  Invalid selection.\033[0m"
        return
    fi

    target="${names[$idx]}"
    echo ""
    read -rp "Delete profile '${target}'? This cannot be undone. [y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo -e "\033[90m[CANCELLED] Profile not deleted.\033[0m"
        return
    fi

    echo -e "\n\033[31m[Deleting] ${target}...\033[0m"
    _hermes profile delete --yes "${target}"
}

action_profile_export() {
    local target="${1:-}"

    if [[ -n "$target" ]]; then
        local output="/tmp/${target}.tar.gz"
        echo -e "\n\033[36m[Exporting] ${target} → ${output} (remote)\033[0m"
        _hermes profile export -o "${output}" "${target}"
        return
    fi

    echo -e "\n\033[36m[Action] Export a Hermes profile...\033[0m"

    _parse_profiles
    if [[ ${#PROFILE_NAMES[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No profiles found.\033[0m"
        return
    fi

    echo ""
    _print_profile_menu PROFILE_NAMES
    echo -e "  \033[90m[0] Cancel\033[0m"
    echo ""

    read -rp "Select profile to export: " choice
    if [[ -z "$choice" || "$choice" == "0" ]]; then
        return
    fi

    local idx=$((choice - 1))
    if [[ $idx -lt 0 || $idx -ge ${#PROFILE_NAMES[@]} ]]; then
        echo -e "\033[31m  Invalid selection.\033[0m"
        return
    fi

    target="${PROFILE_NAMES[$idx]}"
    local output="/tmp/${target}.tar.gz"
    echo -e "\n\033[36m[Exporting] ${target} → ${output} (remote)\033[0m"
    _hermes profile export -o "${output}" "${target}"
}

action_profile_export_batch() {
    echo -e "\n\033[36m[Action] Batch export all Hermes profiles...\033[0m"

    _parse_profiles
    if [[ ${#PROFILE_NAMES[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No profiles found.\033[0m"
        return
    fi

    echo ""
    echo -e "\033[36mThe following ${#PROFILE_NAMES[@]} profile(s) will be exported to ${REMOTE_PROFILE_EXPORT_DIR}:\033[0m"
    _print_profile_menu PROFILE_NAMES
    echo ""

    read -rp "Export all profiles? [y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo -e "\033[90m[CANCELLED] No profiles exported.\033[0m"
        return
    fi

    # Ensure target directory exists on the remote WSL host
    _ssh "mkdir -p '${REMOTE_PROFILE_EXPORT_DIR}'"

    local target output exported=0 failed=0
    for target in "${PROFILE_NAMES[@]}"; do
        output="${REMOTE_PROFILE_EXPORT_DIR}/${target}.tar.gz"
        echo -e "\033[36m  → Exporting ${target} → ${output} (remote)\033[0m"
        if _hermes profile export -o "${output}" "${target}"; then
            exported=$((exported + 1))
        else
            echo -e "\033[31m  [FAIL] ${target}\033[0m"
            failed=$((failed + 1))
        fi
    done

    echo ""
    echo -e "\033[32m[SUCCESS] Exported: ${exported}, Failed: ${failed}\033[0m"
    echo -e "\033[90m  → Location: ${REMOTE_PROFILE_EXPORT_DIR}\033[0m"
}

action_profile_import() {
    local local_archive="${1:-}"

    if [[ -n "$local_archive" ]]; then
        if [[ ! -f "$local_archive" ]]; then
            echo -e "\033[31m[ERROR] File not found: ${local_archive}\033[0m"
            return
        fi

        local name
        name=$(basename "$local_archive" .tar.gz)
        read -rp "Profile name [${name}]: " chosen_name
        chosen_name=${chosen_name:-$name}

        local remote_archive="/tmp/${chosen_name}.tar.gz"
        echo -e "\033[36m[Step 1/2] Copying archive to remote...\033[0m"
        scp -q "$local_archive" "${REMOTE_HOST}:${remote_archive}"

        echo -e "\033[36m[Step 2/2] Importing profile...\033[0m"
        _hermes profile import --name "${chosen_name}" "${remote_archive}"
        return
    fi

    echo -e "\n\033[36m[Action] Import a Hermes profile archive...\033[0m"
    read -rp "Path to local .tar.gz archive: " local_archive
    if [[ ! -f "$local_archive" ]]; then
        echo -e "\033[31m[ERROR] File not found: ${local_archive}\033[0m"
        return
    fi

    local name
    name=$(basename "$local_archive" .tar.gz)
    read -rp "Profile name [${name}]: " chosen_name
    chosen_name=${chosen_name:-$name}

    local remote_archive="/tmp/${chosen_name}.tar.gz"
    echo -e "\033[36m[Step 1/2] Copying archive to remote...\033[0m"
    scp -q "$local_archive" "${REMOTE_HOST}:${remote_archive}"

    echo -e "\033[36m[Step 2/2] Importing profile...\033[0m"
    _hermes profile import --name "${chosen_name}" "${remote_archive}"
}

action_profile_import_batch() {
    echo -e "\n\033[36m[Action] Batch import Hermes profile archives...\033[0m"
    local local_default_dir="${REMOTE_PROFILE_EXPORT_DIR}"
    read -rp "Path to local directory containing .tar.gz archives [${local_default_dir}]: " local_dir
    local_dir="${local_dir:-${local_default_dir}}"
    if [[ ! -d "$local_dir" ]]; then
        echo -e "\033[31m[ERROR] Directory not found: ${local_dir}\033[0m"
        return
    fi

    local archives=()
    local archive
    while IFS= read -r -d '' archive; do
        archives+=("$archive")
    done < <(find "$local_dir" -maxdepth 1 -type f -name '*.tar.gz' -print0 2>/dev/null | sort -z)

    if [[ ${#archives[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No .tar.gz archives found in ${local_dir}.\033[0m"
        return
    fi

    echo ""
    echo -e "\033[36mFound ${#archives[@]} archive(s):\033[0m"
    for archive in "${archives[@]}"; do
        echo "  - $(basename "$archive")"
    done
    echo ""

    echo ""
    echo -e "\033[33mExisting profiles with matching names will be deleted and recreated.\033[0m"
    echo -e "\033[33mThe built-in 'default' profile cannot be imported and will be skipped.\033[0m"
    echo ""
    read -rp "Import all archives? [y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo -e "\033[90m[CANCELLED] No profiles imported.\033[0m"
        return
    fi

    # Refresh local profile list so we can overwrite existing named profiles.
    _parse_profiles
    local was_active_profile="${PROFILE_ACTIVE}"

    local name remote_archive imported=0 skipped=0 failed=0
    local exists=0
    for archive in "${archives[@]}"; do
        name=$(basename "$archive" .tar.gz)
        remote_archive="/tmp/${name}.tar.gz"

        # The built-in default profile is the Hermes root directory; it cannot
        # be imported as a profile name. Skip it to avoid a guaranteed failure.
        if [[ "$name" == "default" ]]; then
            echo -e "\033[33m  [SKIP] ${name} — built-in root profile cannot be overwritten via import\033[0m"
            skipped=$((skipped + 1))
            continue
        fi

        # Overwrite existing named profiles by deleting them first. The CLI
        # `profile import` rejects importing into an existing profile.
        exists=0
        for existing in "${PROFILE_NAMES[@]}"; do
            if [[ "$existing" == "$name" ]]; then
                exists=1
                break
            fi
        done

        if [[ $exists -eq 1 ]]; then
            echo -e "\033[33m  → Existing profile '${name}' found; deleting before import...\033[0m"
            if ! _hermes profile delete --yes "${name}"; then
                echo -e "\033[31m  [FAIL] ${name} — could not delete existing profile\033[0m"
                failed=$((failed + 1))
                continue
            fi
        fi

        echo -e "\033[36m  → Importing ${name}...\033[0m"
        if scp -q "$archive" "${REMOTE_HOST}:${remote_archive}" && \
           _hermes profile import --name "${name}" "${remote_archive}"; then
            echo -e "\033[32m  [OK] ${name}\033[0m"
            imported=$((imported + 1))
            # If we overwrote the active profile, re-activate it so the
            # active_profile marker does not point to a deleted directory.
            if [[ "$name" == "$was_active_profile" ]]; then
                _hermes profile use "$name" >/dev/null 2>&1 || true
            fi
        else
            echo -e "\033[31m  [FAIL] ${name}\033[0m"
            failed=$((failed + 1))
        fi

        # Clean up the remote temp archive regardless of success/failure.
        _ssh "rm -f '${remote_archive}'" >/dev/null 2>&1 || true
    done

    echo ""
    if [[ $failed -eq 0 ]]; then
        echo -e "\033[32m[SUCCESS] Imported: ${imported}, Skipped: ${skipped}, Failed: ${failed}\033[0m"
    else
        echo -e "\033[33m[DONE] Imported: ${imported}, Skipped: ${skipped}, Failed: ${failed}\033[0m"
    fi
}

action_profile_rename() {
    if [[ $# -ge 2 ]]; then
        _hermes profile rename "$1" "$2"
        return
    fi

    echo -e "\n\033[36m[Action] Rename a Hermes profile...\033[0m"

    _parse_profiles

    # default profile cannot be renamed
    local names=()
    local name
    for name in "${PROFILE_NAMES[@]}"; do
        [[ "$name" == "default" ]] && continue
        names+=("$name")
    done
    if [[ ${#names[@]} -eq 0 ]]; then
        echo -e "\033[33m[WARN] No named profiles found.\033[0m"
        return
    fi

    echo ""
    _print_profile_menu names
    echo -e "  \033[90m[0] Cancel\033[0m"
    echo ""

    read -rp "Select profile to rename: " choice
    if [[ -z "$choice" || "$choice" == "0" ]]; then
        return
    fi

    local idx=$((choice - 1))
    if [[ $idx -lt 0 || $idx -ge ${#names[@]} ]]; then
        echo -e "\033[31m  Invalid selection.\033[0m"
        return
    fi

    local old_name="${names[$idx]}"
    read -rp "New profile name: " new_name
    if [[ -z "$new_name" ]]; then
        echo -e "\033[31m[ERROR] New name is required.\033[0m"
        return
    fi

    _hermes profile rename "${old_name}" "${new_name}"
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
# Profile Sub-Menu
# ------------------------------------------------------------------
show_profile_submenu() {
    while true; do
        clear
        echo ""
        echo -e "\033[35m========================================\033[0m"
        echo -e "\033[35m  Profile Management (Multi-Agent)\033[0m"
        echo -e "\033[35m========================================\033[0m"
        echo ""
        echo -e "  \033[36m[1] List Profiles        - hermes profile list\033[0m"
        echo -e "  \033[36m[2] Switch Profile       - hermes profile use\033[0m"
        echo ""
        echo -e "  \033[33m[3] Create Profile       - hermes profile create\033[0m"
        echo -e "  \033[33m[4] Delete Profile       - hermes profile delete\033[0m"
        echo -e "  \033[33m[5] Rename Profile       - hermes profile rename\033[0m"
        echo ""
        echo -e "  \033[32m[6] Export Profile       - hermes profile export\033[0m"
        echo -e "  \033[32m[7] Import Profile       - hermes profile import\033[0m"
        echo -e "  \033[32m[8] Export Profile Batch - export multiple profiles\033[0m"
        echo -e "  \033[32m[9] Import Profile Batch - import all .tar.gz in a directory\033[0m"
        echo ""
        echo -e "  \033[90m[0] Back to Main Menu\033[0m"
        echo ""

        read -rp "Select an option (0-9): " choice

        case "$choice" in
            1) action_profile_list ;;
            2) action_profile_use ;;
            3) action_profile_create ;;
            4) action_profile_delete ;;
            5) action_profile_rename ;;
            6) action_profile_export ;;
            7) action_profile_import ;;
            8) action_profile_export_batch ;;
            9) action_profile_import_batch ;;
            0) return ;;
            *)
                echo -e "\n\033[31mInvalid option. Please choose 0-9.\033[0m"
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

        read -rp "Select an option (0-17): " choice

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
            10) action_update_stable ;;
            11) action_version ;;
            12) action_install ;;
            13) show_setup_submenu ;;
            14) action_start_webui ;;
            15) action_stop_webui ;;
            16) action_cleanup_sessions ;;
            17) show_profile_submenu ;;
            0)
                echo -e "\n\033[36mGoodbye"!'!'"\033[0m"
                exit 0
                ;;
            *)
                echo -e "\n\033[31mInvalid option. Please choose 0-17.\033[0m"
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
    shift
    case "$cmd" in
        start)     action_start "$@" ;;
        stop)      action_stop "$@" ;;
        restart)   action_restart "$@" ;;
        status)    action_status "$@" ;;
        doctor)    action_doctor "$@" ;;
        backup)    action_backup "$@" ;;
        restore)   action_restore "$@" ;;
        delete)    action_delete_backup "$@" ;;
        update)    action_update "$@" ;;
        update-stable) action_update_stable "$@" ;;
        version)   action_version "$@" ;;
        install)   action_install "$@" ;;
        setup)     action_setup "$@" ;;
        gateway-install) action_gateway_install "$@" ;;
        start-webui) action_start_webui "$@" ;;
        stop-webui)  action_stop_webui "$@" ;;
        cleanup-sessions) action_cleanup_sessions "$@" ;;
        profile-list) action_profile_list "$@" ;;
        profile-use) action_profile_use "$@" ;;
        profile-create) action_profile_create "$@" ;;
        profile-delete) action_profile_delete "$@" ;;
        profile-rename) action_profile_rename "$@" ;;
        profile-export) action_profile_export "$@" ;;
        profile-export-batch) action_profile_export_batch "$@" ;;
        profile-import) action_profile_import "$@" ;;
        profile-import-batch) action_profile_import_batch "$@" ;;
        *)
            echo -e "\033[31mUnknown command: $cmd\033[0m"
            echo -e "\033[90mValid commands: start, stop, restart, status, doctor, backup, restore, delete, update, update-stable, version, install, setup, gateway-install, start-webui, stop-webui, cleanup-sessions, profile-list, profile-use, profile-create, profile-delete, profile-rename, profile-export, profile-export-batch, profile-import, profile-import-batch\033[0m"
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
    run_oneshot "$@"
else
    show_interactive_menu
fi
