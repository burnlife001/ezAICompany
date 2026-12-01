# Paperclip 最佳实践

## CLI 正名

`paperclipai`，不是 `paperclip`。后者是另一个同名视觉工具。

```bash
npx paperclipai onboard --yes          # 快速初始化
npx paperclipai db:backup              # 手动备份数据库
npx paperclipai doctor --fix           # 诊断并自动修复
npx paperclipai configure --section database  # 修改配置
```

## 常用 CLI 命令

| 命令 | 用途 |
|------|------|
| `paperclipai run` | 一键启动（自动 onboard + doctor + 启动服务） |
| `paperclipai db:backup --dir <path>` | 备份到指定目录 |
| `paperclipai doctor --fix` | 诊断 + 自动修复配置问题 |
| `paperclipai configure --section <section>` | 修改 storage/database/secrets 配置 |
| `paperclipai issue list --company-id <id>` | 列出 issues |
| `paperclipai issue update <id> --status done` | 更新 issue 状态 |
| `paperclipai worktree:make <name>` | 创建隔离的 git worktree 实例 |
| `paperclipai heartbeat` | Heartbeat 管理 |
| `paperclipai company` | 公司操作 |
| `paperclipai agent` | Agent 操作 |
| `paperclipai approval` | 审批操作 |
| `paperclipai dashboard` | 仪表盘摘要 |
| `paperclipai routines` | 本地 routine 维护 |
| `paperclipai feedback` | 检查导出本地 feedback 追踪 |
| `paperclipai secrets` | Secret 声明和 provider 操作 |
| `paperclipai env-lab` | 确定性本地环境 fixtures |
| `paperclipai plugin` | 插件生命周期管理 |
| `paperclipai auth` | 认证和引导工具 |

## Agent 管理最佳实践

1. **按角色分配模型能力** — CEO 用更强模型做规划推理，Engineer/QA 用 Sonnet 处理明确任务
2. **职责隔离** — 每个 agent 只负责自己领域的事，混合职责会快速降低产出质量
3. **能力收敛** — CEO 只给 `read_file`/`write_file`，不给终端执行权限
4. **预算硬止损** — 设置月度预算，到达上限立即停止，防止成本失控
5. **Heartbeat 间隔** — 大多数项目 `30m` 合适；快速迭代用 `5m`；低频用 `2h`
6. **并发控制** — 设置 `max_concurrent_agents`（如 2），防止 CEO 在 Engineer 干活时又开新任务

## Agent 指令设计要点

7. **文件握手协议** — Agent 间通过共享文件传递任务状态（CEO → Engineer → QA），全程可调试
8. **锁文件防重** — 用 `skip_if_file_exists: ./tasks/task.lock` 防止 CEO 在中途启动新周期
9. **QA 必须做门禁** — 任何任务标记完成前，QA 必须跑过检查
10. **失败写错误日志** — 指示 agent 在遇到不可恢复错误时把失败详情写入 `/tasks/errors.md` 后干净退出

## 上下文防退化

11. **定期压缩** — 每完成 5 个任务，让 CEO 把已完成工作总结成紧凑 changelog，截断旧 backlog 条目
12. **Backlog 结构** — 使用 TODO/IN PROGRESS/DONE 三段式，保持文件简洁

## Agent 指令（HEARTBEAT.md / AGENTS.md）设计规则

13. **HARD RULE 硬件任务** — AI 无法物理接触硬件，任何需手动操作的任务必须设为 `in_review` 或 `blocked`，绝不能 `done`
14. **显式 API 调用** — disposition 必须通过 `PATCH /api/issues/{id}` 完成，不能仅在注释中写 "done"
15. **禁止偷懒** — 写有 "UNVERIFIED by AI" 或 "requires manual operation" 的 issue 定义上就不是 `done`

## 备份相关

16. **DB 备份≠完整备份** — 还需要单独备份本地存储文件（`data/storage/`）和 `secrets/master.key`
17. **已有自动备份** — 配置每 60 分钟自动备份，位于 `data/backups/`，保留 30 天
18. **worktree 隔离** — 不要让两个服务实例指向同一个嵌入式 PostgreSQL 数据目录

## 安全与治理

19. **不给 Engineer 生产凭证** — Engineer agent 不应接触生产环境密钥
20. **命令白名单** — 使用 `command_allowlist` 限制 agent 可执行指令（如 `["npm install", "npm run build", "npx"]`）
21. **Secret 严格模式** — `PAPERCLIP_SECRETS_STRICT_MODE=true` 强制敏感环境变量使用 secret 引用
22. **审批流** — 高风险操作需要审批通过才执行

## 开发环境

23. **不要提交 pnpm-lock.yaml** — GitHub Actions 在 push master 时自动生成
24. **测试策略** — 从最小针对性检查开始，PR 就绪时才跑全量测试
25. **嵌入式 PG** — 开发模式不需要设置 `DATABASE_URL`，嵌入式 PostgreSQL 自动管理
