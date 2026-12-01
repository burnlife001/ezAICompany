#!/bin/bash
# 设置自身权限 rwx------
chmod 0700 "$0"
# OpenClaw GitBak 通用备份脚本（精简输出版）
# 用法: backup.sh [key|all] [commitmessage]
# 示例:
#   bash ./backup.sh cfg "ORG"
#   bash ./backup.sh workspace-coder "ORG"
#   bash ./backup.sh all "ORG"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/config.sh"

COMMIT_MSG="${2:-$(date +%Y-%m-%d:%H-%M-%S)}"
TARGET="$1"

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

if [ -z "$TARGET" ]; then
    echo "用法: backup.sh [key|all] [commitmessage]"
    echo "可用备份项:"
    for key in $(get_backup_keys); do
        local item=$(get_backup_item "$key")
        local desc=$(echo "$item" | cut -d: -f3)
        echo "  $key - $desc"
    done
    exit 1
fi

# 解析需要备份的键列表
get_keys_to_backup() {
    local target="$1"
    if [ "$target" = "all" ]; then
        get_backup_keys
    else
        if [ "$target" = "workspace" ]; then
            get_backup_keys | grep -E "^workspace"
        else
            if [[ "$target" == workspace-* ]]; then
                echo "错误: 请使用 'workspace' 备份所有工作区，不支持单独备份 '$target'" >&2
                return 1
            fi
            local matched_keys=$(get_backup_keys | grep -E "^${target}$")
            echo "$matched_keys"
        fi
    fi
}

# 执行单个备份（静默模式）
do_backup() {
    local key="$1"
    local item=$(get_backup_item "$key")

    if [ -z "$item" ]; then
        echo "错误: 未找到备份项 '$key'"
        return 1
    fi

    local dir=$(echo "$item" | cut -d: -f1)
    local repo=$(echo "$item" | cut -d: -f2)
    dir="${dir/#\~/$HOME}"

    if [ ! -d "$dir" ]; then
        echo "错误: 目录不存在: $dir"
        return 1
    fi

    cd "$dir" || return 1

    if [ ! -d ".git" ]; then
        git init >/dev/null 2>&1
        local skill_gitignore="$SCRIPT_DIR/../.gitignore"
        if [ -f "$skill_gitignore" ]; then
            cp "$skill_gitignore" "$dir/.gitignore"
        fi
        git add . >/dev/null 2>&1
        git commit -m "ORG" >/dev/null 2>&1
    fi

    if ! git remote | grep -q origin; then
        git remote add origin "$(get_remote_url "$repo")" >/dev/null 2>&1
    fi

    # 执行备份（强行推送，本地覆盖远程）
    echo -n "备份 $key..."
    git add . >/dev/null 2>&1
    git commit -m "$COMMIT_MSG" >/dev/null 2>&1
    # 先 fetch 更新远程 ref，避免 force-with-lease 因 stale info 失败
    git fetch origin "$GIT_BRANCH" >/dev/null 2>&1
    local push_output
    if ! push_output=$(git push -u --force-with-lease origin "$GIT_BRANCH" 2>&1); then
        # force-with-lease 失败时回退到 force
        if ! push_output=$(git push -u --force origin "$GIT_BRANCH" 2>&1); then
            echo -e " ${RED}✗ 推送失败${NC}"
            echo "  $push_output"
            return 1
        fi
    fi
    echo -e " ${GREEN}✓${NC}"

    return 0
}

FAILED=0
FAIL_NAMES=""
KEYS=$(get_keys_to_backup "$TARGET" 2>&1)

if echo "$KEYS" | grep -q "^错误:"; then
    echo -e "${RED}✗ 备份失败：${NC}$KEYS"
    exit 1
elif [ -z "$KEYS" ]; then
    echo -e "${RED}✗ 备份失败：未找到备份项 '$TARGET'${NC}"
    exit 1
else
    for key in $KEYS; do
        if ! do_backup "$key"; then
            FAILED=1
            item=$(get_backup_item "$key")
            desc=$(echo "$item" | cut -d: -f3)
            FAIL_NAMES="$FAIL_NAMES $key($desc)"
        fi
    done
fi

if [ "$FAILED" -eq 0 ]; then
    echo -e "${GREEN}✓ 备份成功${NC}"
else
    echo -e "${RED}✗ 备份失败：$FAIL_NAMES${NC}"
    exit 1
fi
