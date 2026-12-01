## 安全检查
-开启防火墙和端口：
22 (SSH/SCP) — 0.0.0.0（对外）
OpenClaw — 实际端口是 18789/18791，已绑定 127.0.0.1（天然只本地访问）
🔓 SSH — 全网开放（你可能需要从外面连）
🔒 Samba-139 — 仅 192.168.1.0/24
🔒 RDP-3389 — 仅 192.168.1.0/24


- hosts.deny - ALL: ALL
- hosts allow — 仅 192.168.1.10 和 127.0.0.1 可访问
- 禁用SMBv1  — min protocol = SMB2
- 强制签名 — server signing = required
- 禁用旧版NTLM认证 — ntlm auth = no
- sudoers — sudo 权限all改成yg
- 禁用SSH Root 登录
- 禁用SSH 空密码登录
- 禁用CUPS/telnet/rsyncd
- Samba用复杂密码
- 安装AIDE 入侵检测
- 启用sudo 日志

