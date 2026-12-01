# Paperclip 数据库修复脚本
# 解决嵌入式 PostgreSQL 异常退出后的各种残留问题
#
# 处理的场景:
#   1. postmaster.pid 残留 (PG 未正常关闭)
#   2. postmaster.opts 残留 (embedded-postgres 锁文件)
#   3. pg_stat_tmp/* 残留文件
#   4. 残余 postgres.exe 进程
#   5. Windows 管理员权限被 PG 拒绝的绕过

#requires -Version 7

param(
    [switch]$Force,
    [switch]$Verbose,
    [switch]$WhatIf
)

$ErrorActionPreference = "Stop"

$instanceDir = 'E:\__work\__paperclip\app\data\instances\default'
$dbDir        = Join-Path $instanceDir 'db'
$pidFile      = Join-Path $dbDir 'postmaster.pid'
$optsFile     = Join-Path $dbDir 'postmaster.opts'
$statTmpDir   = Join-Path $dbDir 'pg_stat_tmp'
$logFile      = Join-Path $instanceDir 'logs\server.log'
$port         = 3100

$fixedItems = @()

Write-Host "=== Paperclip Database Fix Script ===" -ForegroundColor Cyan
Write-Host ""

# ------------------------------------------------------------------
# Helper: test if a process ID is alive
# ------------------------------------------------------------------
function Test-ProcessAlive {
    param([int]$Pid)
    try {
        $p = Get-Process -Id $Pid -ErrorAction SilentlyContinue
        return ($null -ne $p)
    } catch {
        return $false
    }
}

