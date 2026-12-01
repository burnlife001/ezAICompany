# Paperclip 任务阻塞:acpx_turn_failed - Authentication required

日期:2026-08-15

## 现象

Paperclip 任务 YG-1(e2e 测试)被系统自动标记为 `blocked`,负责 agent「策总」连续 4 次 run 全部失败(exit_code=1,每次仅存活约 1.5 秒)。系统评论:

> `acpx_turn_failed` - Authentication required. Moving it to `blocked` so it is visible for intervention.

运行日志关键行:

```json
{"type":"acpx.error","summary":"failed","stopReason":"Authentication required","message":"Authentication required"}
```

## 环境

- 运行实例 = 源码目录直接启动(tsx dev 模式):`E:\__work\__github\__cc_opc\01.paperclip`
- 版本:canary v2026.612.0-canary.10-503-ge8415ca94,分支 feature/burnlife001
- 数据目录:`E:\__work\__paperclip\app\data\instances\default`
- agent 认证方式:不登录,靠 `~/.claude/settings.json` 的 `env` 块提供 `ANTHROPIC_BASE_URL=https://api.kimi.com/coding/` + `ANTHROPIC_AUTH_TOKEN=sk-kimi-...`
- 本机 claude CLI:2.1.117;paperclip 内置 SDK 捆绑 CLI:2.1.207

## 根因

paperclip 的 acpx 引擎(patched `acpx@0.12.0`)在 spawn claude ACP agent 时**默认隔离 user settings**:

`acpx/dist/live-checkpoint-ClPCSdrW.js`:

```js
const CLAUDE_CODE_DEFAULT_SETTING_SOURCES = ["project", "local"];  // 不含 "user"

function resolveClaudeCodeSettingSources(env = process.env) {
  if (env.ACPX_CLAUDE_INCLUDE_USER_SETTINGS?.trim() === "1")
    return ["user", ...CLAUDE_CODE_DEFAULT_SETTING_SOURCES];
  return [...CLAUDE_CODE_DEFAULT_SETTING_SOURCES];
}
```

- acpx 检测到 agent 是 `claude-agent-acp` 时传 `isolateUserSettings=true`,在 `session/new` 的 `_meta.claudeCode.options.settingSources = ["project","local"]`
- 该值在 claude-agent-acp 里 spread 顺序靠后,覆盖了它自己默认的 `["user","project","local"]`
- 结果:`~/.claude/settings.json` 不被加载 → kimi 凭据缺失 → CLI 认为未登录 → SDK 产出 "Please run /login" 合成消息 → ACP 转成 `AUTH_REQUIRED`

调用链:

```
paperclip server (claude_local adapter)
  → packages/adapter-utils/src/acpx-engine/execute.ts  buildRuntime / ensureSession
  → acpx createAcpRuntime.ensureSession(sessionOptions.env)
  → spawn @agentclientprotocol/claude-agent-acp@0.59.0
  → Claude Agent SDK(settingSources 被覆盖为 project+local)
  → claude.exe → 未找到凭据 → "Please run /login"
```

## 实验验证

| 场景 | 结果 |
|---|---|
| 干净 env 直接跑 claude.exe(2.1.207 / 2.1.117) | ✅ 成功(CLI 自读 settings.json) |
| 干净 env 走 SDK query(settingSources 含 user) | ✅ 成功 |
| 干净 env 走 acpx ACP 链(与 paperclip 同构) | ❌ 复现 Authentication required |
| 同上 + `ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1` | ✅ 成功,且 1M context 生效(user settings 确已加载) |

## 修复方案

1. **全局开关(已验证,已落地)**:启动 paperclip server 时设置 `ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1`,需重启 paperclip 进程。
   - 已于 2026-08-15 落地:**启动路径已统一**——所有 server 启动都走 `paperclip-daemon-src.ps1`(唯一 ProcessStartInfo 启动点,内含该环境变量);`paperclip-src-win.ps1` 的 `Start-PaperclipServer` 改为调用 daemon 脚本(`-NoWait`),不再自己拼装启动参数。
2. **按 agent 注入(备选,未采用)**:在 agent 的 `adapter_config.env` 中配置 `ANTHROPIC_AUTH_TOKEN` + `ANTHROPIC_BASE_URL`(sessionEnv 会透传进 SDK 进程),更隔离但需逐 agent 配置。

修复后将 YG-1 状态从 `blocked` 恢复为 `in_progress`(可用 paperclip-task-op skill)。

## 上游 issue 调查(2026-08-15)

**该隔离是 acpx 上游的故意设计,不会被"修复",官方解法是 opt-in 开关。**

- **openclaw/acpx PR #384**(2026-06-16 merged)`fix(claude): isolate ACP sessions from user settings`——引入 `settingSources: ["project","local"]` 隔离,原因:全局 Telegram 插件会在 acpx 会话里启动并与已有 bot poller 冲突(fixes openclaw/acpx#361)。`ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1` 是官方提供的显式 opt-in。
- acpx 最新版 v0.13.0(2026-07-27)仍保持此行为,未回退。
- **paperclipai/paperclip issue #6483**(OPEN,未解决):反映同一问题的另一面——claude_local 下 `~/.claude/settings.json` 不加载(user hooks 失效)。
- paperclipai/paperclip PR #6862(2026-06-17 **CLOSED 未合并**):曾尝试给 claude_local 加 `--setting-sources=user`,被关闭。
- paperclipai/paperclip PR #9238(2026-07-09 merged)`Make ACP the default engine for local adapters`——ACP 成为默认引擎后,此隔离影响面扩大,这解释了"以前不需要认证"。

