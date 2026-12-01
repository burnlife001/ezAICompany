# SMB 共享配置总结 (2026-03-26)

## 问题描述
Windows 无法访问 `\\192.168.1.9` 的 Samba 共享，两边防火墙均未开启。

## 排查过程

1. **确认 Ubuntu 服务状态**
   - `smbd` 服务运行正常，端口 139/445 监听中
   - `ping 192.168.1.9` 互通正常

2. **发现配置问题**
   - 原有的 `ubuntuDir` 共享 `path` 为空，导致共享不可用
   - Samba 用户 `yg` 未创建

3. **修复措施**

   ### 新增两个共享配置
   ```
   [__work]
      path = /data/__work
      browseable = yes
      read only = no
      valid users = yg

   [.openclaw]
      path = /home/yg/.openclaw
      browseable = yes
      read only = no
      valid users = yg
   ```

   ### 创建 Samba 用户密码
   ```bash
   sudo smbpasswd -a yg
   ```

   ### 调整全局配置 (SMB 协议/签名)
   ```
   [global]
      max protocol = SMB3
      min protocol = SMB2
      server signing = required
      ntlm auth = ntlmv1-permitted
   ```

   ### 重启服务
   ```bash
   sudo systemctl restart smbd
   ```

## 最终解决方案
（在用户侧完成，细节待补充）

## 常用命令

| 用途 | 命令 |
|------|------|
| 查看 Samba 配置 | `testparm -s` |
| 重启服务 | `sudo systemctl restart smbd` |
| 查看状态 | `sudo systemctl status smbd` |
| 添加用户 | `sudo smbpasswd -a <user>` |
| 检查端口 | `sudo ss -tlnp \| grep -E '445\|139'` |
| 查看日志 | `sudo tail -f /var/log/samba/log.smbd` |

## 注意事项
- 共享路径必须存在且有权限
- `valid users` 需要与系统用户匹配
- Windows 11 默认要求 SMB 签名，需在 Samba 侧开启
