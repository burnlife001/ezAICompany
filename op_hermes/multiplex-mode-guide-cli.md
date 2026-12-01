# Hermes Gateway 多路复用模式（Multiplex）CLI 操作指南

> 本文是 [multiplex-mode-guide.md](multiplex-mode-guide.md) 的 CLI 版本：全流程用 `hermes` 命令完成，不手动编辑任何配置文件。

## 概述

Hermes Gateway 支持两种运行模式：

| 模式 | 说明 | 适用场景 |
|------|------|----------|
| **per-profile（默认）** | 每个 profile 各自启动一个独立的 gateway 进程 | 单个 profile，或各 profile 使用完全不同的平台/凭证 |
| **multiplex** | 只在 `default` profile 启动一个 gateway，统一服务所有 profile | 多 agent / 多 profile 共用同一台主机 |

默认模式下，多个 profile 同时运行会出现：

- 两个 gateway 同时轮询同一个 bot token（Telegram/Discord/Slack 等）
- webhook 端口被重复绑定，启动失败
- `hermes gateway list` 显示多个进程，管理复杂

多路复用模式通过一个 default gateway 服务所有 profile，避免这些冲突。

## 准备：用 CLI 创建并配置多个 profile

`--profile <name>` 是全局参数，对几乎所有子命令生效——它会在命令分发前把 `HERMES_HOME` 切到目标 profile（`hermes_cli/main.py:_apply_profile_override`），所以 `config set`、`gateway setup` 等命令写的就是那个 profile 的配置。

### 1. 创建 profile

```bash
hermes profile create market --description "市场部助手，负责内容运营"

# 想继承现有 profile 的配置/skills 可以加克隆参数：
hermes profile create market --clone-from default   # 拷 config.yaml、.env、SOUL.md、skills
```

> 克隆会连同 `.env` 一起拷贝，里面的 bot 凭证会被两个 profile 共用——multiplex 模式下同一 token 归属两个 profile 会冲突（见 FAQ），克隆后务必重新配置凭证。

### 2. 配置每个 profile 的平台凭证（以飞书为例）

对每个 profile 跑一次交互式平台配置向导：

```bash
hermes --profile default gateway setup
hermes --profile market gateway setup
```

在向导中选择 Feishu，按提示填入 App ID / App Secret / 连接模式（websocket 推荐）/ home chat ID。向导会把 `FEISHU_APP_ID`、`FEISHU_APP_SECRET`、`FEISHU_DOMAIN`、`FEISHU_CONNECTION_MODE`、`FEISHU_HOME_CHANNEL` 写入**该 profile 自己的 `.env`**（`plugins/platforms/feishu/adapter.py:interactive_setup`），profile 之间互不影响。

> ⚠️ 不要用 `hermes config set FEISHU_APP_ID ...` 设置飞书凭证。`config set` 只把 `*_API_KEY` / `*_TOKEN` 结尾的键路由到 `.env`，`FEISHU_APP_ID` 会被错误地写进 `config.yaml`，而 gateway 只从 `.env` 读取它。飞书凭证要么走 `gateway setup` 向导，要么直接编辑该 profile 的 `.env`（路径可用 `hermes --profile market config env-path` 查看）。

### 3. 配置每个 profile 的模型等其他项

```bash
hermes --profile default config set model deepseek-v4-flash
hermes --profile market  config set model deepseek-v4-flash
```

`config set` 支持点号嵌套键（如 `tts.provider`），布尔值写 `true`/`false` 会自动转换。

### 4. 验证 profile 配置

```bash
hermes profile list                 # 所有 profile 一览
hermes profile show market          # 单个 profile 详情
hermes --profile market config      # 查看该 profile 的当前配置
hermes --profile market config path # 该 profile 的 config.yaml 路径
```

常用 profile 管理命令：

```bash
hermes profile use market           # 设置"粘性"默认 profile（之后可省略 --profile）
hermes profile rename old new
hermes profile delete market -y
hermes profile export market -o market.tar.gz
hermes profile import market.tar.gz
```