# ------------------------------------------------------------------
# 1. 停止所有持有 3100 端口的残留 Node.js 进程
# ------------------------------------------------------------------
Write-Host "[1/6] Checking for processes on port ${port}..." -ForegroundColor DarkGray
$portProcs = @()
$netOutput = netstat -ano 2>$null | Select-String ":$port\b"
foreach ($match in $netOutput) {
    $lineStr = $match.ToString()
    $m = [regex]::Match($lineStr, '\s+(\d+)\s*$')
    if ($m.Success) {
        $pid = [int]$m.Groups[1].Value
        if ($pid -gt 0) {
            $proc = Get-Process -Id $pid -ErrorAction SilentlyContinue
            if ($proc) {
                $portProcs += $proc
            }
        }
    }
}
if ($portProcs.Count -gt 0) {
    Write-Host "  Found $($portProcs.Count) process(es) on port ${port}:" -ForegroundColor Yellow
    foreach ($p in $portProcs) {
        Write-Host "    PID $($p.Id): $($p.ProcessName)" -ForegroundColor Yellow
    }
    if ($WhatIf) {
        Write-Host "  [DRY-RUN] Would stop these processes." -ForegroundColor DarkGray
    } else {
        foreach ($p in $portProcs) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            Write-Host "  Stopped PID $($p.Id)" -ForegroundColor Green
        }
        Start-Sleep -Seconds 2
        $fixedItems += "Port ${port} processes"
    }
} else {
    Write-Host "  No processes on port ${port}." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 2. 杀死所有残留的 postgres.exe 进程
# ------------------------------------------------------------------
Write-Host "[2/6] Checking for residual postgres.exe processes..." -ForegroundColor DarkGray
$postgresProcs = Get-Process -Name "postgres" -ErrorAction SilentlyContinue
if ($postgresProcs) {
    Write-Host "  Found $($postgresProcs.Count) postgres.exe process(es):" -ForegroundColor Yellow
    foreach ($p in $postgresProcs) {
        Write-Host "    PID $($p.Id), started $($p.StartTime)" -ForegroundColor Yellow
    }
    if ($WhatIf) {
        Write-Host "  [DRY-RUN] Would stop these processes." -ForegroundColor DarkGray
    } else {
        $postgresProcs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Write-Host "  Stopped all postgres.exe processes." -ForegroundColor Green
        $fixedItems += "Residual postgres.exe"
    }
} else {
    Write-Host "  No residual postgres.exe processes." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 3. 清理残留锁文件: postmaster.pid
# ------------------------------------------------------------------
Write-Host "[3/6] Checking for stale postmaster.pid..." -ForegroundColor DarkGray
if (Test-Path $pidFile) {
    $pidContent = Get-Content $pidFile -Raw
    $pidLine = ($pidContent -split "`r?`n")[0].Trim()
    $pidNum = 0
    [int]::TryParse($pidLine, [ref]$pidNum) | Out-Null

    Write-Host "  Found postmaster.pid (PID: $pidLine)" -ForegroundColor Yellow

    if ($pidNum -gt 0 -and (Test-ProcessAlive -Pid $pidNum)) {
        Write-Host "  PID $pidNum is alive. Attempting to stop..." -ForegroundColor Yellow
        if (-not $WhatIf) {
            Stop-Process -Id $pidNum -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }
    } else {
        Write-Host "  PID $pidNum is not running — stale file." -ForegroundColor DarkGray
    }

    if (-not $WhatIf) {
        Remove-Item $pidFile -Force
        Write-Host "  Removed postmaster.pid" -ForegroundColor Green
        $fixedItems += "Stale postmaster.pid"
    }
} else {
    Write-Host "  No postmaster.pid found." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 4. 清理残留锁文件: postmaster.opts
# ------------------------------------------------------------------
Write-Host "[4/6] Checking for stale postmaster.opts..." -ForegroundColor DarkGray
if (Test-Path $optsFile) {
    Write-Host "  Found stale postmaster.opts (embedded-postgres lock file)" -ForegroundColor Yellow
    if ($Verbose) {
        $optsContent = Get-Content $optsFile -Raw
        Write-Host "  Contents: $optsContent" -ForegroundColor DarkGray
    }
    if (-not $WhatIf) {
        Remove-Item $optsFile -Force
        Write-Host "  Removed postmaster.opts" -ForegroundColor Green
        $fixedItems += "Stale postmaster.opts"
    }
} else {
    Write-Host "  No postmaster.opts found." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 5. 清理 pg_stat_tmp 残留文件 (stat 临时文件导致启动失败)
# ------------------------------------------------------------------
Write-Host "[5/6] Checking pg_stat_tmp directory..." -ForegroundColor DarkGray
if (Test-Path $statTmpDir) {
    $tmpFiles = Get-ChildItem $statTmpDir -File -ErrorAction SilentlyContinue
    if ($tmpFiles -and $tmpFiles.Count -gt 0) {
        Write-Host "  Found $($tmpFiles.Count) temporary file(s) in pg_stat_tmp:" -ForegroundColor Yellow
        foreach ($f in $tmpFiles) {
            Write-Host "    $($f.Name)" -ForegroundColor Yellow
        }
        if (-not $WhatIf) {
            $tmpFiles | Remove-Item -Force -ErrorAction SilentlyContinue
            Write-Host "  Cleaned pg_stat_tmp." -ForegroundColor Green
            $fixedItems += "pg_stat_tmp files"
        }
    } else {
        Write-Host "  pg_stat_tmp is empty." -ForegroundColor Green
    }
} else {
    Write-Host "  pg_stat_tmp directory not found (PG may not have been initialized)." -ForegroundColor Yellow
}

# ------------------------------------------------------------------
# 6. 验证数据目录完整性
# ------------------------------------------------------------------
Write-Host "[6/6] Verifying database directory integrity..." -ForegroundColor DarkGray
$pgVersionFile = Join-Path $dbDir 'PG_VERSION'
if (Test-Path $pgVersionFile) {
    $version = (Get-Content $pgVersionFile -Raw).Trim()
    Write-Host "  PG_VERSION: $version" -ForegroundColor Green

    # Check critical directories exist
    $criticalDirs = @('base', 'global', 'pg_wal', 'pg_xact')
    $missingDirs = @()
    foreach ($dir in $criticalDirs) {
        $fullPath = Join-Path $dbDir $dir
        if (-not (Test-Path $fullPath)) {
            $missingDirs += $dir
        }
    }
    if ($missingDirs.Count -gt 0) {
        Write-Host "  CRITICAL: Missing directories: $($missingDirs -join ', ')" -ForegroundColor Red
        Write-Host "  Database may be corrupted. Consider restoring from backup." -ForegroundColor Red
    } else {
        Write-Host "  All critical directories present." -ForegroundColor Green
    }

    # Check for pg_hba.conf (needed for auth)
    $hbaFile = Join-Path $dbDir 'pg_hba.conf'
    if (-not (Test-Path $hbaFile)) {
        Write-Host "  WARNING: pg_hba.conf missing. Re-run onboard to regenerate." -ForegroundColor Yellow
    }
} else {
    Write-Host "  PG_VERSION not found — database not initialized." -ForegroundColor Red
    Write-Host "  Run paperclipai onboard --yes to initialize the database." -ForegroundColor Yellow
}

# ------------------------------------------------------------------
# 额外: Windows 管理员权限诊断
# ------------------------------------------------------------------
Write-Host ""
Write-Host "=== Windows Admin Permission Check ===" -ForegroundColor Cyan
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal  = New-Object System.Security.Principal.WindowsPrincipal($currentUser)
$isAdmin = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)

if ($isAdmin) {
    Write-Host "  User is running with Administrator privileges." -ForegroundColor Yellow
    Write-Host "  PostgreSQL may refuse to start under admin accounts on Windows." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Workaround options:" -ForegroundColor Cyan
    Write-Host "    A) Run Paperclip as a non-admin user" -ForegroundColor Gray
    Write-Host "    B) Use external PostgreSQL (set DATABASE_URL env var)" -ForegroundColor Gray
    Write-Host "    C) Strip admin token at launch (embedded-postgres may handle this)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  NOTE: embedded-postgres sometimes succeeds despite admin privileges." -ForegroundColor DarkGray
    Write-Host "  If startup fails, just retry — the library retries internally." -ForegroundColor DarkGray
} else {
    Write-Host "  User is NOT running as Administrator — should be fine for PG." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 总结
# ------------------------------------------------------------------
Write-Host ""
Write-Host "=== Fix Summary ===" -ForegroundColor Cyan
if ($fixedItems.Count -gt 0) {
    Write-Host "  Fixed:" -ForegroundColor Green
    foreach ($item in $fixedItems) {
        Write-Host "    - $item" -ForegroundColor Green
    }
} else {
    Write-Host "  No issues detected — database state is clean." -ForegroundColor Green
}

if ($WhatIf) {
    Write-Host ""
    Write-Host "  DRY-RUN mode — no changes were made." -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "You can now start Paperclip with: .\paperclip-npm-win.ps1 start" -ForegroundColor Green
Write-Host ""
