#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/git-utils.sh"

cd "$HERMES_ROOT" || { echo "错误: 无法进入 $HERMES_ROOT"; exit 1; }
if [ ! -d ".git" ]; then
    echo "错误: $HERMES_ROOT 不是 git 仓库"
    exit 1
fi

WORK_BRANCH=$(detect_work_branches) || exit 1
echo ""

echo "=== 推送 main 到远程 ==="
git checkout main
git push origin main --force-with-lease
echo ""

echo "=== 推送工作分支到远程 ==="
git checkout "$WORK_BRANCH"
git push origin "$WORK_BRANCH" --force-with-lease
echo ""

echo -e "${GREEN}=== 推送完成 ===${NC}"
echo "最近提交:"
git log --oneline -3
