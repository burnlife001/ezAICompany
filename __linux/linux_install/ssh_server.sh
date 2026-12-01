#!/bin/bash
# ****************************************************************************
ubuntuUser="yg"       # 你的Ubuntu用户名
# ****************************************************************************
sudo apt upgrade -y
sudo apt install -y openssh-server
sudo ufw allow 22/tcp
sudo systemctl enable --now ssh
sudo systemctl start ssh
# ****************************************************************************
echo "SSH连接：ssh $ubuntuUser@$(hostname -I | awk '{print $1}')"
