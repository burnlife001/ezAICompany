#!/bin/bash
# WSL Ubuntu 24.04 系统清理脚本 v3.0 (WSL专用版)
# 针对 WSL 环境优化，移除所有桌面/内核相关清理

set -o nounset
set -o pipefail

# 颜色定义
RED='\033[38;2;255;0;0m'
GREEN='\033[38;2;0;255;0m'
YELLOW='\033[38;2;255;255;0m'
BLUE='\033[38;2;0;200;255m'
CYAN='\033[38;2;0;255;255m'
PURPLE='\033[38;2;255;160;255m'
NC='\033[0m'

TOTAL_FREED=0

log() {
    echo -e "${BLUE}[$(date '+%H:%M:%S')]${NC} $1"
}

success() {
    echo -e "${GREEN}[$(date '+%H:%M:%S')]${NC} $1"
}

info() {
    echo -e "${CYAN}[$(date '+%H:%M:%S')]${NC} $1"
}

get_dir_size() {
    local dir="$1"
    if [ -d "$dir" ]; then
        du -sb "$dir" 2>/dev/null | cut -f1 || echo 0
    else
        echo 0
    fi
}

get_size_mb() {
    local bytes=$1
    echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1048576}")"
}

human_readable() {
    local bytes=$1
    if [ "$bytes" -ge 1073741824 ]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1073741824}") GB"
    elif [ "$bytes" -ge 1048576 ]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1048576}") MB"
    elif [ "$bytes" -ge 1024 ]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1024}") KB"
    else
        echo "$bytes B"
    fi
}

