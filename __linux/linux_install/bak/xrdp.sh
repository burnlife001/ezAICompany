#!/bin/bash
# XRDP + XFCE4 远程桌面配置脚本（注意只运行一次）

# 1. 安装 dbus-x11（解决 dbus-launch 错误）
sudo apt update
sudo apt install dbus-x11 -y

# 2. 配置 xrdp 使用 XFCE4 桌面环境
# 创建用户 ~/.xsession 文件
echo 'exec startxfce4' > ~/.xsession
chmod +x ~/.xsession
# 配置 /etc/xrdp/startwm.sh 使用 exec startxfce4格式
echo '#!/bin/sh
# xrdp X session start script - 放在最开头
unset DBUS_SESSION_BUS_ADDRESS
unset XDG_RUNTIME_DIR
export XAUTHORITY=$HOME/.Xauthority
exec startxfce4' | sudo tee /etc/xrdp/startwm.sh

sudo chmod +x /etc/xrdp/startwm.sh

# 3. 重启 xrdp 服务
sudo systemctl restart xrdp
sudo systemctl enable xrdp

echo "XRDP + XFCE4 配置完成！请使用 RDP 客户端连接。"
