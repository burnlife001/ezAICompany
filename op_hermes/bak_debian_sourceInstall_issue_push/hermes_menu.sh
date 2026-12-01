#!/bin/bash
# =============================================================================
# Hermes Agent 管理菜单
# =============================================================================
set -e

HERMES_ROOT="/data/__work/__github/hermes-agent"
VENV_BIN="$HERMES_ROOT/.venv/bin"
WEB_DIST="$HERMES_ROOT/hermes_cli/web_dist"
WEB_PORT=9119
WEB_HOST="127.0.0.1"
PID_FILE="$HERMES_ROOT/.webui.pid"
LOG_FILE="$HERMES_ROOT/.webui.log"
SYNC_UPSTREAM_DIRECT_SCRIPT="$(dirname "$0")/sync-upstream-direct.sh"
SYNC_STABLE_DIRECT_SCRIPT="$(dirname "$0")/sync-stable-direct.sh"
SYNC_UPSTREAM_REBASE_SCRIPT="$(dirname "$0")/sync-upstream.sh"
SYNC_STABLE_REBASE_SCRIPT="$(dirname "$0")/sync-stable.sh"
PUSH_SCRIPT="$(dirname "$0")/push-to-remote.sh"

# 颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

banner() {
    clear
    echo -e "${CYAN}========================================${NC}"
    echo -e "${CYAN}     Hermes Agent 管理菜单${NC}"
    echo -e "${CYAN}========================================${NC}"
    echo ""
}

activate_venv() {
    if [ ! -f "$VENV_BIN/activate" ]; then
        echo -e "${YELLOW}>>> 创建虚拟环境: $HERMES_ROOT/.venv${NC}"
        python3 -m venv "$HERMES_ROOT/.venv"
    fi
    source "$VENV_BIN/activate"
}