clean_dir() {
    local dir="$1"
    local name="$2"
    local before=$(get_dir_size "$dir")

    if [ "$before" -eq 0 ]; then
        return
    fi

    rm -rf ${dir}/* 2>/dev/null || true

    local after=$(get_dir_size "$dir")
    local freed=$((before - after))

    if [ "$freed" -gt 0 ]; then
        success "✅ $name: 释放 $(get_size_mb $freed) MB"
        TOTAL_FREED=$((TOTAL_FREED + freed))
    else
        log "⏭️  $name: 无内容需要清理"
    fi
}

clean_file() {
    local file="$1"
    local name="$2"

    if [ ! -f "$file" ]; then
        return
    fi

    local size=$(stat -c%s "$file" 2>/dev/null || echo 0)
    rm -f "$file" 2>/dev/null || true

    if [ "$size" -gt 0 ]; then
        success "✅ $name: 释放 $(get_size_mb $size) MB"
        TOTAL_FREED=$((TOTAL_FREED + size))
    fi
}

# ============ 主程序 ============
clear
echo -e "${PURPLE}========================================${NC}"
echo -e "${PURPLE}     WSL Ubuntu 24.04 清理脚本 v3.0     ${NC}"
echo -e "${PURPLE}========================================${NC}"

# 权限检查
if [ "$(id -u)" -ne 0 ]; then
    echo -e "${RED}错误：请使用 sudo 执行${NC}"
    exit 1
fi

# 检测桌面用户
REAL_USER="${SUDO_USER:-${USER}}"
if [ -z "$REAL_USER" ] || [ "$REAL_USER" = "root" ]; then
    REAL_USER=$(logname 2>/dev/null || echo "")
fi
if [ -z "$REAL_USER" ]; then
    REAL_USER=$(ls -1 /home | head -1)
fi

HOME_DIR="/home/$REAL_USER"
if [ ! -d "$HOME_DIR" ]; then
    HOME_DIR="$HOME"
fi

echo -e "${BLUE}检测用户: $REAL_USER (HOME: $HOME_DIR)${NC}"

# 清理前总空间
ROOT_BEFORE=$(df -B1 / | tail -1 | awk '{print $3}')

# ============ APT 清理 ============
echo -e "\n${YELLOW}=== APT 包管理器清理 ===${NC}"

apt-get update -qq
apt-get autoremove --purge -y 2>&1 | grep -E "(Removing|after unpacking|freed)" || true
apt-get autoclean -y 2>&1 | grep -E "Del" || true
apt-get clean -y 2>/dev/null || true

APT_CACHE_SIZE=$(get_dir_size "/var/cache/apt/archives")
APT_CACHE_AFTER=$(get_dir_size "/var/cache/apt/archives")
APT_FREED=$((APT_CACHE_SIZE - APT_CACHE_AFTER))
if [ "$APT_FREED" -gt 0 ]; then
    success "✅ APT缓存清理: 释放 $(get_size_mb $APT_FREED) MB"
    TOTAL_FREED=$((TOTAL_FREED + APT_FREED))
fi

# 清理dpkg残留配置
DPKG_RC=$(dpkg -l | grep '^rc' | wc -l)
if [ "$DPKG_RC" -gt 0 ]; then
    dpkg -l | grep '^rc' | awk '{print $2}' | xargs apt-get purge -y > /dev/null 2>&1 || true
    success "✅ DPKG残留配置清理: 移除 $DPKG_RC 个包配置"
fi

# ============ 系统级缓存清理 (WSL优化版) ============
echo -e "\n${YELLOW}=== 系统级缓存清理 ===${NC}"

# WSL不需fwupd/nvidia/mesa等，保留通用缓存
clean_dir "/var/cache/fontconfig" "系统字体缓存"
clean_dir "/var/cache/man" "man页缓存"
clean_dir "/var/cache/swcatalog" "软件目录缓存"

# ============ 用户缓存清理 ============
echo -e "\n${YELLOW}=== 用户缓存清理 ===${NC}"

# 保留KDE Plasma配置备份
for dir in keepassxc plasmashell; do
    if [ -d "$HOME_DIR/.cache/$dir" ]; then
        cp -r "$HOME_DIR/.cache/$dir" "/tmp/${dir}_cache_backup" 2>/dev/null || true
    fi
done

# WSL通用缓存清理
clean_dir "$HOME_DIR/.cache/thumbnails" "缩略图缓存"
clean_dir "$HOME_DIR/.cache/fontconfig" "字体缓存"
clean_dir "$HOME_DIR/.cache/kioexec" "KIO执行缓存"
clean_dir "$HOME_DIR/.cache/krunner" "KRunner缓存"
clean_dir "$HOME_DIR/.cache/ksycoca6" "KDE系统缓存"

# 通用缓存（放在最后，避免误删保留目录）
clean_dir "$HOME_DIR/.cache" "用户应用缓存"

# 恢复保留的目录
for dir in keepassxc plasmashell; do
    if [ -d "/tmp/${dir}_cache_backup" ]; then
        mkdir -p "$HOME_DIR/.cache/$dir"
        cp -a "/tmp/${dir}_cache_backup"/* "$HOME_DIR/.cache/$dir/" 2>/dev/null || true
        rm -rf "/tmp/${dir}_cache_backup"
        chown -R "$REAL_USER:$REAL_USER" "$HOME_DIR/.cache/$dir" 2>/dev/null || true
    fi
done

# 清理.trash回收站
TRASH_SIZE=$(get_dir_size "$HOME_DIR/.local/share/Trash")
if [ "$TRASH_SIZE" -gt 0 ]; then
    rm -rf "$HOME_DIR/.local/share/Trash/files"/* 2>/dev/null || true
    rm -rf "$HOME_DIR/.local/share/Trash/info"/* 2>/dev/null || true
    success "✅ 回收站清理: 释放 $(get_size_mb $TRASH_SIZE) MB"
    TOTAL_FREED=$((TOTAL_FREED + TRASH_SIZE))
fi

# ============ 临时文件清理 ============
echo -e "\n${YELLOW}=== 临时文件清理 ===${NC}"

TMP_SIZE=$(get_dir_size "/tmp")
VAR_TMP_SIZE=$(get_dir_size "/var/tmp")

find /tmp -type f -atime +3 -delete 2>/dev/null || true
find /tmp -type d -empty -delete 2>/dev/null || true
find /var/tmp -type f -atime +3 -delete 2>/dev/null || true

find /tmp -name "${REAL_USER}*" -type f -delete 2>/dev/null || true

TMP_AFTER=$(get_dir_size "/tmp")
VAR_TMP_AFTER=$(get_dir_size "/var/tmp")
TMP_FREED=$((TMP_SIZE + VAR_TMP_SIZE - TMP_AFTER - VAR_TMP_AFTER))
if [ "$TMP_FREED" -gt 0 ]; then
    success "✅ 临时文件清理: 释放 $(get_size_mb $TMP_FREED) MB"
    TOTAL_FREED=$((TOTAL_FREED + TMP_FREED))
else
    log "⏭️  临时文件: 无内容需要清理"
fi

# ============ 浏览器缓存清理 ============
echo -e "\n${YELLOW}=== 浏览器缓存清理 ===${NC}"

# Chrome/Chromium
CHROME_DIR="$HOME_DIR/.config/google-chrome"
if [ -d "$CHROME_DIR/Default" ]; then
    log "清理 Chrome 数据..."
    clean_dir "$CHROME_DIR/Default/Cache" "Chrome缓存"
    clean_dir "$CHROME_DIR/Default/Code Cache" "Chrome代码缓存"
    clean_dir "$CHROME_DIR/Default/GPUCache" "Chrome GPU缓存"
    clean_dir "$CHROME_DIR/Default/Service Worker/CacheStorage" "Chrome ServiceWorker缓存"
    clean_dir "$CHROME_DIR/Default/Storage/ext" "Chrome扩展存储"
    clean_dir "$CHROME_DIR/ShaderCache" "Chrome着色器缓存"
    clean_dir "$CHROME_DIR/GrShaderCache" "Chrome图形着色器缓存"
    clean_file "$CHROME_DIR/Default/History" "Chrome历史记录"
    clean_file "$CHROME_DIR/Default/History-journal" "Chrome历史记录日志"
    clean_file "$CHROME_DIR/Default/Visited Links" "Chrome访问链接"
    clean_file "$CHROME_DIR/Default/Top Sites" "Chrome常用网站"
    clean_file "$CHROME_DIR/Default/Web Data" "Chrome自动填充数据"
    clean_file "$CHROME_DIR/Default/Network Action Predictor" "Chrome网络预测"
fi

# Chromium
CHROMIUM_DIR="$HOME_DIR/.config/chromium"
if [ -d "$CHROMIUM_DIR/Default" ]; then
    log "清理 Chromium 数据..."
    clean_dir "$CHROMIUM_DIR/Default/Cache" "Chromium缓存"
    clean_dir "$CHROMIUM_DIR/Default/Code Cache" "Chromium代码缓存"
    clean_file "$CHROMIUM_DIR/Default/History" "Chromium历史记录"
    clean_file "$CHROMIUM_DIR/Default/Web Data" "Chromium自动填充"
fi

# Firefox
echo -e "${BLUE}[$(date '+%H:%M:%S')]${NC} 清理 Firefox 数据..."
for firefox_profile in "$HOME_DIR/.mozilla/firefox"/*.*; do
    if [ -d "$firefox_profile" ]; then
        profile_name=$(basename "$firefox_profile")
        log "  处理配置文件: $profile_name"

        clean_dir "${firefox_profile}/cache2" "Firefox缓存(cache2)"
        clean_dir "${firefox_profile}/startupCache" "Firefox启动缓存"
        clean_dir "${firefox_profile}/thumbnails" "Firefox缩略图"
        clean_dir "${firefox_profile}/screenshots" "Firefox截图"
        clean_dir "${firefox_profile}/storage/temporary" "Firefox临时存储"
        clean_dir "${firefox_profile}/jumpListCache" "Firefox跳转列表缓存"

        find "${firefox_profile}/storage" -name "*.tmp" -delete 2>/dev/null || true
        find "${firefox_profile}/storage" -name "*cache*" -type f -delete 2>/dev/null || true

        clean_file "${firefox_profile}/places.sqlite" "Firefox历史记录/书签"
        clean_file "${firefox_profile}/places.sqlite-wal" "Firefox历史记录WAL"
        clean_file "${firefox_profile}/formhistory.sqlite" "Firefox表单历史"
        clean_file "${firefox_profile}/downloads.sqlite" "Firefox下载历史"
        clean_file "${firefox_profile}/permissions.sqlite" "Firefox权限数据库"
        clean_file "${firefox_profile}/content-prefs.sqlite" "Firefox内容偏好"
        clean_file "${firefox_profile}/chromeappstore.sqlite" "Chrome应用存储"
        clean_file "${firefox_profile}/search.sqlite" "Firefox搜索历史"
        clean_file "${firefox_profile}/signons.sqlite" "Firefox旧版密码(已迁移)"
        clean_file "${firefox_profile}/key3.db" "Firefox旧密钥(已弃用)"
        clean_file "${firefox_profile}/secmod.db" "Firefox安全模块"
        clean_file "${firefox_profile}/sessionstore.jsonlz4" "Firefox会话恢复"
        clean_file "${firefox_profile}/sessionCheckpoints.json" "Firefox会话检查点"
        clean_file "${firefox_profile}/recovery.jsonlz4" "Firefox恢复数据"
        clean_file "${firefox_profile}/previous.jsonlz4" "Firefox上一个会话"
        clean_file "${firefox_profile}/upgraderecovery.jsonlz4" "Firefox升级恢复"
        clean_file "${firefox_profile}/places.sqlite.corrupt" "Firefox损坏的历史"

        clean_dir "${firefox_profile}/crashes" "Firefox崩溃报告"
        clean_dir "${firefox_profile}/minidumps" "Firefox迷你转储"
        clean_dir "${firefox_profile}/datareporting" "Firefox数据报告"
        clean_dir "${firefox_profile}/saved-telemetry-pings" "Firefox遥测数据"

        if command -v sqlite3 &>/dev/null && [ -f "${firefox_profile}/places.sqlite" ]; then
            sqlite3 "${firefox_profile}/places.sqlite" "DELETE FROM moz_historyvisits; DELETE FROM moz_inputhistory; VACUUM;" 2>/dev/null || true
            log "  已清理 Firefox 历史记录表"
        fi
    fi
done

# Brave
BRAVE_DIR="$HOME_DIR/.config/BraveSoftware/Brave-Browser"
if [ -d "$BRAVE_DIR/Default" ]; then
    log "清理 Brave 数据..."
    clean_dir "$BRAVE_DIR/Default/Cache" "Brave缓存"
    clean_dir "$BRAVE_DIR/Default/Code Cache" "Brave代码缓存"
    clean_file "$BRAVE_DIR/Default/History" "Brave历史记录"
fi

# Edge
EDGE_DIR="$HOME_DIR/.config/microsoft-edge"
if [ -d "$EDGE_DIR/Default" ]; then
    log "清理 Edge 数据..."
    clean_dir "$EDGE_DIR/Default/Cache" "Edge缓存"
    clean_dir "$EDGE_DIR/Default/Code Cache" "Edge代码缓存"
    clean_file "$EDGE_DIR/Default/History" "Edge历史记录"
fi

# ============ 开发工具清理 ============
echo -e "\n${YELLOW}=== 开发工具清理 ===${NC}"

# VSCode
clean_dir "$HOME_DIR/.config/Code/Cache" "VSCode缓存"
clean_dir "$HOME_DIR/.config/Code/CachedData" "VSCode数据缓存"
clean_dir "$HOME_DIR/.config/Code/CachedExtensions" "VSCode扩展缓存"
clean_dir "$HOME_DIR/.config/Code/CachedExtensionVSIXs" "VSCode扩展安装包"
clean_dir "$HOME_DIR/.config/Code/WebStorage" "VSCode网页存储"
clean_dir "$HOME_DIR/.config/Code/logs" "VSCode日志"

# JetBrains IDEs
clean_dir "$HOME_DIR/.cache/JetBrains" "JetBrains缓存"

# Zed 编辑器
clean_dir "$HOME_DIR/.local/share/zed/node/cache" "Zed node缓存"
clean_dir "$HOME_DIR/.local/share/zed/prettier/node_modules" "Zed prettier缓存"

# npm 缓存
if command -v npm &>/dev/null; then
    NPM_CACHE_SIZE=$(npm cache ls 2>/dev/null | wc -l)
    if [ "$NPM_CACHE_SIZE" -gt 0 ]; then
        npm cache clean --force > /dev/null 2>&1
        log "✅ NPM缓存已清理"
    fi
fi

# pip 缓存
if command -v pip &>/dev/null; then
    pip cache purge 2>/dev/null || true
fi
if command -v pip3 &>/dev/null; then
    pip3 cache purge 2>/dev/null || true
fi

# ============ Docker 清理 ============
echo -e "\n${YELLOW}=== Docker 清理 ===${NC}"

if command -v docker &>/dev/null; then
    log "执行 docker system prune..."
    docker system prune -f --volumes 2>/dev/null | grep -E "(Total reclaimed space|Deleted| reclaimed)" || log "⏭️  Docker无冗余数据"
else
    log "⏭️  Docker未安装，跳过"
fi

# ============ Flatpak 清理 ============
echo -e "\n${YELLOW}=== Flatpak 清理 ===${NC}"

if command -v flatpak &>/dev/null; then
    log "清理 Flatpak 未使用运行时..."
    flatpak uninstall --unused -y 2>/dev/null | grep -E "(Uninstall complete|Nothing unused|Will remove)" || true
else
    log "⏭️  Flatpak未安装，跳过"
fi

# ============ Snap 清理 ============
echo -e "\n${YELLOW}=== Snap 清理 ===${NC}"

if command -v snap &>/dev/null; then
    SNAP_OLD=$(snap list --all 2>/dev/null | grep disabled)
    if [ -n "$SNAP_OLD" ]; then
        log "清理 Snap 旧版本..."
        snap list --all | grep disabled | awk '{print $1, $3}' | while read name revision; do
            snap remove "$name" --revision="$revision" > /dev/null 2>&1 || true
        done
        success "✅ Snap旧版本清理完成"
    else
        log "⏭️  无Snap旧版本需要清理"
    fi
else
    log "⏭️  Snap未安装，跳过"
fi

# ============ WSL 特定清理 ============
echo -e "\n${YELLOW}=== WSL 特定清理 ===${NC}"

# 清理 WSL 临时发行版文件（如果存在）
WSL_TEMP_DIR="/var/tmp/wsl"
if [ -d "$WSL_TEMP_DIR" ]; then
    clean_dir "$WSL_TEMP_DIR" "WSL临时文件"
fi

# 清理旧日志文件
find /var/log -type f -name "*.gz" -delete 2>/dev/null || true
find /var/log -type f -name "*.old" -delete 2>/dev/null || true
find /var/log -type f -name "*.1" -delete 2>/dev/null || true
log "✅ 旧日志文件已清理"

# ============ 收尾 ============
echo -e "\n${PURPLE}========================================${NC}"

sync

# 重新计算根分区变化
ROOT_AFTER=$(df -B1 / | tail -1 | awk '{print $3}')
ROOT_FREED=$((ROOT_BEFORE - ROOT_AFTER))

success "🎉 清理完成！"
echo -e "${GREEN}📊 统计的释放空间: $(human_readable $TOTAL_FREED)${NC}"

# 显示当前磁盘状态
echo -e "${BLUE}💾 当前磁盘状态:${NC}"
df -h / | tail -1 | awk '{printf "   已用: %s / %s (可用: %s, 使用率: %s)\n", $3, $2, $4, $5}'

echo -e "${PURPLE}========================================${NC}"
