#!/bin/bash

# Debian 镜像源切换菜单脚本
set -e

# 备份原文件
backup_sources() {
    if [ ! -f /etc/apt/sources.list.bak ]; then
        sudo cp /etc/apt/sources.list /etc/apt/sources.list.bak
        echo -e "\n已备份原 sources.list → sources.list.bak\n"
    fi
}

# 获取当前 Debian 版本代号
get_codename() {
    CODENAME=$(grep VERSION_CODENAME /etc/os-release | cut -d'=' -f2)
    if [ -z "$CODENAME" ]; then
        CODENAME=$(lsb_release -c | awk '{print $2}')
    fi
    echo "$CODENAME"
}

# 写入源
write_source() {
    local url="$1"
    local code=$(get_codename)

cat << EOF | sudo tee /etc/apt/sources.list
deb $url $code main contrib non-free non-free-firmware
deb $url $code-updates main contrib non-free non-free-firmware
deb $url $code-backports main contrib non-free non-free-firmware
deb-src $url $code main contrib non-free non-free-firmware

deb http://security.debian.org/debian-security $code-security main contrib non-free non-free-firmware
deb-src http://security.debian.org/debian-security $code-security main contrib non-free non-free-firmware
EOF
}

# 菜单
show_menu() {
    clear
    echo "====================================="
    echo "      Debian 镜像源切换工具"
    echo "====================================="
    echo " 当前 Debian 版本: $(get_codename)"
    echo "====================================="
    echo " 1. 官方源 (deb.debian.org)"
    echo " 2. 网易 163 镜像"
    echo " 3. 阿里云镜像"
    echo " 4. 清华大学镜像"
    echo " 5. 中科大镜像"
    echo " 6. 查看当前源"
    echo " 0. 退出"
    echo "====================================="
    read -p "请输入选项 [0-6]: " opt
}

# 主逻辑
while true; do
    show_menu
    case $opt in
        1)
            backup_sources
            write_source "https://deb.debian.org/debian"
            ;;
        2)
            backup_sources
            write_source "https://mirrors.163.com/debian"
            ;;
        3)
            backup_sources
            write_source "https://mirrors.aliyun.com/debian"
            ;;
        4)
            backup_sources
            write_source "https://mirrors.tuna.tsinghua.edu.cn/debian"
            ;;
        5)
            backup_sources
            write_source "https://mirrors.ustc.edu.cn/debian"
            ;;
        6)
            echo -e "\n==== 当前 sources.list ===="
            cat /etc/apt/sources.list
            echo -e "===========================\n"
            read -p "按回车继续..."
            continue
            ;;
        0)
            echo "退出脚本"
            exit 0
            ;;
        *)
            echo "输入错误，请重试"
            sleep 1
            continue
            ;;
    esac

    echo -e "\n更新 apt 缓存..."
    sudo apt update
    echo -e "\n切换完成！\n"
    read -p "按回车返回菜单..."
done