is_webui_running() {
    if [ -f "$PID_FILE" ]; then
        local pid=$(cat "$PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
        rm -f "$PID_FILE"
    fi
    return 1
}

get_webui_status() {
    if is_webui_running; then
        local pid=$(cat "$PID_FILE")
        echo -e "${GREEN}运行中 (PID: $pid)${NC}"
        echo -e "  地址: ${BLUE}http://$WEB_HOST:$WEB_PORT${NC}"
    else
        echo -e "${YELLOW}未运行${NC}"
    fi
}

build_web_ui() {
    echo -e "${YELLOW}>>> 正在构建 Web UI...${NC}"
    if [ ! -f "$HERMES_ROOT/web/package.json" ]; then
        echo -e "${RED}错误: web 目录不存在${NC}"
        return 1
    fi
    pushd "$HERMES_ROOT/web" >/dev/null || { echo -e "${RED}错误: 无法进入 $HERMES_ROOT/web${NC}"; return 1; }
    if command -v npm &>/dev/null; then
        npm install 2>&1 | tail -5
        npm run build
        if [ -d "dist" ]; then
            cp -r dist "$WEB_DIST"
            echo -e "${GREEN}Web UI 构建成功 → $WEB_DIST${NC}"
        else
            echo -e "${RED}错误: dist 目录未生成${NC}"
            popd >/dev/null || true
            return 1
        fi
    else
        echo -e "${RED}错误: npm 未安装${NC}"
        popd >/dev/null || true
        return 1
    fi
    popd >/dev/null || true
}

start_web_ui() {
    if is_webui_running; then
        echo -e "${YELLOW}Web UI 已在运行${NC}"
        return 0
    fi

    # 检查 web_dist 是否存在
    if [ ! -d "$WEB_DIST" ]; then
        echo -e "${YELLOW}Web UI 未构建，是否现在构建?${NC}"
        read -p "构建 Web UI? [Y/n]: " -n 1 -r && echo
        if [[ ! $REPLY =~ ^[Nn]$ ]]; then
            build_web_ui || return 1
        else
            return 1
        fi
    fi

    echo -e "${YELLOW}>>> 启动 Web UI...${NC}"
    activate_venv

    hermes dashboard --port "$WEB_PORT" --host "$WEB_HOST" --no-open \
        > "$LOG_FILE" 2>&1 &
    local pid=$!
    echo "$pid" > "$PID_FILE"
    sleep 2

    if kill -0 "$pid" 2>/dev/null; then
        echo -e "${GREEN}Web UI 已启动 (PID: $pid)${NC}"
        echo -e "  地址: ${BLUE}http://$WEB_HOST:$WEB_PORT${NC}"
        echo -e "  日志: $LOG_FILE"
    else
        echo -e "${RED}启动失败，查看日志: $LOG_FILE${NC}"
        cat "$LOG_FILE"
        rm -f "$PID_FILE"
        return 1
    fi
}

stop_web_ui() {
    if ! is_webui_running; then
        echo -e "${YELLOW}Web UI 未运行${NC}"
        return 0
    fi

    local pid=$(cat "$PID_FILE")
    echo -e "${YELLOW}>>> 停止 Web UI (PID: $pid)...${NC}"
    kill "$pid" 2>/dev/null || true
    sleep 1

    if kill -0 "$pid" 2>/dev/null; then
        echo -e "${YELLOW}强制终止...${NC}"
        kill -9 "$pid" 2>/dev/null || true
    fi
    rm -f "$PID_FILE"
    echo -e "${GREEN}Web UI 已停止${NC}"
}

restart_web_ui() {
    echo -e "${YELLOW}>>> 重启 Web UI...${NC}"
    stop_web_ui
    sleep 1
    start_web_ui
}

reinstall() {
    echo -e "${YELLOW}>>> 重新安装依赖...${NC}"

    # 停止 Web UI
    if is_webui_running; then
        echo -e "${YELLOW}停止 Web UI...${NC}"
        stop_web_ui
    fi

    # 停止 hermes-gateway 服务
    echo -e "${YELLOW}停止 hermes-gateway 服务...${NC}"
    sudo systemctl stop hermes-gateway 2>/dev/null || systemctl --user stop hermes-gateway 2>/dev/null || true

    cd "$HERMES_ROOT" || { echo -e "${RED}错误: 无法进入 $HERMES_ROOT${NC}"; return 1; }
    if [ ! -f "pyproject.toml" ] && [ ! -f "setup.py" ]; then
        echo -e "${RED}错误: $HERMES_ROOT 缺少 pyproject.toml/setup.py，无法安装${NC}"
        return 1
    fi

    # 重新安装
    echo -e "${CYAN}pip install -e . ...${NC}"
    activate_venv
    pip install -e .

    # 启动 hermes-gateway 服务
    echo -e "${YELLOW}启动 hermes-gateway 服务...${NC}"
    sudo systemctl start hermes-gateway 2>/dev/null || systemctl --user start hermes-gateway 2>/dev/null || true

    echo -e "${GREEN}安装完成${NC}"
    echo -e "当前版本:"
    hermes version
}

sync_upstream_direct() {
    echo -e "${YELLOW}>>> 同步上游仓库 (最新，直接reset)...${NC}"
    if [ ! -x "$SYNC_UPSTREAM_DIRECT_SCRIPT" ]; then
        echo -e "${RED}错误: sync-upstream-direct.sh 未找到或不可执行${NC}"
        return 1
    fi
    bash "$SYNC_UPSTREAM_DIRECT_SCRIPT"
    echo ""
    reinstall
}

sync_stable_direct() {
    echo -e "${YELLOW}>>> 同步上游仓库 (稳定版，直接reset)...${NC}"
    if [ ! -x "$SYNC_STABLE_DIRECT_SCRIPT" ]; then
        echo -e "${RED}错误: sync-stable-direct.sh 未找到或不可执行${NC}"
        return 1
    fi
    bash "$SYNC_STABLE_DIRECT_SCRIPT"
    echo ""
    reinstall
}

sync_upstream_rebase() {
    echo -e "${YELLOW}>>> 同步上游仓库 (最新，rebase)...${NC}"
    if [ ! -x "$SYNC_UPSTREAM_REBASE_SCRIPT" ]; then
        echo -e "${RED}错误: sync-upstream.sh 未找到或不可执行${NC}"
        return 1
    fi
    bash "$SYNC_UPSTREAM_REBASE_SCRIPT"
    echo ""
    reinstall
}

sync_stable_rebase() {
    echo -e "${YELLOW}>>> 同步上游仓库 (稳定版，rebase)...${NC}"
    if [ ! -x "$SYNC_STABLE_REBASE_SCRIPT" ]; then
        echo -e "${RED}错误: sync-stable.sh 未找到或不可执行${NC}"
        return 1
    fi
    bash "$SYNC_STABLE_REBASE_SCRIPT"
    echo ""
    reinstall
}

push_to_remote() {
    echo -e "${YELLOW}>>> 推送到远程...${NC}"
    if [ ! -x "$PUSH_SCRIPT" ]; then
        echo -e "${RED}错误: push-to-remote.sh 未找到或不可执行${NC}"
        return 1
    fi
    bash "$PUSH_SCRIPT"
}

start_hermes() {
    echo -e "${YELLOW}>>> 启动 hermes-gateway 服务...${NC}"
    if systemctl is-active --user hermes-gateway &>/dev/null; then
        echo -e "${GREEN}hermes-gateway 已在运行${NC}"
        return 0
    fi
    sudo systemctl start hermes-gateway 2>/dev/null || systemctl --user start hermes-gateway 2>/dev/null
    sleep 1
    if systemctl is-active --user hermes-gateway &>/dev/null; then
        PID=$(systemctl show --user hermes-gateway -p MainPID --value 2>/dev/null)
        echo -e "${GREEN}hermes-gateway 已启动 (PID: $PID)${NC}"
    else
        echo -e "${RED}hermes-gateway 启动失败${NC}"
        return 1
    fi
}

stop_hermes() {
    echo -e "${YELLOW}>>> 停止 hermes-gateway 服务...${NC}"
    if ! systemctl is-active --user hermes-gateway &>/dev/null; then
        echo -e "${YELLOW}hermes-gateway 未运行${NC}"
        return 0
    fi
    sudo systemctl stop hermes-gateway 2>/dev/null || systemctl --user stop hermes-gateway 2>/dev/null
    sleep 1
    if systemctl is-active --user hermes-gateway &>/dev/null; then
        echo -e "${RED}hermes-gateway 停止失败${NC}"
        return 1
    else
        echo -e "${GREEN}hermes-gateway 已停止${NC}"
    fi
}

restart_hermes() {
    echo -e "${YELLOW}>>> 重启 hermes-gateway 服务...${NC}"
    hermes gateway restart
}

hermes_skills_list() {
    echo -e "${YELLOW}>>> 列出 hermes skills...${NC}"
    activate_venv 2>/dev/null || true
    hermes skills list
}

hermes_doctor() {
    echo -e "${YELLOW}>>> 运行 hermes doctor...${NC}"
    activate_venv 2>/dev/null || true
    hermes doctor
}

hermes_setup() {
    echo -e "${YELLOW}>>> 运行 hermes setup...${NC}"
    activate_venv 2>/dev/null || true
    hermes setup
}

hermes_status() {
    echo -e "${YELLOW}>>> 查看 hermes 状态...${NC}"
    activate_venv 2>/dev/null || true
    hermes status
}

show_status() {
    echo -e "${CYAN}========================================${NC}"
    echo -e "${CYAN}     Hermes Agent 状态${NC}"
    echo -e "${CYAN}========================================${NC}"
    echo ""
    echo -e "${BLUE}源码目录:${NC} $HERMES_ROOT"
    echo -e "${BLUE}虚拟环境:${NC} $VENV_BIN"
    echo -e "${BLUE}Web UI:${NC}   $WEB_DIST"
    echo ""
    echo -e "${BLUE}Web UI 状态:${NC}"
    get_webui_status
    echo ""

    echo -e "${BLUE}hermes-gateway 服务状态:${NC}"
    if systemctl is-active --user hermes-gateway &>/dev/null; then
        PID=$(systemctl show --user hermes-gateway -p MainPID --value 2>/dev/null)
        echo -e "  ${GREEN}运行中 (PID: $PID)${NC}"
    else
        echo -e "  ${YELLOW}未运行${NC}"
    fi
    echo ""
    echo -e "${BLUE}Git 状态:${NC}"
    activate_venv 2>/dev/null || true
    cd "$HERMES_ROOT" || { echo -e "${RED}错误: 无法进入 $HERMES_ROOT${NC}"; return 1; }
    if [ ! -d ".git" ]; then
        echo -e "${RED}错误: $HERMES_ROOT 不是 git 仓库${NC}"
        return 1
    fi
    git fetch --quiet 2>/dev/null
    LOCAL=$(git rev-parse HEAD 2>/dev/null)
    REMOTE=$(git rev-parse @{u} 2>/dev/null)
    if [ "$LOCAL" = "$REMOTE" ]; then
        echo -e "  ${GREEN}已是最新${NC}"
    else
        echo -e "  ${YELLOW}有可用更新${NC}"
        echo -e "  本地:   $LOCAL"
        echo -e "  远程:   $REMOTE"
    fi
    echo ""
    echo -e "${BLUE}版本信息:${NC}"
    hermes version 2>/dev/null || echo -e "  ${RED}无法获取版本${NC}"
}

web_ui_submenu() {
    while true; do
        banner
        echo -e "  ${CYAN}--- Web UI 管理 ---${NC}"
        echo ""
        echo -e "  ${CYAN}1)${NC} 启动 Web UI"
        echo -e "  ${CYAN}2)${NC} 停止 Web UI"
        echo -e "  ${CYAN}3)${NC} 重启 Web UI"
        echo -e "  ${CYAN}4)${NC} 构建 Web UI"
        echo ""
        echo -e "  ${RED}0)${NC} 返回主菜单"
        echo ""
        echo -n "请选择 [0-4]: "
        read choice

        case "$choice" in
            1) start_web_ui ;;
            2) stop_web_ui ;;
            3) restart_web_ui ;;
            4) build_web_ui ;;
            0) return ;;
            *)
                echo -e "${RED}无效选择: $choice${NC}"
                ;;
        esac

        if [ "$choice" != "0" ]; then
            echo ""
            echo -n "按回车继续..."
            read -r
        fi
    done
}

