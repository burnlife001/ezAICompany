#!/usr/bin/env bash
# WSL Ubuntu 24.04 开发者环境清理脚本
# 专注于 WSL 开发场景，清理缓存/构建产物/临时文件
# 用法: bash ~/clean.sh [--aggressive]
#       --aggressive  额外清理可重建的数据（rustup/cargo/paperclip-instances）

set -euo pipefail

# ── Colors ──
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'

TOTAL_FREED=0

log()  { echo -e "${BLUE}[$(date '+%H:%M:%S')]${NC} $*"; }
ok()   { echo -e "${GREEN}[✓]${NC} $*"; }
skip() { echo -e "${CYAN}[-]${NC} $*"; }
warn() { echo -e "${YELLOW}[!]${NC} $*"; }

human() {
    local b=$1
    if (( b >= 1073741824 )); then awk "BEGIN{printf \"%.2f GB\", $b/1073741824}"
    elif (( b >= 1048576 )); then awk "BEGIN{printf \"%.2f MB\", $b/1048576}"
    else echo "${b} B"; fi
}

dir_bytes() {
    local result
    result=$(du -sb "$1" 2>/dev/null | cut -f1) || true
    echo "${result:-0}"
}

free_dir() {
    local dir=$1 name=$2
    local before; before=$(dir_bytes "$dir")
    [[ "$before" -eq 0 ]] && { skip "$name: 不存在或已空"; return; }
    rm -rf "${dir:?}"/* 2>/dev/null || true
    local after; after=$(dir_bytes "$dir")
    local freed=$((before - after))
    if (( freed > 0 )); then
        ok "$name: 释放 $(human $freed)"; TOTAL_FREED=$((TOTAL_FREED + freed))
    else
        skip "$name: 无变化"
    fi
}

main() {
    local MODE="${1:-normal}"
    [[ "$MODE" == "--aggressive" ]] && MODE=aggressive

    clear
    echo -e "${CYAN}═══════════════════════════════════════${NC}"
    echo -e "${CYAN}  WSL 开发者环境清理 (${MODE} mode)${NC}"
    echo -e "${CYAN}═══════════════════════════════════════${NC}"
    echo ""

    local ROOT_BEFORE; ROOT_BEFORE=$(df -B1 / | tail -1 | awk '{print $3}')

    # ── 1. APT ──
    echo -e "\n${YELLOW}── APT ──${NC}"
    if [[ $EUID -eq 0 ]]; then
        apt-get update -qq 2>/dev/null
        apt-get autoremove --purge -y 2>/dev/null | grep -E "(Removing|freed)" || true
        apt-get autoclean -y 2>/dev/null | grep -E "Del" || true
        apt-get clean -y 2>/dev/null
        local rc_count; rc_count=$(dpkg -l 2>/dev/null | grep '^rc' | wc -l) || true
        if (( rc_count > 0 )); then
            dpkg -l | grep '^rc' | awk '{print $2}' | xargs apt-get purge -y 2>/dev/null || true
            ok "残留配置包: 移除 $rc_count 个"
        fi
        find /var/log -type f \( -name "*.gz" -o -name "*.old" -o -name "*.1" \) -delete 2>/dev/null || true
    else
        warn "非 root 运行，跳过 APT 清理（建议: sudo bash ~/clean.sh）"
    fi

    # ── 2. npm / pnpm 缓存 ──
    echo -e "\n${YELLOW}── npm / pnpm 缓存 ──${NC}"
    if command -v npm &>/dev/null; then
        npm cache clean --force 2>/dev/null && ok "npm cache 已清理" || skip "npm cache 清理跳过"
    fi
    if command -v pnpm &>/dev/null; then
        pnpm store prune 2>/dev/null && ok "pnpm store prune 完成" || skip "pnpm store prune 跳过"
    fi
    if command -v yarn &>/dev/null; then
        yarn cache clean 2>/dev/null && ok "yarn cache 已清理" || skip "yarn cache 清理跳过"
    fi

    # ── 3. pip 缓存 ──
    echo -e "\n${YELLOW}── pip 缓存 ──${NC}"
    pip cache purge 2>/dev/null | head -3 || skip "pip cache 无"
    pip3 cache purge 2>/dev/null | head -3 || true

    # ── 4. cargo / rustup (仅 aggressive) ──
    echo -e "\n${YELLOW}── Cargo / Rustup ──${NC}"
    if [[ "$MODE" == "aggressive" ]]; then
        free_dir "$HOME/.cargo/registry" "cargo registry 缓存"
        free_dir "$HOME/.cargo/git" "cargo git 缓存"
        if command -v rustup &>/dev/null; then
            rustup toolchain remove nightly 2>/dev/null && ok "rustup nightly 已移除" || skip "rustup nightly 不存在"
            rustup toolchain remove stable 2>/dev/null && ok "rustup stable 已移除" || skip "rustup stable 不存在"
            warn "保留默认: $(rustup default 2>/dev/null || echo 'none')"
        fi
    else
        skip "跳过高价值缓存 (cargo/rustup)，使用 --aggressive 清理"
    fi

    # ── 5. pnpm store 孤立包 ──
    echo -e "\n${YELLOW}── pnpm store 孤立包 ──${NC}"
    if [[ -d "$HOME/.local/share/pnpm/store" ]]; then
        local pnpmsz; pnpmsz=$(dir_bytes "$HOME/.local/share/pnpm/store")
        pnpm store prune 2>/dev/null || true
        local pnmafter; pnmafter=$(dir_bytes "$HOME/.local/share/pnpm/store")
        local pnmfreed=$((pnpmsz - pnmafter))
        if (( pnmfreed > 0 )); then
            ok "pnpm store 孤立包: 释放 $(human $pnmfreed)"; TOTAL_FREED=$((TOTAL_FREED + pnmfreed))
        fi
    fi

    # ── 6. Paperclip 实例 (仅 aggressive) ──
    echo -e "\n${YELLOW}── Paperclip 实例数据 ──${NC}"
    if [[ "$MODE" == "aggressive" ]]; then
        local pc_data; pc_data=$(dir_bytes "$HOME/.paperclip/instances")
        if (( pc_data > 0 )); then
            warn "Paperclip 实例数据: $(human $pc_data)（含 embedded PostgreSQL）"
            echo -n "  确认删除? [y/N] "; read -r confirm
            if [[ "$confirm" =~ ^[yY] ]]; then
                rm -rf "$HOME/.paperclip/instances" 2>/dev/null
                ok "Paperclip 实例已删除: 释放 $(human $pc_data)"
                TOTAL_FREED=$((TOTAL_FREED + pc_data))
            else
                skip "跳过 Paperclip 实例数据"
            fi
        else
            skip "无 Paperclip 实例数据"
        fi
    else
        skip "跳过 Paperclip 实例数据，使用 --aggressive 清理"
    fi

    # ── 7. 临时文件 ──
    echo -e "\n${YELLOW}── 临时文件 ──${NC}"
    local tmp_before; tmp_before=$(dir_bytes /tmp)
    find /tmp -maxdepth 1 -type f -atime +1 -delete 2>/dev/null || true
    find /tmp -maxdepth 1 -type d -name "tmp.*" -atime +1 -exec rm -rf {} + 2>/dev/null || true
    local tmp_after; tmp_after=$(dir_bytes /tmp)
    local tmp_freed=$((tmp_before - tmp_after))
    (( tmp_freed > 0 )) && ok "/tmp: 释放 $(human $tmp_freed)" || skip "/tmp: 无变化"
    TOTAL_FREED=$((TOTAL_FREED + tmp_freed))

    local vtmpb; vtmpb=$(dir_bytes /var/tmp)
    find /var/tmp -type f -atime +3 -delete 2>/dev/null || true
    local vtmpa; vtmpa=$(dir_bytes /var/tmp)
    local vtmpf=$((vtmpb - vtmpa))
    (( vtmpf > 0 )) && ok "/var/tmp: 释放 $(human $vtmpf)" || skip "/var/tmp: 无变化"
    TOTAL_FREED=$((TOTAL_FREED + vtmpf))

    # ── 8. Claude Code 项目缓存 ──
    echo -e "\n${YELLOW}── Claude Code 缓存 ──${NC}"
    free_dir "$HOME/.claude/projects" "Claude Code 项目缓存"

    # ── 9. Shell 历史压缩 ──
    echo -e "\n${YELLOW}── Shell 历史 ──${NC}"
    for histfile in "$HOME/.bash_history" "$HOME/.zsh_history"; do
        if [[ -f "$histfile" ]]; then
            local sz; sz=$(stat -c%s "$histfile" 2>/dev/null || echo 0)
            if (( sz > 1048576 )); then
                tail -n 10000 "$histfile" > "${histfile}.trimmed" 2>/dev/null
                mv "${histfile}.trimmed" "$histfile"
                ok "$(basename $histfile): 截断至最近 10000 条"
            else
                skip "$(basename $histfile): $(human $sz)，无需处理"
            fi
        fi
    done

    # ── 收尾 ──
    sync
    local ROOT_AFTER; ROOT_AFTER=$(df -B1 / | tail -1 | awk '{print $3}')
    local ROOT_FREED=$((ROOT_BEFORE - ROOT_AFTER))

    echo -e "\n${CYAN}═══════════════════════════════════════${NC}"
    ok "清理完成！"
    ok "脚本统计释放: $(human $TOTAL_FREED)"
    ok "磁盘实际释放: $(human $ROOT_FREED)"
    echo ""
    df -h / | tail -1 | awk '{printf "  已用 %s / %s  (可用 %s, %s)\n", $3, $2, $4, $5}'
    echo -e "${CYAN}═══════════════════════════════════════${NC}"
    echo ""
    if [[ "$MODE" != "aggressive" ]]; then
        warn "提示: 运行 bash ~/clean.sh --aggressive 可额外清理 cargo/rustup/paperclip 数据 (~3.2 GB)"
    fi
}

main "$@"
