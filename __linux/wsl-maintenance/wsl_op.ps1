param(
    [ValidateSet("Backup", "Restore", "Start", "Shutdown", "Restart", "Clean", "List", "Menu")]
    [string]$Action = "Menu",
    [string]$BackupFile
)

# 导入共享函数
. "$PSScriptRoot\wsl_shared_funcs.ps1"

function Backup-WSL {
    $distroName = $script:DistroName
    $bakDir = $script:BakDir
    if (-not (Test-Path $bakDir)) {
        New-Item -ItemType Directory -Path $bakDir -Force | Out-Null
    }
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $bakFile = Join-Path $bakDir "$distroName`_$timestamp.tar"
    Write-Host "Backing up '$distroName' to:" -ForegroundColor Yellow
    # 使用共享函数进行导出，保持原始风格
    $success = Export-WSLDistribution -DistroName $distroName -ExportPath $bakFile -RunCleanScript $true -ShowProgress $true
    if ($success) {
        Write-Host "  $bakFile" -ForegroundColor Green
    }
}

function Restore-WSL {
    param([string]$File)

    $bakDir = $script:BakDir
    $bakFile = $null

    if ($File) {
        if (Test-Path $File) {
            $bakFile = $File
            Write-Host "Using specified backup file: $(Split-Path $File -Leaf)" -ForegroundColor Green
        } else {
            Write-Host "Backup file not found: $File" -ForegroundColor Red
            return
        }
    } else {
        if (-not (Test-Path $bakDir)) {
            Write-Host "Backup directory not found: $bakDir" -ForegroundColor Red
            return
        }
        $bakFiles = Get-ChildItem -Path $bakDir -Filter "*.tar" | Sort-Object LastWriteTime -Descending
        if ($bakFiles.Count -eq 0) {
            Write-Host "No backup files (.tar) found in $bakDir" -ForegroundColor Red
            return
        }
        if ($bakFiles.Count -eq 1) {
            $bakFile = $bakFiles[0].FullName
            Write-Host "Using the only backup file: $($bakFiles[0].Name)" -ForegroundColor Green
        } else {
            Write-Host "Available backup files:" -ForegroundColor Yellow
            for ($i = 0; $i -lt $bakFiles.Count; $i++) {
                $size = [math]::Round($bakFiles[$i].Length / 1GB, 2)
                Write-Host "  [$($i+1)] $($bakFiles[$i].Name) ($size GB)"
            }
            $idx = Read-Host "`nSelect backup file number (1-$($bakFiles.Count))"
            $idxInt = [int]$idx - 1
            if ($idxInt -lt 0 -or $idxInt -ge $bakFiles.Count) {
                Write-Host "Invalid selection." -ForegroundColor Red
                return
            }
            $bakFile = $bakFiles[$idxInt].FullName
        }
    }

    $distroName = $script:DistroName
    $installDir = Join-Path $bakDir $distroName

    Write-Host "`nRestoring backup to '$distroName'" -ForegroundColor Yellow
    Write-Host "Source: $(Split-Path $bakFile -Leaf)" -ForegroundColor Yellow
    Import-WSLDistribution -DistroName $distroName -InstallDir $installDir -ImportFile $bakFile -ShowProgress $true
}