hermes_submenu() {
    while true; do
        banner
        echo -e "  ${CYAN}--- Hermes 服务管理 ---${NC}"
        echo ""
        echo -e "  ${CYAN}1)${NC} 启动 hermes"
        echo -e "  ${CYAN}2)${NC} 停止 hermes"
        echo -e "  ${CYAN}3)${NC} 重启 hermes"
        echo ""
        echo -e "  ${CYAN}4)${NC} hermes skills list"
        echo -e "  ${CYAN}5)${NC} hermes doctor"
        echo -e "  ${CYAN}6)${NC} hermes setup"
        echo -e "  ${CYAN}7)${NC} hermes status"
        echo ""
        echo -e "  ${RED}0)${NC} 返回主菜单"
        echo ""
        echo -n "请选择 [0-7]: "
        read choice

        case "$choice" in
            1) start_hermes ;;
            2) stop_hermes ;;
            3) restart_hermes ;;
            4) hermes_skills_list ;;
            5) hermes_doctor ;;
            6) hermes_setup ;;
            7) hermes_status ;;
            0) return ;;
            *)
                echo -e "${RED}无效选择: $choice${NC}"
                ;;
        esac

        if [ "$choice" != "0" ]; then
            echo ""
            echo -n "按回车继续..."
            read -r
        fi
    done
}

