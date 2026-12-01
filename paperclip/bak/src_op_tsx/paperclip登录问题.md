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