function Start-WSL {
    $distro = $script:DistroName
    $running = (wsl --list --running --quiet 2>&1 | Out-String) -replace "\0", ""
    if ($running -match [regex]::Escape($distro)) {
        Write-Host "WSL '$distro' is already running." -ForegroundColor Green
        return
    }

    Write-Host "Starting WSL '$distro' via wsl-startup.vbs..." -ForegroundColor Yellow
    $vbsPath = Join-Path $PSScriptRoot "wsl-startup.vbs"
    Start-Process -FilePath "wscript.exe" -ArgumentList "`"$vbsPath`"" -WindowStyle Hidden

    # Poll wsl --list --running to confirm actual startup (up to 10 seconds)
    $started = $false
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 1
        $running = (wsl --list --running --quiet 2>&1 | Out-String) -replace "\0", ""
        if ($running -match [regex]::Escape($distro)) {
            $started = $true
            break
        }
    }

    if ($started) {
        Write-Host "WSL '$distro' started successfully." -ForegroundColor Green
    } else {
        Write-Host "Failed to start WSL '$distro'. Distro may not be installed or WSL service is unavailable." -ForegroundColor Red
    }
}

function Shutdown-WSL {
    Write-Host "Shutting down WSL..." -ForegroundColor Yellow
    wsl --shutdown
    Write-Host "WSL shut down." -ForegroundColor Green
}

function Restart-WSL {
    Write-Host "Restarting WSL..." -ForegroundColor Yellow
    Shutdown-WSL
    Start-Sleep -Seconds 1
    Start-WSL
}

function List-Backups {
    $bakDir = $script:BakDir
    if (-not (Test-Path $bakDir)) {
        Write-Host "Backup directory not found: $bakDir" -ForegroundColor Red
        return
    }
    $bakFiles = Get-ChildItem -Path $bakDir -Filter "*.tar" | Sort-Object LastWriteTime -Descending
    if ($bakFiles.Count -eq 0) {
        Write-Host "No backup files (.tar) found in $bakDir" -ForegroundColor Yellow
        return
    }
    Write-Host "Backup files in $bakDir :" -ForegroundColor Cyan
    foreach ($f in $bakFiles) {
        $size = [math]::Round($f.Length / 1GB, 2)
        Write-Host "  $($f.Name) ($size GB)"
    }
}


function Show-WSLMenu {
    while ($true) {
        Clear-Host
        # 显示 WSL 运行状态（单行）
        $state = if (((wsl -l -v 2>&1 | Out-String) -replace "\0", "") -match "Running") { "Running" } else { "Stopped" }
        $color = if ($state -eq "Running") { "Green" } else { "Red" }
        Write-Host "WSL Status: " -NoNewline -ForegroundColor Cyan
        Write-Host "$state" -ForegroundColor $color
        Write-Host "`n========== wsl operation manager =========="
        Write-Host "1. Start WSL" -ForegroundColor Magenta
        Write-Host "2. Shutdown WSL" -ForegroundColor Magenta
        Write-Host "3. Restart WSL" -ForegroundColor Magenta
        Write-Host ""
        Write-Host "4. Backup" -ForegroundColor green
        Write-Host "5. Restore (overwrite current)" -ForegroundColor green
        Write-Host "6. run clean.wsl.sh in wsl" -ForegroundColor green
        Write-Host ""
        Write-Host "0. Exit"
        Write-Host "============================================="
        $choice = Read-Host "Please select an option"
        switch ($choice) {
            '1' { Start-WSL }
            '2' { Shutdown-WSL }
            '3' { Restart-WSL }
            '4' { Backup-WSL }
            '5' { Restore-WSL }
            '6' {
                Write-Host "Running clean.wsl.sh..." -ForegroundColor Yellow
                wsl bash -c "cd ~ && sudo bash clean.wsl.sh"
            }
            '0' { Write-Host "Exiting..." -ForegroundColor Green; return }
            default { Write-Host "Invalid option, please try again." -ForegroundColor Red }
        }
        Read-Host "Press Enter to continue..."
    }
}

# CLI dispatch
switch ($Action) {
    "Backup"    { Backup-WSL }
    "Restore"   { Restore-WSL -File $BackupFile }
    "Start"     { Start-WSL }
    "Shutdown"  { Shutdown-WSL }
    "Restart"   { Restart-WSL }
    "Clean"     { wsl bash -c "cd ~ && sudo bash clean.wsl.sh" }
    "List"      { List-Backups }
    "Menu"      { Show-WSLMenu }
}
