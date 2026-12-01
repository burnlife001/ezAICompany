# CC → Trae CN 迁移简明指南

> 2026-11-01　|　可仿照 `sync_codebuddy.ps1` / `sync_codebuddy_user.ps1` 改造

## 核心原则

规则源一份（`.claude`），Trae 侧用链接暴露；**SOLO 与 Agent 是两个体系**，可靠共享面是项目根 `CLAUDE.md`（两边开读取开关）。

## 目录对照

| 内容 | Claude Code | Trae CN | 备注 |
|---|---|---|---|
| 全局规则 | `~/.claude/CLAUDE.md` | `~/.trae-cn/user_rules/`（**目录**） | 挂链接；勿指 IDE 内部配置路径（版本更新会变） |
| 项目规则 | `.claude/CLAUDE.md` | `.trae/rules/` 或项目根 `CLAUDE.md` | 根文件方式对 IDE + SOLO 都有效，推荐 |
| hooks | `settings.json` | `~/.trae-cn/hooks.json` + `.trae/hooks.json` | 格式相同，**matcher 里 `Bash` 改 `RunCommand`**（或 `.*`） |
| skills（项目） | `.claude/skills/` | `.trae/skills/`（两版同名，优先级高）；`.agents/skills/`（需开"启用 .agents 技能目录"开关） | 逐个技能文件夹链接，不链接整个目录 |
| skills（用户） | `~/.claude/skills/` | `~/.trae-cn/skills/` | `~/.agents/skills` Trae 不读 |

> Trae CN 用户级目录 = `~/.trae-cn`（`product.json` 的 `dataFolderName`），内部可能是指向别处的 junction。
> 用户级规则 = `~/.trae-cn/user_rules/`（递归扫 `.md`，见 Trae 源码 `MultiRuleService.getUserRules`），另有兼容用的单文件 `~/.trae-cn/user_rules.md`。
> Trae CN 直接读 `~/.claude/settings.json` 的 hooks，无需同步（见 `HOOKS-TRAE-CN-FIX.md`）。

## 同步脚本

| 脚本 | 层级 | 作用 |
|---|---|---|
| `sync_traecn.ps1` | 项目级 | `.claude` → `.trae`，规则挂 `.trae/rules/`，技能整体链接 |
| `sync_traecn_user.ps1` | 用户级 | `~/.claude` → `~/.trae-cn`：`user_rules/`（全局规则 + `@` 导入）、`skills/`（逐技能 junction，链接名取 frontmatter `name`）、`commands/` |

两个脚本都是「挂链接不复制」，改源文件即生效；重复跑幂等。结束时停在回车页，便于看结果。

## 规则迁移 3 个硬约束

| 约束 | 处理 |
|---|---|
| `@` 导入不展开 | 沿用摊平逻辑：`00-*.md` 依次编号 |
| 项目规则文件名仅允许小写字母+数字+连字符 | `00.global_claude.md` → `00-global-claude.md` |
| 单条 rule 超 3000 token 静默裁剪 | 加字符数粗检（≈ token × 4），超了拆文件 |

## skills 排障（按顺序）

1. 目录：项目级只认 `.trae/skills/` 或开了开关的 `.agents/skills/`
2. 结构：`<技能名>/SKILL.md` 一级子目录，只扫一级不递归
3. 链接：逐个技能文件夹链接，套链接扫不到
4. **frontmatter 严格审查（实测确认的最大坑）**：识别不到时，**问一下 agent，让它过一遍 skill 列表**确认加载情况
   - 文件名全大写 `SKILL.md`；UTF-8 **无 BOM**；第一行即 `---`
   - `name`：kebab-case，**与文件夹名完全一致**
   - `description`：必填非空；只认 name/description 两字段，CC 扩展字段被忽略
5. 完全退出 Trae 重开，新开对话
6. 设置 → 技能与命令：看不到 = 前 5 步未过
7. 模式：Skills 主要在 SOLO 模式可用；slash 可见 ≠ 对话可调，不行就显式说"请调用 xxx 技能"
8. 环境：TraeWork 云端只收 zip/.skill 上传且调不到本地技能，本地任务切"本地"

## hook 弹「选择应用以打开」

Trae CN 用 PowerShell 执行 `settings.json` 里的 hook 命令，无扩展名的 bash 脚本会走 ShellExecute 而弹窗卡死——解决方式是为每个 bash hook 加同名 `.cmd` 包装（内容为 `"C:\Program Files\Git\bin\bash.exe" "%~dp0<脚本名>"`，CRLF + ASCII）并把 hook 命令改成 `.cmd` 路径。

## 自检清单

- [ ] 项目根 `CLAUDE.md` 链接就位，IDE 与 SOLO 的读取开关都开
- [ ] `.trae/rules/` 文件名合法、单条 < 3000 token
- [ ] `hooks.json` 中无残留 `"Bash"` matcher
- [ ] agent 能列出全部技能；slash 与 SOLO 模式各验证一次