## 启用多路复用

### 方法一：CLI（推荐，本地长期生效）

在 `default` profile 上执行：

```bash
hermes --profile default config set gateway.multiplex_profiles true
# default 是默认 profile，通常也可省略 --profile：
hermes config set gateway.multiplex_profiles true
```

该命令会写入 default profile 的 `config.yaml`：

```yaml
gateway:
  multiplex_profiles: true
```

顶层写法（`hermes config set multiplex_profiles true`）效果相同。

### 方法二：环境变量（容器/托管部署推荐）

```bash
export GATEWAY_MULTIPLEX_PROFILES=true
```

优先级：`GATEWAY_MULTIPLEX_PROFILES` 环境变量 > `config.yaml` > 默认值 `false`。

> 空白或无法识别的环境变量值会被忽略，不会覆盖 config.yaml 中的配置。

## 启动与停止

### 启动 multiplex gateway

 multiplex 模式只需要启动 default profile 的 gateway：

```bash
hermes --profile default gateway run
# 或默认就是 default profile
hermes gateway run
```

启动后，gateway 会自动为每个非 active profile 拉起对应的平台适配器（`gateway/run.py:_start_secondary_profile_adapters`），所有 inbound 消息都汇总到 default gateway。

### 停止

```bash
hermes --profile default gateway stop
```

这会停止整个 multiplex gateway，所有 profile 的 inbound 服务一起下线。

### 禁止单独启动 named-profile gateway

当 multiplex 已运行时，再启动某个 named profile 的 gateway 会被拒绝：

```bash
hermes --profile coder gateway run
# 错误：The default gateway is running as a profile multiplexer and already serves profile 'coder'.
```

这是为了防止“两个 poller 抢同一个 bot token、端口冲突”。如果确实需要强制启动，加 `--force`：

```bash
hermes --profile coder gateway run --force
```

但不推荐在 multiplex 运行时这样做。

## 查看运行状态

### 命令行

```bash
hermes gateway list
```

输出示例（multiplex 模式）：

```text
Gateways:
  ✓ default (current) — PID 12345
  ✗ coder             — served by default (multiplex)
  ✗ work              — served by default (multiplex)
```

> 实际输出中 secondary profile 仍可能显示 `✗ not running`，因为它们的 inbound 由 default gateway 服务，自身没有独立进程。

### Web / API 状态

`hermes_cli/web_server.py:_collect_profile_gateway_topology` 会返回更精确的结构：

```json
{
  "profiles": ["default", "coder", "work"],
  "gateway_mode": "multiplex",
  "gateways": [
    {
      "profile": "default",
      "ports": {"webhook": 8080},
      "served_profiles": ["default", "coder", "work"]
    }
  ]
}
```

`gateway_mode` 有四种取值：

- `multiplex`：default gateway 服务多个 profile
- `single`：只有一个 gateway 在跑
- `multiple`：多个独立的 per-profile gateway
- `none`：没有运行中的 gateway

## Profile 隔离

multiplex 模式下，每个 profile 的配置、凭证、skills 仍然是隔离的：

- 消息进入时会根据来源 profile 打上 `source.profile` 标记
- session key 按 profile 做命名空间隔离（不同 profile 的相同 chat_id 不会冲突）
- 每个 profile 的平台适配器在各自的 `HERMES_HOME` + secret scope 下初始化
- 每个 profile 有独立的 `PairingStore`，授权白名单互不干扰

但以下资源是 default gateway 统一管理的：

- webhook 监听端口
- 平台轮询连接
- 进程 PID 文件

## 迁移：从 per-profile 切换到 multiplex

1. **停止所有 profile 的 gateway**

   ```bash
   hermes gateway list
   hermes --profile <name> gateway stop   # 对每个 running 的 profile 执行
   ```

2. **只在 default profile 开启 multiplex**

   ```bash
   hermes config set gateway.multiplex_profiles true
   ```

3. **启动 default gateway**

   ```bash
   hermes gateway run
   ```

