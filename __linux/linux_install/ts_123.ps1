#!/usr/bin/env pwsh

param()

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
$REMOTE_HOST = "yg@192.168.1.123"

function Get-Snapshots {
    ssh $REMOTE_HOST "sudo timeshift --list 2>&1"
}

function New-Backup {
    Write-Host ""
    Write-Host ">>> 输入快照说明: " -NoNewline  -ForegroundColor Yellow
    $Comment = Read-Host
    if (-not $Comment) {
        $Comment = "Manual backup $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    }

    Write-Host ""
    Write-Host ">>> 执行系统清理 ..." -ForegroundColor Cyan
    ssh $REMOTE_HOST "sudo bash ~/clean.sh"
    Write-Host ""

    Write-Host ""
    Write-Host ">>> 创建 Timeshift 快照 ..." -ForegroundColor Cyan
    Write-Host "    说明: $Comment" -ForegroundColor Gray
    ssh $REMOTE_HOST "sudo timeshift --create --comments '$Comment' --tags O"

    Write-Host ""
    Write-Host ">>> 快照列表:" -ForegroundColor Cyan
    Get-Snapshots | Select-Object -Last 20
}

function Restore-Backup {
    Write-Host ""
    Write-Host ">>> 获取快照列表 ..." -ForegroundColor Cyan

    $output = ssh $REMOTE_HOST "sudo timeshift --list 2>&1"
    $lines = $output -split "`n"

    $snapshotLines = @($lines | Where-Object {
        $_ -match '^\s*\d+.*\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}'
    })

    if (-not $snapshotLines) {
        Write-Host "未找到可恢复的快照" -ForegroundColor Red
        return
    }

    Write-Host ""
    Write-Host "===== 可恢复快照列表 =====" -ForegroundColor Cyan
    Write-Host ""

    $index = 0
    foreach ($line in $snapshotLines) {
        if ($line -match '\d+\s+>\s+(\S+)\s+(\S+)\s+(.*)') {
            $index++
            Write-Host "  [$index] $($matches[1])  Tags: $($matches[2])  Description: $($matches[3].Trim())" -ForegroundColor White
        }
    }

    Write-Host ""
    Write-Host "[0] 返回主菜单" -ForegroundColor DarkGray
    Write-Host ""

    $choice = Read-Host "请输入要恢复的快照编号"
    if ($choice -eq "0" -or -not $choice) { return }

    $num = [int]$choice
    if ($num -lt 1 -or $num -gt $index) {
        Write-Host "无效选择" -ForegroundColor Red
        return
    }

    $selected = $snapshotLines[$num - 1]
    if ($selected -match '\d+\s+>\s+(\S+)') {
        $snapshotName = $matches[1]

        Write-Host ""
        Write-Host "⚠️  警告: 恢复后当前系统状态将被快照覆盖!" -ForegroundColor Red
        Write-Host ""
        $confirm = Read-Host "确认恢复? (y/n)"
        if ($confirm -ne "y") {
            Write-Host "已取消" -ForegroundColor DarkGray
            return
        }

        Write-Host ""
        Write-Host ">>> 执行恢复 (使用 GUI 配置的排除规则) ..." -ForegroundColor Cyan
        ssh $REMOTE_HOST "sudo timeshift --restore --snapshot '$snapshotName' --skip-grub --yes --scripted"
    }
}

function Remove-Snapshot {
    Write-Host ""
    Write-Host ">>> 获取快照列表 ..." -ForegroundColor Cyan

    $output = ssh $REMOTE_HOST "sudo timeshift --list 2>&1"
    $lines = $output -split "`n"

    $snapshotLines = @($lines | Where-Object {
        $_ -match '^\s*\d+.*\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}'
    })

    if (-not $snapshotLines) {
        Write-Host "没有可删除的快照" -ForegroundColor Red
        return
    }

    Write-Host ""
    Write-Host "===== 可删除快照列表 =====" -ForegroundColor Cyan
    Write-Host ""

    $index = 0
    foreach ($line in $snapshotLines) {
        if ($line -match '\d+\s+>\s+(\S+)\s+(\S+)\s+(.*)') {
            $index++
            Write-Host "  [$index] $($matches[1])  Tags: $($matches[2])  Description: $($matches[3].Trim())" -ForegroundColor White
        }
    }

    Write-Host ""
    Write-Host "[0] 返回主菜单" -ForegroundColor DarkGray
    Write-Host ""

    $choice = Read-Host "请输入要删除的快照编号"
    if ($choice -eq "0" -or -not $choice) { return }

    $num = [int]$choice
    if ($num -lt 1 -or $num -gt $index) {
        Write-Host "无效选择" -ForegroundColor Red
        return
    }

    $selected = $snapshotLines[$num - 1]
    if ($selected -match '\d+\s+>\s+(\S+)') {
        $snapshotName = $matches[1]
        Write-Host ">>> 删除快照 $snapshotName ..." -ForegroundColor Cyan
        ssh $REMOTE_HOST "sudo timeshift --delete --snapshot '$snapshotName'"

        Write-Host ""
        Write-Host ">>> 更新后的快照列表:" -ForegroundColor Cyan
        Get-Snapshots | Select-Object -Last 20
    }
}

function Show-Menu {
    Clear-Host
    Write-Host ""
    Write-Host "  ===== Timeshift 远程备份工具 =====" -ForegroundColor Cyan
    Write-Host "  主机: $REMOTE_HOST" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  [1] 创建系统快照 (备份)" -ForegroundColor White
    Write-Host "  [2] 删除系统快照" -ForegroundColor White
    Write-Host "  [3] 恢复系统快照" -ForegroundColor White
    Write-Host "  [4] 查看快照列表" -ForegroundColor White
    Write-Host ""
    Write-Host "  [0] 退出" -ForegroundColor DarkGray
    Write-Host ""
}

$running = $true
while ($running) {
    Show-Menu
    $choice = Read-Host "选择操作"

    switch ($choice) {
        "1" { New-Backup; Write-Host ""; Read-Host "按 Enter 继续" }
        "2" { Remove-Snapshot; Write-Host ""; Read-Host "按 Enter 继续" }
        "3" { Restore-Backup; Write-Host ""; Read-Host "按 Enter 继续" }
        "4" {
            Write-Host ""
            Write-Host ">>> 快照列表:" -ForegroundColor Cyan
            Get-Snapshots | Select-Object -Last 20
            Write-Host ""
            Read-Host "按 Enter 继续"
        }
        "0" { $running = $false }
        default { Write-Host "无效选项" -ForegroundColor Red }
    }
}
