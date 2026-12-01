$HOST.UI.RawUI.WindowTitle = "OpenClaw Git Backup"

# === Configuration ===
$REMOTE_HOST = "192.168.1.123"
$SKILL_DIR = $PSScriptRoot + "/openclaw_op/02.安全与备份/openclaw-gitbak"
# ===     scripts   ===
function Run-Backup {
    param($item)
    Write-Host ""
    $msg = Read-Host "  Enter commit message (press Enter for default: yyyy-dd-mm:hh-mm-ss)"
    if ([string]::IsNullOrWhiteSpace($msg)) {
        $msg = (Get-Date).ToString("yyyy-dd-MM:HH-mm-ss")
    }
    Write-Host "  Commit message: $msg" -ForegroundColor Gray
    Write-Host "Backing up $item..."
    sudo ssh yg@$REMOTE_HOST "/home/yg/.openclaw/skills/openclaw-gitbak/scripts/backup.sh $item `"$msg`""
    Write-Host "Done."
    Pause
}

function Run-Restore {
    param($item)
    Write-Host "Restoring $item..."
    sudo ssh yg@$REMOTE_HOST "/home/yg/.openclaw/skills/openclaw-gitbak/scripts/restore.sh $item"
    Write-Host "Done."
    Pause
}

function Clear-Sessions {
    Write-Host "Clearing session directories on yg@$REMOTE_HOST..." -ForegroundColor Magenta
    sudo ssh yg@$REMOTE_HOST "rm -rf /home/yg/.openclaw/agents/main/sessions/* /home/yg/.openclaw/agents/coder/sessions/*"
    Write-Host "Done." -ForegroundColor Magenta
    Pause
}

function Copy-Gitbak-Scripts {
    Write-Host "Copying openclaw-gitbak scripts to yg@$REMOTE_HOST..." -ForegroundColor Magenta
    sudo ssh yg@$REMOTE_HOST "mkdir -p /home/yg/.openclaw/skills/openclaw-gitbak"
    scp -r "$SKILL_DIR/." "yg@${REMOTE_HOST}:/home/yg/.openclaw/skills/openclaw-gitbak"
    sudo ssh yg@$REMOTE_HOST "sed -i 's/\r$//' /home/yg/.openclaw/skills/openclaw-gitbak/scripts/*.sh && chmod +x /home/yg/.openclaw/skills/openclaw-gitbak/scripts/*.sh"
    Write-Host "Done." -ForegroundColor Magenta
    Pause
}

do {
    clear-host
    Write-Host ""
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host "     OpenClaw Git Backup & Restore"      -ForegroundColor Cyan
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [ Backup ]" -ForegroundColor Green
    Write-Host "    1. cfg"
    Write-Host "    2. workspace (all workspace-* folders)"
    Write-Host "    3. ALL (cfg + workspace)"
    Write-Host ""
    Write-Host "  [ Restore ]" -ForegroundColor Yellow
    Write-Host "    4. cfg"
    Write-Host "    5. workspace (all workspace-* folders)"
    Write-Host "    6. ALL (cfg + workspace)"
    Write-Host "  [ Restore empty ]" -ForegroundColor Yellow
    Write-Host "    7. Copy [openclaw-gitbak] scripts to remote"
    Write-Host ""
    Write-Host "  [ Maintenance ]" -ForegroundColor Magenta
    Write-Host "    8. Clear sessions (main + coder)"

    Write-Host ""
    Write-Host "  -------------------------------------" -ForegroundColor DarkGray
    Write-Host "    0. Exit"
    Write-Host ""
    $choice = Read-Host "  Select an option"
    switch ($choice) {
        "1" { Run-Backup "cfg" }
        "2" { Run-Backup "workspace" }
        "3" { Run-Backup "all" }
        "4" { Run-Restore "cfg" }
        "5" { Run-Restore "workspace" }
        "6" { Run-Restore "all" }
        "7" { Copy-Gitbak-Scripts }
        "8" { Clear-Sessions }
        "0" { Write-Host "Goodbye." }
        default { Write-Host "Invalid option." }
    }
} while ($choice -ne "0")
