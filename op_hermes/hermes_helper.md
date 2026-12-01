# Hermes Agent 运维助手

本文档总结 hermes-agent 的日常运维操作要点，基于官方文档整理。

---

## 目录

- [安装](#安装)
- [配置管理](#配置管理)
- [Docker 部署](#docker-部署)
- [网关与消息平台](#网关与消息平台)
- [安全机制](#安全机制)
- [更新与回滚](#更新与回滚)
- [故障排查](#故障排查)

---

## 安装

```bash
curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash
source ~/.bashrc
hermes
```

## 初始化配置

```bash
hermes setup            # 选完整配置向导
hermes gateway install  # 安装网关
hermes model            # 选择 LLM 提供者和模型
hermes tools            # 配置启用的工具
hermes doctor           # 诊断问题
```

## 快速命令参考

```bash
# 基础
hermes              # 启动交互式 CLI
hermes model        # 选择模型
hermes tools        # 配置工具
hermes config       # 查看配置
hermes doctor       # 诊断

# 网关
hermes gateway start    # 启动网关
hermes gateway stop    # 停止网关
hermes gateway status  # 查看状态

# 更新
hermes update          # 更新
hermes update --check   # 检查更新

# 配对
hermes pairing list
hermes pairing approve <platform> <code>
hermes pairing revoke <platform> <user_id>

hermes config edit     # Edit config file
hermes config set <key> <value>
hermes setup           # Run setup wizard

```

## Paths
Config:       /home/yg/.hermes/config.yaml
Secrets:      /home/yg/.hermes/.env
Install:      /home/yg/.hermes/hermes-agent