4. **验证**

   ```bash
   hermes gateway list
   # 检查 served_profiles 是否包含所有目标 profile
   ```

## 常见问题

### 为什么 secondary profile 的 gateway 启动不了？

multiplex 模式下不需要、也不应该单独启动 named-profile gateway。所有 inbound 已经由 default gateway 处理。

### 同一个 bot token 能被多个 profile 用吗？

不能。`gateway/run.py:_start_secondary_profile_adapters` 会检测 credential fingerprint 冲突：如果两个 profile 配置了一样的 bot token，启动会报错。每个 bot 身份只能归属一个 profile。

### 我可以只让部分 profile 走 multiplex 吗？

不能。multiplex 是一个全局开关：开启后，default gateway 会服务主机上所有 profile。

### 关闭 multiplex 回到 per-profile

```bash
hermes --profile default gateway stop
hermes config set gateway.multiplex_profiles false
unset GATEWAY_MULTIPLEX_PROFILES        # 如果设过环境变量
# 然后按需要逐个启动各 profile 的 gateway：
hermes --profile <name> gateway run
```

### 调试启动失败

查看 default profile 的 gateway 日志，重点搜索：

- `Failed to start adapters for profile '<name>'`
- `MultiplexConfigError`
- credential fingerprint 冲突提示

## 推荐配置

多 agent 场景建议统一使用 multiplex，全部通过 CLI 完成：

```bash
# default profile 上开启 multiplex
hermes config set gateway.multiplex_profiles true

# 可选：限制并发会话数，防止多 profile 叠加后资源爆炸
hermes config set gateway.max_concurrent_sessions 50
```

容器/托管部署推荐通过环境变量强制开启：

```yaml
# docker-compose.yaml
environment:
  - GATEWAY_MULTIPLEX_PROFILES=true
```

## 参考代码

- `gateway/config.py:755` — `multiplex_profiles` 配置项
- `gateway/config.py:48` — `GATEWAY_MULTIPLEX_PROFILES` 环境变量解析
- `gateway/run.py:8475` — `_start_secondary_profile_adapters`
- `hermes_cli/gateway.py:4514` — `_guard_named_profile_under_multiplexer`
- `hermes_cli/gateway.py:1416` — `hermes gateway list`
- `hermes_cli/web_server.py:2472` — `_collect_profile_gateway_topology`
- `hermes_cli/subcommands/profile.py` — `hermes profile` 子命令（create/use/show/delete/rename/export/import）
- `hermes_cli/config.py:8100` — `set_config_value`（`hermes config set` 的实现）
- `hermes_cli/main.py:355` — `_apply_profile_override`（`--profile` 全局参数的实现）
- `plugins/platforms/feishu/adapter.py:5455` — `interactive_setup`（`hermes gateway setup` 的飞书向导）

|职位|profile|是否命名 profile|飞书应用名称|App ID|App Secret|home_ch_id|model|
|---|---|---|---|---|---|---|---|
|经理|main|否|ez390_hermes_main老策|cli_***|**|oc_***|deepseek-v4-flash|
|市场|market|是|ez390_hermes_market老销|cli_***|**|oc_***|deepseek-v4-flash|

上表对应的完整 CLI 配置流程（`main` 即 default profile）：

```bash
# 1. 创建 market profile
hermes profile create market --description "市场部助手"

# 2. 分别配置两个 profile 的飞书（向导中填入各自 App ID/Secret 和 home_ch_id）
hermes --profile default gateway setup   # 经理 bot: ez390_hermes_main
hermes --profile market  gateway setup   # 市场 bot: ez390_hermes_market

# 3. 设置模型
hermes --profile default config set model deepseek-v4-flash
hermes --profile market  config set model deepseek-v4-flash

# 4. 开启 multiplex 并启动（只需启动 default）
hermes config set gateway.multiplex_profiles true
hermes gateway run

# 5. 验证
hermes gateway list   # market 应显示 served by default (multiplex)
```
