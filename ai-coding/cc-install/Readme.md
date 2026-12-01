## 前置条件 claude code正常运行

## 运行 ./__cbm_rtk_setup.sh，会执行以下动作：
- 将 json/settings.hooks.json 深合并进 ~/.claude/settings.json：条目已存在则覆盖，不存在则创建，不影响其他内容
- 将 env 段填入 ~/.claude/settings.json：内容取 json/settings.env.json（整体替换），但 ANTHROPIC_* 六个白名单键保留线上已有值（无线上值时才用文件里的占位值）
- 复制 json/.mcp.json 到 ~/.claude/.mcp.json（覆盖）
- 用 json/.claude.json 重置 ~/.claude.json（先备份，保留线上 mcpServers）
- 复制 hooks 目录到 ~/.claude/hooks（覆盖）
- 将 apps/*.exe 软链到 ~/.local/bin
- 运行 `rtk init -g --auto-patch`，在 settings.json 注册 hooks，在 CLAUDE.md 中 @RTK.md 并生成 RTK.md

## 定期清理膨胀：运行 ./__clean-rebuild-claude-settings-json.sh
与上面的安装器不同，这是"重置"语义（需系统装有 jq）：
- 先备份 ~/.claude.json 和 ~/.claude/settings.json（时间戳后缀 .bak）
- ~/.claude.json：重置为 json/.claude.json 模板，线上 mcpServers 合并保留
- settings.json：整体重建——hooks 取 json/settings.hooks.json；env 取 json/settings.env.json，但 ANTHROPIC_* 六个白名单键保留线上值；插件状态（enabledPlugins / extraKnownMarketplaces / pluginConfigs）保留；其余累积字段全部清除
- 建议顺序：先运行 __cbm_rtk_setup.sh 部署，再运行本脚本清理
