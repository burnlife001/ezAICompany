#!/bin/bash
# =============================================================================
# 同步上游仓库 (最新源码) — 直接 reset，不 rebase，丢弃本地修改
# =============================================================================
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/git-utils.sh"

cd "$HERMES_ROOT" || { echo "错误: 无法进入 $HERMES_ROOT"; exit 1; }
if [ ! -d ".git" ]; then
    echo "错误: $HERMES_ROOT 不是 git 仓库"
    exit 1
fi

setup_upstream

echo "=== 获取上游最新代码 ==="
git fetch upstream

echo ""
echo "=== 备份 main 分支 ==="
backup_branch "main"
echo ""

echo "=== 直接重置 main 到 upstream/main（丢弃本地修改）==="
git checkout main
git reset --hard upstream/main

echo ""
echo -e "${GREEN}=== 同步完成 ===${NC}"
echo "main 分支已重置为 upstream/main（官方最新源码）"
echo "本地修改已丢弃，请测试后执行推送到远程"
