#!/bin/bash
# =============================================================================
# Git 工具函数库 — 上游同步公共函数
# =============================================================================

HERMES_ROOT="/data/__work/__github/hermes-agent"
UPSTREAM_REPO="git@github.com:NousResearch/hermes-agent.git"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# ---------------------------------------------------------------------------
# 确保在 HERMES_ROOT 目录执行，防止 cd 失效后在错误目录操作
# ---------------------------------------------------------------------------
ensure_hermes_root() {
    if [ -z "$HERMES_ROOT" ]; then
        echo -e "${RED}错误: HERMES_ROOT 未设置${NC}" >&2
        return 1
    fi
    cd "$HERMES_ROOT" || {
        echo -e "${RED}错误: 无法进入 $HERMES_ROOT${NC}" >&2
        return 1
    }
    if [ ! -d ".git" ]; then
        echo -e "${RED}错误: $HERMES_ROOT 不是 git 仓库${NC}" >&2
        return 1
    fi
}

# ---------------------------------------------------------------------------
# 确认/添加 upstream remote
# ---------------------------------------------------------------------------
setup_upstream() {
    ensure_hermes_root || return 1
    echo -e "${YELLOW}=== 确认 upstream remote ===${NC}"
    git remote add upstream "$UPSTREAM_REPO" 2>/dev/null \
        || echo -e "${CYAN}upstream 已存在，跳过${NC}"
}

