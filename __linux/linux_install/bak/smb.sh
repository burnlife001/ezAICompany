#!/bin/bash
# ****************************************************************************
ubuntuUser="yg"       # 你的Ubuntu用户名
smbPath="$HOME/$ubuntuUser/ubuntuDir"  # 共享目录路径
# ****************************************************************************
# 更新系统
sudo apt upgrade -y
sudo apt install -y samba
mkdir -p $smbPath
sudo cp /etc/samba/smb.conf /etc/samba/smb.conf.bak
sudo bash -c "cat >> /etc/samba/smb.conf << EOF
[ubuntuDir]
   path = $smbPath
   browseable = yes
   read only = no
   valid users = $ubuntuUser
EOF"
# 设置Samba密码（必须，否则无法登录）
sudo smbpasswd -a $ubuntuUser
sudo ufw allow samba
sudo systemctl restart smbd nmbd
echo "Samba配置完成"
# ****************************************************************************
echo "SSH连接：ssh $ubuntuUser@$(hostname -I | awk '{print $1}')"
echo "Samba共享：\\\\$(hostname -I | awk '{print $1}')\\$smbPath"
# ****************************************************************************
# 修改Samba配置，重启SMB服务
# sudo nano /etc/samba/smb.conf
# sudo systemctl restart smbd nmbd
