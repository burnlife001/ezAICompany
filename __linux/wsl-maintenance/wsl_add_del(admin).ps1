# 导入共享函数
. "$PSScriptRoot\wsl_shared_funcs.ps1"

function Get-WSLDistributions {
    # 使用--list选项获取分发版列表并正确处理输出
    $result = [System.Collections.ArrayList]@()
    $output = wsl --list --quiet 2>&1

    # 确保输出是数组而不是单个字符串
    if ($output -is [string]) {
        $output = @($output)
    }

    # 对每一行进行处理，去除空行和特殊字符
    foreach ($line in $output) {
        if ($null -ne $line) {
            $trimmedLine = $line.Trim()
            # 去除可能的零宽字符和特殊Unicode字符
            $cleanedLine = $trimmedLine -replace '[\x00-\x1F\x7F]', '' -replace '[​-‍﻿]', ''
            if ($cleanedLine -ne "") {
                [void]$result.Add($cleanedLine)
            }
        }
    }

    # 确保返回的是数组 - 使用逗号防止PowerShell自动解包
    return ,$result.ToArray()
}

function Unregister-WSLDistribution {
    $distros = Get-WSLDistributions
    if ($distros.Count -eq 0) {
        Write-Host "No WSL distributions found to unregister."
        return
    }
    Write-Host "`nAvailable WSL distributions:"
    $index = 1
    foreach ($distro in $distros) {
        Write-Host "$index. $distro"
        $index++
    }
    $selection = Read-Host "`nEnter the number of the distribution to UNREGISTER (or '0' to cancel)"
    if ($selection -eq '0') { return }
    if ($selection -match '^\d+$' -and [int]$selection -ge 1 -and [int]$selection -le $distros.Count) {
        $selectedIndex = [int]$selection - 1
        $distro = $distros[$selectedIndex]
        if ([string]::IsNullOrWhiteSpace($distro)) {
            Write-Host "错误: 无法获取有效的分发版名称。" -ForegroundColor Red
            return
        }
        try {
            $cleanName = $distro -replace '[\s\p{C}]', '' -replace '[–—]', '-'
            Write-Host "Unregistering $cleanName..."
            Start-Process -FilePath "wsl.exe" -ArgumentList "--unregister", "$cleanName" -NoNewWindow -Wait
            Write-Host "$distro has been unregistered." -ForegroundColor Green
        } catch {
            Write-Host "卸载过程出错: $_" -ForegroundColor Red
        }
    } else {
        Write-Host "Invalid selection."
    }
}

