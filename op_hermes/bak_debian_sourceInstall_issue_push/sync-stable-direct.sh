#!/bin/bash
# =============================================================================
# 同步上游仓库 (稳定版) — 直接 reset 到最新 tag，不 rebase，丢弃本地修改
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

echo "=== 获取上游最新 tags ==="
git fetch upstream --tags

LATEST_TAG=$(git tag --sort=-version:refname | head -1)
echo "=== 最新稳定版本: $LATEST_TAG ==="
echo ""

echo "=== 备份 main 分支 ==="
backup_branch "main"
echo ""

echo "=== 直接重置 main 到 $LATEST_TAG（丢弃本地修改）==="
git checkout main
git reset --hard "$LATEST_TAG"

echo ""
echo -e "${GREEN}=== 同步完成 ===${NC}"
echo "main 分支已重置为 $LATEST_TAG（官方最新稳定版）"
echo "本地修改已丢弃，请测试后执行推送到远程"