结论:不是 bug 待修,而是上游设计变更 + paperclip 侧适配滞后(#6483 仍 open)。本地解法即上述两个修复方案。

## 备注

- 本次排查时 run 日志显示 "effective run configuration changed: adapter config, model profile, workspace config",说明会话指纹刚变过——以前的运行路径没有这层隔离,所以"以前不需要认证"。

---

# Paperclip v2026.916.0:managedAiConnection 绕过本地 settings.json(调查 + 方案A 实测)

日期:2026-09-18 ~ 09-19

## 现象

- v2026.831.0(08-28)claude code 走本地 `~/.claude/settings.json` 可用;v2026.916.0(09-15,最新稳定)不行。
- 目标:让最新稳定版恢复本地 settings.json 支持,优先零代码方案(方案A)。

## 根因:新版引入托管连接,绑定后四处绕开本地配置

`managedAiConnection`(Provider vault 托管连接)是 v2026.916.0 全新概念,v2026.831.0 中零引用。agent 绑定后:

| 行为 | 位置(v2026.916.0) |
|---|---|
| config seed 来源从 `prepareClaudeConfigSeed`(复制本地 `~/.claude/settings.json`+CLAUDE.md)改为托管连接的 `CLAUDE_CONFIG_DIR` | `packages/adapters/claude-local/src/server/claude-config.ts:304`、`execute.ts:608`、`acp.ts:271` |
| 追加 `--setting-sources user`,Claude 只读重映射后托管目录里的 settings | `execute.ts:885`、`acp.ts:631`、`test.ts:355` |
| `considerHostEnv = !remote && !managedAiConnection` → 宿主 env(ANTHROPIC_BASE_URL 等)不再注入 | `test.ts:181`、`acp.ts:771` |
| server 侧 `stripAiAuthBindings` 清空子进程 auth env;`assertManagedAiProjectAuth` 主动拒绝含 apiKeyHelper/ANTHROPIC_AUTH_TOKEN 的 settings 和 `--settings` 类 extraArgs | `server/src/services/ai-connection-runtime.ts` |

附带变化:engine 默认值从"ACP 优先 + CLI 兜底"改为"仅 ACP,不可用即报 `adapter_engine_unavailable`"(`config-schema.ts` / `acp.ts` / `test.ts`)。本机实测 ACP 可用(Node v24.15.0 + adapter 自带 `claude-agent-acp`),此变化对本机无影响;ACP 不可用的机器需显式 `engine=cli`。

**未绑定托管连接的纯本地 run,两个版本行为一致**(claude 原生读 `~/.claude/settings.json`)。绑定的唯一入口是 `agent.runtimeConfig.aiConnection`(可选字段,`server/src/routes/agents.ts:3699`;`server/src/services/heartbeat.ts:20874` 仅在存在时注入)。雇佣继承:manager 无绑定则新 hire 不继承(`agents.ts:2424-2428`)。

## 实测(方案A 验证,2026-09-18)

方法:建 worktree `01.paperclip-v9160`(detached @v2026.916.0,`pnpm install` 34s),在 `packages/adapters/claude-local` 内用 vitest 直接调 adapter `testEnvironment`,探针进程剥离 `ANTHROPIC_*`/`CLAUDE_*` 继承 env(模拟干净 server 进程),对本机真实 `~/.claude` 跑三个对照:

| 用例 | 配置 | 结果 |
|---|---|---|
| A | `engine=cli`,无绑定 | **pass** — `claude_hello_probe_passed`,真实中继认证回合成功 |
| B | engine 默认(auto),无绑定 | **pass** — 自动选 ACP;结构性通过(ACP 测试通道不跑 hello 回合) |
| C | `managedAiConnection` + 空 `CLAUDE_CONFIG_DIR` | **复现故障** — `claude_hello_probe_auth_required`,完全绕过本地 settings.json |

## 结论:v2026.916.0 零代码可用配方

1. **agent 不绑定 AI connection**。也不要走 "Connect account":它走 `readClaudeToken` 要求 credentials 文件/keychain,本机无 `.credentials.json` 必报 "Could not verify the local subscription";api_key 型连接不带 `ANTHROPIC_BASE_URL`,会把中继 token 打到官方端点——托管连接与本机 settings.json 中继认证根本不相容。
2. **保留 daemon 启动脚本里的 `ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1`**(见 2026-08-15 记录):ACP 通道隔离 user settings 的行为在 v2026.916.0 内置 patched `acpx@0.13.1` 中依然存在(`CLAUDE_CODE_DEFAULT_SETTING_SOURCES = ["project","local"]`,opt-in 变量仍在 dist 中),`paperclip-daemon-src.ps1` 中该变量已确认存在。
3. `engine=cli` 可整体绕过 ACP 隔离(用例 A 已实测);默认 auto 走 ACP 时靠第 2 条。

## 分支/同步调查(feature/burnlife001)

- 本地仅 `master`(停滞在 2026-06-15)与 `feature/burnlife001`。后者 reflog 只有 reset-to-tag 操作:8/15→v2026.722.0、9/6→v2026.831.1、9/18 在 v2026.916.0/831.1/831.0 间多次切换 + 一次 rebase abort。tip 与 v2026.831.0 逐字节相同,**无任何自定义 commit,无 stash**。
- 所谓"auth 跳过机制的代码"并非分支上的 commit,而是本目录 `paperclip-daemon-src.ps1` 里的 `ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1`(2026-08-15 落地的启动脚本修复)。
- 建议:`feature/burnlife001` 保持纯上游跟踪;若将来需要补丁(方案B:`inheritLocalClaudeSettings` 开关,涉及 execute.ts / acp.ts / test.ts / claude-config.ts / ai-connection-runtime.ts 5 个文件),放独立 `local/*` 分支基于 tag rebase。
- worktree `E:\__work\__github\__cc_opc\01.paperclip-v9160`(detached @v2026.916.0,依赖已装)保留备用。
