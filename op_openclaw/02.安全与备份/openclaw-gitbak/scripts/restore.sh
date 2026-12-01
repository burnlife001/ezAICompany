#!/bin/bash
# 设置自身权限 rwx------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chmod 700 "$SCRIPT_DIR/restore.sh"
chmod 700 "$SCRIPT_DIR/backup.sh"
chmod 700 "$SCRIPT_DIR/config.sh"

# OpenClaw GitBak 通用恢复脚本
# 用法: restore.sh [key|all]
# 示例:
#   bash ./restore.sh cfg
#   bash ./restore.sh workspace-coder
#   bash ./restore.sh all

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/config.sh"

TARGET="$1"

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

if [ -z "$TARGET" ]; then
    echo "用法: restore.sh [key|all]"
    echo "可用恢复项:"
    for key in $(get_backup_keys); do
        local item=$(get_backup_item "$key")
        local desc=$(echo "$item" | cut -d: -f3)
        echo "  $key - $desc"
    done
    exit 1
fi

# 解析需要恢复的键列表
get_keys_to_restore() {
    local target="$1"
    if [ "$target" = "all" ]; then
        get_backup_keys
    else
        # workspace 特殊处理：匹配所有 workspace 开头的键
        if [ "$target" = "workspace" ]; then
            get_backup_keys | grep -E "^workspace"
        else
            # 不允许直接恢复单个 workspace-* 子项，只能通过 workspace 批量恢复
            if [[ "$target" == workspace-* ]]; then
                echo "错误: 请使用 'workspace' 恢复所有工作区，不支持单独恢复 '$target'" >&2
                return 1
            fi
            # 精确匹配备份项键名
            local matched_keys=$(get_backup_keys | grep -E "^${target}$")
            echo "$matched_keys"
        fi
    fi
}
# 执行单个恢复
do_restore() {
    local key="$1"
    local item=$(get_backup_item "$key")

    if [ -z "$item" ]; then
        echo -e "${RED}✗ $key：未找到恢复项${NC}"
        return 1
    fi
    local dir=$(echo "$item" | cut -d: -f1)
    local repo=$(echo "$item" | cut -d: -f2)
    dir="${dir/#\~/$HOME}"

    echo -n "恢复 $key..."
    # 停止 gateway(调试的时候不要用)
    # openclaw gateway stop
    if [ -d "$dir" ]; then
        cd "$dir" || { echo -e "${RED}✗ 进入目录失败${NC}"; return 1; }
        if ! git remote | grep -q origin; then
            # 保护 browser 相关目录不被删除
            find . -type f -not -path './.git/*' -not -path './browser*/*' -not -path './browser-data/*' -not -name 'browser*' -delete
            git remote add origin "$(get_remote_url "$repo")" >/dev/null 2>&1
        fi
        git fetch origin >/dev/null 2>&1
        git reset --hard origin/master >/dev/null 2>&1
    else
        local parent_dir="$(dirname "$dir")"
        mkdir -p "$parent_dir"
        cd "$parent_dir" || { echo -e "${RED}✗ 进入目录失败${NC}"; return 1; }
        git clone "$(get_remote_url "$repo")" "$(basename "$dir")" >/dev/null 2>&1
    fi
    # 启动 gateway(调试的时候不要用)
    # openclaw gateway start
    echo -e " ${GREEN}✓${NC}"
    return 0
}
# 恢复指定的项
FAILED=0
KEYS=$(get_keys_to_restore "$TARGET" 2>&1)
if echo "$KEYS" | grep -q "^错误:"; then
    echo "$KEYS" >&2
    FAILED=1
elif [ -z "$KEYS" ]; then
    echo "错误: 未找到恢复项 '$TARGET'"
    FAILED=1
else
    for key in $KEYS; do
        do_restore "$key" || FAILED=1
    done
fi

if [ "$FAILED" -eq 0 ]; then
    echo -e "${GREEN}✓ 恢复成功${NC}"
else
    echo -e "${RED}✗ 恢复失败${NC}"
    exit 1
fi
