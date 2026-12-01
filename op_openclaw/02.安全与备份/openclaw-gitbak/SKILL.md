---
name: openclaw-gitbak
description: Backup/restore OpenClaw config and workspace via git.
---

# OpenClaw Git Backup/Restore

Scripts: `~/.openclaw/skills/openclaw-gitbak/scripts/`
Config: edit `~/.openclaw/skills/openclaw-gitbak/scripts/config.sh`
Format: `BACKUP_ITEMS["key"]="local_path:repo_name:description"`

# Usage

```bash
# Backup (usage: backup.sh <key> [commit_message])
bash ~/.openclaw/skills/openclaw-gitbak/scripts/backup.sh cfg
bash ~/.openclaw/skills/openclaw-gitbak/scripts/backup.sh cfg "ORG"
bash ~/.openclaw/skills/openclaw-gitbak/scripts/backup.sh workspace
bash ~/.openclaw/skills/openclaw-gitbak/scripts/backup.sh workspace "update skills"
bash ~/.openclaw/skills/openclaw-gitbak/scripts/backup.sh all

# Restore (usage: restore.sh <key>)
bash ~/.openclaw/skills/openclaw-gitbak/scripts/restore.sh cfg
bash ~/.openclaw/skills/openclaw-gitbak/scripts/restore.sh workspace
bash ~/.openclaw/skills/openclaw-gitbak/scripts/restore.sh all
```

Keys: `cfg`, `workspace` (matches all `workspace-*` folders), `all`

Note: `workspace` backs up all folders matching `workspace*` (e.g. `workspace`, `workspace-coder`) to their respective repos.
