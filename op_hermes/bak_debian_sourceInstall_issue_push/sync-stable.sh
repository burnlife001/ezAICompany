#!/bin/bash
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

WORK_BRANCH=$(detect_work_branches) || exit 1
echo ""

echo "=== 备份工作分支 ==="
backup_branch "$WORK_BRANCH"
echo ""

echo "=== 检查工作树 ==="
check_worktree "$WORK_BRANCH" || exit 1
echo ""

echo "=== 备份 main 分支 ==="
backup_branch "main"
echo ""

echo "=== 同步 main 到 $LATEST_TAG ==="
git checkout main
git reset --hard "$LATEST_TAG"
echo ""

echo "=== rebase 工作分支到 $LATEST_TAG ==="
FORK_POINT=$(git merge-base "$WORK_BRANCH" upstream/main)
git checkout "$WORK_BRANCH"
git rebase --onto "$LATEST_TAG" "$FORK_POINT" "$WORK_BRANCH" || {
    handle_rebase_conflict
    exit 1
}

echo ""
echo -e "${GREEN}=== 同步完成 ===${NC}"
echo "本地分支已基于 $LATEST_TAG 更新"
echo "请测试后执行 8) 推送到远程"
