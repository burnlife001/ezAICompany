$HOST.UI.RawUI.WindowTitle = "OpenClaw Operations"

# === Configuration ===
$REMOTE_HOST = "192.168.1.123"

# which openclaw
$openclawDIR = "/home/yg/.npm-global/bin/openclaw"

function gateway-restart {
    Write-Host "Restarting gateway..."
    ssh yg@$REMOTE_HOST "$openclawDIR gateway restart"
    Write-Host "Done."
    Pause
}
function gateway-restart {
    Write-Host "Restarting gateway..."
    ssh yg@$REMOTE_HOST "$openclawDIR gateway restart"
    Write-Host "Done."
    Pause
}
function openclaw-security-audit {
    Write-Host "Running security audit..."
    ssh yg@$REMOTE_HOST "$openclawDIR security audit --deep"
    Write-Host "Done."
    Pause
}

function clear-Sessions {
    Write-Host "Clearing sessions..."
    sudo ssh yg@$REMOTE_HOST "rm -rf /home/yg/.openclaw/agents/main/sessions/* /home/yg/.openclaw/agents/coder/sessions/*"
    Write-Host "Done."
    Pause
}
function clear-memory-sqlite {
    Write-Host "Clearing sessions..."
    sudo ssh yg@$REMOTE_HOST "rm -rf /home/yg/.openclaw/memory/*"
    Write-Host "Done."
    Pause
}
function clear-memory {
    param(
        [bool]$isMenu = $true
    )

    # Query workspace list from remote server
    $workspaceList = ssh yg@$REMOTE_HOST "find /home/yg/.openclaw/workspace* -maxdepth 0 -type d 2>/dev/null" 2>$null

    if (-not $workspaceList -or $workspaceList.Count -eq 0) {
        Write-Host "No workspaces found."
        if ($isMenu) { Pause }
        return
    }

    $workspaces = @()
    foreach ($line in $workspaceList) {
        $trimmed = $line.Trim()
        if ($trimmed -ne "") {
            $workspaces += $trimmed
        }
    }

    if ($workspaces.Count -eq 0) {
        Write-Host "No workspaces found."
        if ($isMenu) { Pause }
        return
    }

    # 非菜单模式：直接清空所有 workspace
    if (-not $isMenu) {
        $allSuccess = $true
        foreach ($ws in $workspaces) {
            $wsName = Split-Path $ws -Leaf
            ssh yg@$REMOTE_HOST "rm -rf $ws/memory/*"
            if ($LASTEXITCODE -ne 0) {
                $allSuccess = $false
            }else{
                Write-Host "  清空 $wsName 成功" -ForegroundColor Green
            }
        }
        return $allSuccess
    }

    # 菜单模式
    do {
        clear-host
        Write-Host ""
        Write-Host "  =====================================" -ForegroundColor Cyan
        Write-Host "     清空memory目录 - 选择workspace"          -ForegroundColor Cyan
        Write-Host "  =====================================" -ForegroundColor Cyan

        for ($i = 0; $i -lt $workspaces.Count; $i++) {
            $workspaceName = Split-Path $workspaces[$i] -Leaf
            Write-Host "    $($i+1). 清空$workspaceName" -ForegroundColor Green
        }
        Write-Host "    $($workspaces.Count + 1). 清空全部" -ForegroundColor Magenta

        Write-Host "  --------------------------------------" -ForegroundColor DarkGray
        Write-Host "    0. 返回" -ForegroundColor Gray
        Write-Host ""
        $choice = Read-Host "  请选择(0-$($workspaces.Count + 1))"

        if ($choice -ge 1 -and $choice -le $workspaces.Count) {
            $selectedWorkspace = $workspaces[$choice - 1]
            $workspaceName = Split-Path $selectedWorkspace -Leaf
            $memoryPath = "$selectedWorkspace/memory/*"

            Write-Host ""
            Write-Host "  正在清空 $workspaceName 的 memory 目录..." -ForegroundColor Gray

            # Delete all files in memory folder
            ssh yg@$REMOTE_HOST "rm -rf $memoryPath"

            if ($LASTEXITCODE -eq 0) {
                Write-Host "  清空完成!" -ForegroundColor Gray
            } else {
                Write-Host "  清空失败!" -ForegroundColor Red
            }
            Pause
        } elseif ($choice -eq $($workspaces.Count + 1)) {
            # 清空全部 workspace
            Write-Host ""
            Write-Host "  正在清空所有 workspace 的 memory 目录..." -ForegroundColor Gray

            $allSuccess = $true
            foreach ($ws in $workspaces) {
                $wsName = Split-Path $ws -Leaf
                ssh yg@$REMOTE_HOST "rm -rf $ws/memory/*"
                if ($LASTEXITCODE -ne 0) {
                    $allSuccess = $false
                    Write-Host "  $wsName 清空失败!" -ForegroundColor Red
                }
            }

            if ($allSuccess) {
                Write-Host "  全部清空完成!" -ForegroundColor Gray
            } else {
                Write-Host "  部分清空失败!" -ForegroundColor Red
            }
            Pause
        }
    } while ($choice -ne "0")
}