# ---------------------------------------------------------------------------
# 检测工作分支（含用户自己的提交，不在 upstream/main 历史中）
# 返回分支名到 stdout，失败返回 1
# ---------------------------------------------------------------------------
detect_work_branches() {
    ensure_hermes_root || return 1
    local upstream_head
    upstream_head=$(git rev-parse upstream/main 2>/dev/null)
    if [ -z "$upstream_head" ]; then
        echo -e "${RED}错误: 无法获取 upstream/main，请先运行 git fetch upstream${NC}" >&2
        return 1
    fi

    local branches=()
    while IFS= read -r branch; do
        [ "$branch" = "main" ] && continue
        [[ "$branch" == backup/* ]] && continue

        local user_commits
        user_commits=$(git log --oneline "$branch" ^"$upstream_head" 2>/dev/null | wc -l)
        if [ "$user_commits" -gt 0 ]; then
            branches+=("$branch")
        fi
    done < <(git branch --format='%(refname:short)')

    local count=${#branches[@]}
    if [ "$count" -eq 0 ]; then
        echo -e "${RED}错误: 未找到包含用户提交的工作分支${NC}" >&2
        echo -e "提示: 确保 upstream remote 已配置且已 fetch" >&2
        return 1
    elif [ "$count" -eq 1 ]; then
        echo -e "${GREEN}自动检测到工作分支: ${branches[0]}${NC}" >&2
        echo "${branches[0]}"
    else
        echo -e "${YELLOW}检测到多个工作分支:${NC}" >&2
        for i in "${!branches[@]}"; do
            echo "  $((i+1))) ${branches[$i]}" >&2
        done
        echo -n "请选择: " >&2
        read -r choice
        local idx=$((choice - 1))
        if [ "$idx" -lt 0 ] || [ "$idx" -ge "$count" ]; then
            echo -e "${RED}无效选择${NC}" >&2
            return 1
        fi
        echo "${branches[$idx]}"
    fi
}

# ---------------------------------------------------------------------------
# 备份分支
# $1 = 分支名
# 输出备份分支名到 stdout
# ---------------------------------------------------------------------------
backup_branch() {
    ensure_hermes_root || return 1
    local branch="$1"
    local timestamp
    timestamp=$(date +%Y%m%d-%H%M%S)
    local backup_name="backup/${branch}-${timestamp}"

    # 删除该分支的旧备份（只保留最新的一个）
    local old_backups
    old_backups=$(git branch --format='%(refname:short)' | grep "^backup/${branch}-" || true)
    if [ -n "$old_backups" ]; then
        echo "$old_backups" | while IFS= read -r b; do
            git branch -D "$b" 2>/dev/null || true
        done
        echo -e "${CYAN}已清理旧备份分支${NC}" >&2
    fi

    mkdir -p backup
    if git branch "$backup_name" "$branch" 2>/dev/null; then
        echo -e "${GREEN}备份已创建: ${backup_name}${NC}" >&2
        echo "$backup_name"
    else
        echo -e "${YELLOW}警告: 创建备份分支失败${NC}" >&2
        return 1
    fi
}

# ---------------------------------------------------------------------------
# 工作树检查 — AI 介入模式
# 不干净时输出完整上下文，让用户选择处理方式
# $1 = 分支名
# 返回 0（干净或已处理）或 1（用户取消）
# ---------------------------------------------------------------------------
check_worktree() {
    ensure_hermes_root || return 1
    local branch="$1"
    local dirty
    dirty=$(git status --short 2>/dev/null | wc -l)

    if [ "$dirty" -eq 0 ]; then
        return 0
    fi

    echo ""
    echo -e "${YELLOW}========================================${NC}"
    echo -e "${YELLOW}  检测到未提交修改（$branch 分支）${NC}"
    echo -e "${YELLOW}========================================${NC}"
    echo ""

    echo -e "${BLUE}修改的文件：${NC}"
    git status --short
    echo ""

    echo -e "${CYAN}提示: 可将上述信息复制到 AI 咨询最佳处理方式${NC}"
    echo ""

    echo -e "${BLUE}请选择：${NC}"
    echo "  1) stash 暂存（操作后自动恢复）"
    echo "  2) 提交（message: wip: sync before upstream rebase）"
    echo "  3) 添加到 .gitignore（忽略未跟踪的临时文件）"
    echo "  0) 取消操作，退出脚本"
    echo ""
    echo -n "请选择 [0-3]: "
    read -r choice

    case "$choice" in
        1)
            git stash push -m "auto-stash-$(date +%Y%m%d-%H%M%S)"
            echo -e "${GREEN}已 stash，操作后将自动恢复${NC}"
            return 0
            ;;
        2)
            git add -A
            git commit -m "wip: sync before upstream rebase"
            echo -e "${GREEN}已自动提交${NC}"
            return 0
            ;;
        3)
            # 将未跟踪的文件添加到 .gitignore
            echo "" >> .gitignore
            echo "# auto-added by sync script $(date +%Y-%m-%d)" >> .gitignore
            git status --short | grep '^??' | sed 's/^?? //' >> .gitignore
            git add .gitignore
            echo -e "${GREEN}已添加到 .gitignore${NC}"

            # 重新验证工作树是否真正干净（排除 .gitignore 本身，因为这是脚本主动添加的）
            local still_dirty
            still_dirty=$(git status --short 2>/dev/null | grep -v ' .gitignore$' | wc -l)
            if [ "$still_dirty" -eq 0 ]; then
                # 若暂存区仍有内容（如 .gitignore 的修改），自动提交
                local cached
                cached=$(git diff --cached --name-only 2>/dev/null | wc -l)
                if [ "$cached" -gt 0 ]; then
                    git commit -m "chore: update .gitignore before upstream sync"
                    echo -e "${GREEN}已自动提交暂存区修改${NC}"
                fi
                return 0
            else
                echo ""
                echo -e "${YELLOW}注意: 以下文件仍被 git 检测为未提交修改${NC}"
                git status --short
                echo ""
                echo -e "${CYAN}原因可能是：文件已被 git 跟踪，或 .gitignore 规则未匹配。${NC}"
                echo -e "${CYAN}建议: 选择 1) stash 或 2) 提交 来处理剩余文件${NC}"
                echo ""
                echo -n "请重新选择 [1/2/0]: "
                read -r choice2
                case "$choice2" in
                    1)
                        git stash push -m "auto-stash-$(date +%Y%m%d-%H%M%S)"
                        echo -e "${GREEN}已 stash，操作后将自动恢复${NC}"
                        return 0
                        ;;
                    2)
                        git add -A
                        git commit -m "wip: sync before upstream rebase"
                        echo -e "${GREEN}已自动提交${NC}"
                        return 0
                        ;;
                    0|*)
                        echo -e "${RED}操作已取消${NC}"
                        return 1
                        ;;
                esac
            fi
            ;;
        0|*)
            echo -e "${RED}操作已取消${NC}"
            return 1
            ;;
    esac
}

# ---------------------------------------------------------------------------
# rebase 冲突处理
# ---------------------------------------------------------------------------
handle_rebase_conflict() {
    ensure_hermes_root || return 1
    echo ""
    echo -e "${RED}========================================${NC}"
    echo -e "${RED}  rebase 冲突${NC}"
    echo -e "${RED}========================================${NC}"
    echo ""
    echo -e "${BLUE}冲突文件：${NC}"
    git diff --name-only --diff-filter=U
    echo ""
    echo "解决冲突后执行:"
    echo "  git add <文件>"
    echo "  git rebase --continue"
    echo ""
    echo "或取消 rebase:"
    echo "  git rebase --abort"
    echo ""
    return 1
}