menu() {
    banner
    echo -e "  ${CYAN}1)${NC} Hermes 服务管理"
    echo -e "  ${CYAN}2)${NC} Web UI 管理"
    echo ""
    echo -e "  ${CYAN}3)${NC} 同步上游仓库 (最新，直接reset)"
    echo -e "  ${CYAN}4)${NC} 同步上游仓库 (稳定版，直接reset)"
    echo -e "  ${CYAN}5)${NC} 同步上游仓库 (最新，rebase保留修改)"
    echo -e "  ${CYAN}6)${NC} 同步上游仓库 (稳定版，rebase保留修改)"
    echo -e "  ${CYAN}7)${NC} 重新安装依赖 (pip install -e .)"
    echo -e "  ${CYAN}8)${NC} 推送到远程 (push main + 工作分支)"
    echo ""
    echo -e "  ${CYAN}9)${NC} 查看状态"
    echo ""
    echo -e "  ${RED}0)${NC} 退出"
    echo ""
}

main() {
    while true; do
        menu
        echo -n "请选择 [0-9]: "
        read choice

        case "$choice" in
            1) hermes_submenu ;;
            2) web_ui_submenu ;;
            3) sync_upstream_direct ;;
            4) sync_stable_direct ;;
            5) sync_upstream_rebase ;;
            6) sync_stable_rebase ;;
            7) reinstall ;;
            8) push_to_remote ;;
            9) show_status ;;
            0)
                echo -e "${GREEN}再见!${NC}"
                exit 0
                ;;
            *)
                echo -e "${RED}无效选择: $choice${NC}"
                ;;
        esac

        if [ "$choice" != "0" ]; then
            echo ""
            echo -n "按回车继续（或输入 0 退出）..."
            read -r continue_input
            if [ "$continue_input" = "0" ]; then
                echo -e "${GREEN}再见!${NC}"
                exit 0
            fi
        fi
    done
}

main