function code-openclawJson {
    code "Z:\openclaw.json"
}

function clear-all {
    Write-Host ""
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host "     清空所有"                          -ForegroundColor Cyan
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host ""

    # 清空会话目录
    Write-Host "  正在清空会话目录..." -ForegroundColor Gray
    sudo ssh yg@$REMOTE_HOST "rm -rf /home/yg/.openclaw/agents/main/sessions/* /home/yg/.openclaw/agents/coder/sessions/*"
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  会话目录清空完成!" -ForegroundColor Green
    } else {
        Write-Host "  会话目录清空失败!" -ForegroundColor Red
    }

    # 清空 workspace/memory 目录
    Write-Host ""
    Write-Host "  正在清空 workspace/memory 目录..." -ForegroundColor Gray
    $memSuccess = clear-memory -isMenu $false
    if ($memSuccess) {
        Write-Host "  workspace/memory 目录清空完成!" -ForegroundColor Gray
    } else {
        Write-Host "  workspace/memory 目录清空失败!" -ForegroundColor Red
    }

    # 清空 memory-sqlite 目录
    Write-Host ""
    Write-Host "  正在清空 memory-sqlite 目录..." -ForegroundColor Gray
    sudo ssh yg@$REMOTE_HOST "rm -rf /home/yg/.openclaw/memory/*"
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  memory-sqlite 目录清空完成!" -ForegroundColor Green
    } else {
        Write-Host "  memory-sqlite 目录清空失败!" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "  全部清空完成!" -ForegroundColor Gray
    Pause
}

do {
    clear-host
    Write-Host ""
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host "     OpenClaw 操作"               -ForegroundColor Cyan
    Write-Host "  =====================================" -ForegroundColor Cyan
    Write-Host "    1.重启网关" -ForegroundColor Green
    Write-Host "    2.安全审计" -ForegroundColor Green
    Write-Host "    3.编辑openclaw.json" -ForegroundColor Green
    Write-Host "  -------------------------------------" -ForegroundColor DarkGray
    Write-Host "    4.清空会话目录" -ForegroundColor Green
    Write-Host "    5.清空workspace/memory目录" -ForegroundColor Green
    Write-Host "    6.清空memory(sqlite)目录" -ForegroundColor Green
    Write-Host "    7.清空所有" -ForegroundColor Magenta
    Write-Host "  -------------------------------------" -ForegroundColor DarkGray
    Write-Host "    0. Exit"
    Write-Host ""
    $choice = Read-Host "  请选择(0-7)"
    switch ($choice) {
        "1" { gateway-restart }
        "2" { openclaw-security-audit }
        "3" { code-openclawJson }
        "4" { clear-Sessions }
        "5" { clear-memory }
        "6" { clear-memory-sqlite }
        "7" { clear-all }
        "0" { }
        default { Write-Host "Invalid option." }
    }
} while ($choice -ne "0")