function Set-DefaultWSLDistribution {
    $distros = Get-WSLDistributions
    if ($distros.Count -eq 0) {
        Write-Host "No WSL distributions found to set default."
        return
    }
    Write-Host "`nAvailable WSL distributions:"
    $index = 1
    foreach ($distro in $distros) {
        Write-Host "$index. $distro"
        $index++
    }
    $selection = Read-Host "`nEnter the number of the distribution to SET DEFAULT (or '0' to cancel)"
    if ($selection -eq '0') { return }
    if ($selection -match '^\d+$' -and [int]$selection -ge 1 -and [int]$selection -le $distros.Count) {
        $selectedIndex = [int]$selection - 1
        $distro = $distros[$selectedIndex]
        if ([string]::IsNullOrWhiteSpace($distro)) {
            Write-Host "错误: 无法获取有效的分发版名称。" -ForegroundColor Red
            return
        }
        try {
            $cleanName = $distro -replace '[\s\p{C}]', '' -replace '[–—]', '-'
            Write-Host "Setting $cleanName as default..."
            wsl --set-default $cleanName
            Write-Host "$distro set to default." -ForegroundColor Green
        } catch {
            Write-Host "设置默认出错: $_" -ForegroundColor Red
        }
    } else {
        Write-Host "Invalid selection."
    }
}
function Add-Ubuntu2404Distribution {
    Write-Host "`nInstalling Ubuntu 24.04 LTS..."

    # First check if WSL is available
    try {
        Get-Command wsl -ErrorAction Stop | Out-Null
    } catch {
        Write-Host "WSL is not installed. Please install WSL first using: wsl --install" -ForegroundColor Red
        return
    }

    try {
        # Check if Ubuntu 24.04 is already installed
        $existingDistros = Get-WSLDistributions
        if ($existingDistros -contains "Ubuntu-24.04") {
            Write-Host "Ubuntu 24.04 is already installed." -ForegroundColor Yellow
            return
        }

        # Install Ubuntu 24.04 from Microsoft Store
        Write-Host "Downloading and installing Ubuntu 24.04 LTS..."
        Write-Host "This may take a few minutes..."

        $process = Start-Process -FilePath "wsl.exe" -ArgumentList "--install", "-d", "Ubuntu-24.04" -NoNewWindow -Wait -PassThru

        if ($process.ExitCode -eq 0) {
            Write-Host "Ubuntu 24.04 LTS has been installed successfully!" -ForegroundColor Green
            Write-Host "Please complete the initial setup by creating a username and password when prompted."
        } else {
            Write-Host "Installation may have completed. Please check if Ubuntu 24.04 appears in the list." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "Error installing Ubuntu 24.04: $_" -ForegroundColor Red
        Write-Host "You may need to install it manually from the Microsoft Store or use: wsl --install -d Ubuntu-24.04"
    }
}

function Show-AvailableWSLDistributions {
    Write-Host "`nChecking available WSL distributions from Microsoft Store..."
    try {
        $availableDistros = wsl --list --online 2>&1
        Write-Host "`nAvailable distributions to install:"
        Write-Host $availableDistros
    } catch {
        Write-Host "Error checking available distributions: $_" -ForegroundColor Red
    }
}

function Show-InstalledWSLDistributions {
    Write-Host "`nCurrently installed WSL distributions:"
    $distros = Get-WSLDistributions
    if ($distros.Count -eq 0) {
        Write-Host "No WSL distributions are currently installed." -ForegroundColor Yellow
    } else {
        $index = 1
        foreach ($distro in $distros) {
            Write-Host "$index. $distro"
            $index++
        }
    }
}

$bakDir = "E:\wsl"
function Move-WSLDistribution {
    Write-Host "`n========== WSL Move Distribution ==========" -ForegroundColor Cyan

    if (-not (Test-Administrator)) {
        return
    }
    $distroName = "Ubuntu-24.04"
    # 设置迁移参数
    $sourceBackup = Join-Path $bakDir "${distroName}_move_backup_$(Get-Date -Format 'yyyyMMdd_HHmmss').tar"
    $targetDir = Join-Path $bakDir $distroName

    try {
        # 1. 检查 WSL 状态
        Write-Host "检查 WSL 状态..." -ForegroundColor Yellow
        if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) {
            throw "WSL 未安装或未启用"
        }

        # 2. 检查磁盘空间
        Write-Host "检查磁盘空间..." -ForegroundColor Yellow
        $currentSize = (Get-ChildItem "$env:LOCALAPPDATA\Packages" -Recurse -Filter "ext4.vhdx" -ErrorAction SilentlyContinue |
                        Where-Object { $_.FullName -match "CanonicalGroupLimited" } |
                        Select-Object -First 1).Length

        $driveLetter = ($bakDir -split ":")[0]
        $drive = Get-PSDrive $driveLetter -ErrorAction Stop
        $requiredSpace = if ($currentSize) { $currentSize * 2.5 } else { 5GB }
        $availableSpace = $drive.Free

        Write-Host "驱动器 ${driveLetter}: 可用空间: $([math]::Round($availableSpace/1GB, 2)) GB" -ForegroundColor White
        Write-Host "预估需要空间: $([math]::Round($requiredSpace/1GB, 2)) GB" -ForegroundColor White

        if ($availableSpace -lt $requiredSpace) {
            throw "磁盘空间不足！需要至少 $([math]::Round($requiredSpace/1GB, 2)) GB"
        }

        # 3. 创建目标目录
        if (-not (Test-Path $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
            Write-Host "创建目录: $targetDir" -ForegroundColor Green
        }

        # 4. 确认提示
        Write-Host "`n⚠️  警告: 此操作将临时注销 '$distroName' 发行版" -ForegroundColor Yellow
        Write-Host "   数据将迁移到: $targetDir" -ForegroundColor Cyan
        Write-Host "   备份文件位置: $sourceBackup`n" -ForegroundColor Cyan

        $confirm = Read-Host "确认继续? (输入 y 继续)"
        if ($confirm -ne "y") {
            Write-Host "用户取消操作" -ForegroundColor Yellow
            return
        }

        # 5. 关闭 WSL
        Write-Host "正在关闭 WSL..." -ForegroundColor Yellow
        wsl --shutdown
        Start-Sleep -Seconds 2

        # 6. 导出分发版 (使用共享函数)
        Write-Host "开始导出 $distroName..." -ForegroundColor Yellow
        $exportSuccess = Export-WSLDistribution -DistroName $distroName -ExportPath $sourceBackup -RunCleanScript $false -ShowProgress $true
        if (-not $exportSuccess) {
            throw "导出失败"
        }

        # 7. 注销原发行版
        Write-Host "正在注销原发行版..." -ForegroundColor Yellow
        wsl --unregister $distroName 2>&1 | Out-Null

        if ($LASTEXITCODE -ne 0) {
            throw "注销失败"
        }
        Write-Host "原发行版已注销" -ForegroundColor Green

        # 8. 导入到新位置 (使用共享函数)
        $importSuccess = Import-WSLDistribution -DistroName $distroName -InstallDir $targetDir -ImportFile $sourceBackup -UnregisterExisting $false -ShowProgress $true
        if (-not $importSuccess) {
            throw "导入失败！请手动检查备份文件: $sourceBackup"
        }

        # 9. 验证
        Write-Host "验证安装..." -ForegroundColor Yellow
        $verify = ((wsl -l -v) -replace "`0") -join "`n" | Select-String $distroName
        if (-not $verify) {
            throw "验证失败: 未找到导入的发行版"
        }

        Write-Host "新位置验证成功: $verify" -ForegroundColor Green

        # 10. 设置默认用户
        Write-Host "配置默认用户..." -ForegroundColor Yellow
        $defaultUser = "root"  # 默认回退

        # 尝试从 /etc/passwd 获取第一个普通用户
        $passwdContent = wsl -d $distroName -e cat /etc/passwd 2>$null
        $regularUser = $passwdContent | Where-Object { $_ -match "/home/" -and $_ -notmatch "nologin|false" } |
                       Select-Object -First 1 | ForEach-Object { ($_ -split ":")[0] }

        if ($regularUser) {
            $defaultUser = $regularUser
            Write-Host "检测到普通用户: $defaultUser" -ForegroundColor Green
        }

        # 创建 wsl.conf 设置默认用户
        $wslConf = @"
[user]
default=$defaultUser
"@
        $wslConf | wsl -d $distroName -e tee /etc/wsl.conf | Out-Null

        Write-Host "默认用户设置为: $defaultUser" -ForegroundColor Green

        # 11. 测试启动
        Write-Host "测试启动..." -ForegroundColor Yellow
        $testResult = wsl -d $distroName -e echo "WSL 迁移成功" 2>&1
        if ($testResult -match "成功") {
            Write-Host "启动测试通过" -ForegroundColor Green
        }

        # 12. 清理备份（可选）
        Write-Host "`n是否删除临时备份文件? ($sourceBackup)" -ForegroundColor Yellow
        $cleanup = Read-Host "输入 'DELETE' 删除，或其他键保留"

        if ($cleanup -eq "DELETE") {
            Remove-Item $sourceBackup -Force
            Write-Host "备份文件已删除" -ForegroundColor Green
        } else {
            Write-Host "备份文件保留在: $sourceBackup" -ForegroundColor Yellow
        }

        # 完成
        Write-Host "`n✅ 迁移完成!" -ForegroundColor Green
        Write-Host "   新位置: $targetDir" -ForegroundColor Cyan
        Write-Host "   发行版: $distroName" -ForegroundColor Cyan
        Write-Host "   默认用户: $defaultUser" -ForegroundColor Cyan
        Write-Host "`n下次启动命令: wsl -d $distroName" -ForegroundColor Gray

        # 显示磁盘使用情况
        $newSize = (Get-ChildItem $targetDir -Recurse | Measure-Object -Property Length -Sum).Sum
        Write-Host "新位置占用空间: $([math]::Round($newSize/1MB, 2)) MB" -ForegroundColor White

    } catch {
        Write-Host "`n❌ 迁移失败: $_" -ForegroundColor Red
        Write-Host "`n💡 备份文件仍在，可尝试手动恢复:" -ForegroundColor Cyan
        Write-Host "   wsl --import $distroName '$targetDir' '$sourceBackup'" -ForegroundColor White
    }
}

function Clear-AllWSLDistributions {
    Write-Host "`nWARNING: This will unregister ALL WSL distributions!" -ForegroundColor Red
    Write-Host "This action cannot be undone and will delete all data in WSL distributions." -ForegroundColor Red

    $distros = Get-WSLDistributions
    if ($distros.Count -eq 0) {
        Write-Host "No WSL distributions found to clear." -ForegroundColor Yellow
        return
    }

    Write-Host "`nDistributions to be removed:"
    $index = 1
    foreach ($distro in $distros) {
        Write-Host "$index. $distro"
        $index++
    }

    $confirmation = Read-Host "`nAre you sure you want to continue? Type 'YES' to confirm"
    if ($confirmation -ne 'YES') {
        Write-Host "Operation cancelled." -ForegroundColor Yellow
        return
    }

    Write-Host "`nUnregistering all distributions..."
    foreach ($distro in $distros) {
        try {
            $cleanName = $distro -replace '[\s\p{C}]', '' -replace '[–—]', '-'
            Write-Host "Unregistering $distro..."
            Start-Process -FilePath "wsl.exe" -ArgumentList "--unregister", "$cleanName" -NoNewWindow -Wait
            Write-Host "$distro has been unregistered." -ForegroundColor Green
        } catch {
            Write-Host "Error unregistering $distro`: $_" -ForegroundColor Red
        }
    }
    Write-Host "`nAll WSL distributions have been cleared." -ForegroundColor Green
}

function Show-WSLMenu {
    while ($true) {
        Clear-Host
        Show-InstalledWSLDistributions
        Write-Host "`n========== WSL Distribution Manager ==========" -ForegroundColor Yellow
        Write-Host "1. Set default WSL distribution" -ForegroundColor Magenta
        Write-Host "2. Unregister WSL distribution" -ForegroundColor Magenta
        Write-Host "3. Add Ubuntu 24.04 LTS distribution" -ForegroundColor Green
        Write-Host "4. Clear all WSL distributions" -ForegroundColor Green
        Write-Host "5. Move .vhdx files to [E:\wsl] (admin)" -ForegroundColor Magenta
        Write-Host "0. Exit"
        Write-Host "=============================================" -ForegroundColor Yellow
        $choice = Read-Host "Please select an option"
        switch ($choice) {
            '1' { Set-DefaultWSLDistribution }
            '2' { Unregister-WSLDistribution }
            '3' { Add-Ubuntu2404Distribution }
            '4' { Clear-AllWSLDistributions }
            '5' { Move-WSLDistribution }
            '0' { Write-Host "Exiting..."; return }
            default { Write-Host "Invalid option, please try again." -ForegroundColor Red }
        }
        Read-Host "Press Enter to continue..."
    }
}

Show-WSLMenu
