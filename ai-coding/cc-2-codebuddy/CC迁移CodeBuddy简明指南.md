# CC → CodeBuddy 迁移简明指南

> 2026-11-01　|　配套脚本：`sync_codebuddy.ps1`（项目级）、`sync_codebuddy_user.ps1`（用户级）

## 核心原则

规则源只有一份（`~/.claude`），CodeBuddy 侧全部用符号链接暴露，改源即生效。

## 目录对照

| 内容 | Claude Code | CodeBuddy | 同步方式 |
|---|---|---|---|
| 全局规则 | `~/.claude/CLAUDE.md` | `~/.codebuddy/CODEBUDDY.md` | 文件链接（CN 版目标为 `~/.codebuddycn`） |
| 项目规则 | `.claude/CLAUDE.md` | `.codebuddy/CODEBUDDY.md` + `rules/*.md` | 见下方规则摊平 |
| hooks 脚本 | `~/.claude/hooks/` | `~/.codebuddy/hooks/` | 目录链接 |
| hooks 配置 | `settings.json` | `settings.json`（同名字段直接搬） | 复制后改 3 处（见下） |
| skills | `~/.claude/skills/` | `~/.codebuddy/skills/` | 目录链接 |
| 项目其他配置 | `.claude/` | `.codebuddy/` | 整目录镜像链接 |

## 规则摊平（关键步骤）

CodeBuddy **不展开 `@` 导入**，必须把 CLAUDE.md 里的 `@路径` 引用摊平成独立规则文件：

```
.codebuddy/rules/
  00.global_claude.md   → ~/.claude/CLAUDE.md
  01.project_claude.md  → .claude/CLAUDE.md
  02.xxx.md             → 项目 CLAUDE.md 的 @ 导入（依次编号）
```

规则只在**会话开始时注入**，改完源文件要**新开会话**生效。解析 `@` 时跳过代码块内的行。

## hooks 迁移 3 处必改

| # | 改动 | 说明 |
|---|---|---|
| 1 | `CLAUDE_PROJECT_DIR` → `CODEBUDDY_PROJECT_DIR` | Skill 内用 `CODEBUDDY_SKILL_DIR` |
| 2 | 去重检查 | CodeBuddy 用户级 + 项目级 hooks 同事件**合并并行执行**（CC 是项目覆盖用户），重复配置会触发两次 |
| 3 | Windows 下命令走 Git Bash | `.ps1` 脚本不能直接当 hook 命令 |

可选：Agent/Skill frontmatter 里的 `hooks` 字段默认禁用，需要时开 `allowUntrustedFrontmatterHooks: true`；排障先确认 `disableAllHooks` 没开。

## 自检清单

- [ ] `.codebuddy/rules/*.md` 每个链接能读出首行（脚本自检已覆盖）
- [ ] 新开会话后规则生效
- [ ] 同事件 hook 只触发一次
- [ ] `/hooks` 面板里 User settings 与项目配置都符合预期
