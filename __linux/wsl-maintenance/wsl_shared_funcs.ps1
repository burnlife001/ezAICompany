# WSL 自动备份恢复脚本 - 使用共享函数重构版 (遵循原始wsl_bak_restore.ps1风格)
param(
    [string]$BakDir = "E:\wsl"
)

$script:DistroName = "Ubuntu-24.04"
$script:BakDir = $BakDir

function Export-WSLDistribution {
    param(
        [Parameter(Mandatory=$true)]
        [string]$DistroName,

        [Parameter(Mandatory=$true)]
        [string]$ExportPath,

        [bool]$RunCleanScript = $true,
        [bool]$ShowProgress = $true
    )

    Write-Host "Exporting WSL distribution '$DistroName' to: $ExportPath" -ForegroundColor Cyan

    try {
        # Run clean script before export (following wsl_bak_restore.ps1 approach)
        if ($RunCleanScript) {
            Write-Host "Running clean script..." -ForegroundColor Yellow
            wsl bash -c "cd ~ && sudo bash clean.sh"
        }

        # wsl --export requires the distribution to be stopped
        Write-Host "Stopping WSL distribution..." -ForegroundColor Yellow
        wsl --terminate $DistroName 2>$null
        wsl --shutdown

        # Simple export without animation (like wsl_bak_restore.ps1)
        if ($ShowProgress) {
            Write-Host "Executing backup... (this may take several minutes)" -ForegroundColor Cyan
        }

        # Use variable format that provides progress indication
        $exportCommand = "wsl --export `"$DistroName`" `"$ExportPath`""
        if ($ShowProgress) {
            Write-Host "Command: $exportCommand" -ForegroundColor Gray
        }
        Invoke-Expression $exportCommand

        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $ExportPath)) {
            throw "Export failed with exit code: $LASTEXITCODE"
        }

        $fileSize = (Get-Item $ExportPath).Length / 1GB
        Write-Host "`nBackup completed successfully!" -ForegroundColor Green
        Write-Host "  File: $ExportPath" -ForegroundColor White
        Write-Host "  Size: $([math]::Round($fileSize, 2)) GB" -ForegroundColor White
        return $true
    }
    catch {
        Write-Host "Export failed: $_" -ForegroundColor Red
        return $false
    }
}

function Import-WSLDistribution {
    param(
        [Parameter(Mandatory=$true)]
        [string]$DistroName,

        [Parameter(Mandatory=$true)]
        [string]$InstallDir,

        [Parameter(Mandatory=$true)]
        [string]$ImportFile,

        [bool]$UnregisterExisting = $true,
        [bool]$ShowProgress = $true
    )

    Write-Host "Importing WSL distribution '$DistroName' from: $ImportFile" -ForegroundColor Cyan

    try {
        # Unregister existing distribution if requested (like wsl_bak_restore.ps1)
        if ($UnregisterExisting) {
            Write-Host "Unregistering existing distribution..." -ForegroundColor Yellow
            wsl --unregister $DistroName 2>$null
        }

        # Create install directory if it doesn't exist
        if (-not (Test-Path $InstallDir)) {
            New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
            Write-Host "Created install directory: $InstallDir" -ForegroundColor Gray
        }

        # Import the distribution (simpler approach like wsl_bak_restore.ps1)
        if ($ShowProgress) {
            Write-Host "Executing restore... (this may take several minutes)" -ForegroundColor Cyan
            Write-Host "Importing distribution..." -ForegroundColor Yellow
        }

        $importResult = wsl --import $DistroName $InstallDir $ImportFile 2>&1

        if ($LASTEXITCODE -ne 0) {
            throw "Import failed with exit code $LASTEXITCODE. Error: $importResult"
        }

        Write-Host "`nRestore completed successfully!" -ForegroundColor Green
        Write-Host "  Distribution: $DistroName" -ForegroundColor White
        Write-Host "  Install path: $InstallDir" -ForegroundColor White

        return $true
    }
    catch {
        Write-Host "Import failed: $_" -ForegroundColor Red
        return $false
    }
}

function Get-WSLDistributionName {
    param([string]$PartialName = "Ubuntu")

    $wslList = (wsl -l -v 2>&1) -replace "`0" -join "`n"
    $distroLine = ($wslList -split "`n") | Where-Object { $_ -match $PartialName } | Select-Object -First 1

    if (-not $distroLine) {
        throw "No distribution found matching '$PartialName'"
    }

    return ($distroLine -replace '^\s*\*?\s*').Split()[0]
}

function Test-WSLAvailableSpace {
    param(
        [Parameter(Mandatory=$true)]
        [string]$DriveLetter,

        [string]$DistroName,
        [double]$Multiplier = 2.5
    )

    try {
        # Get current WSL size if distribution specified
        $requiredSpace = 5GB  # Default 5GB
        if ($DistroName) {
            $currentSize = (Get-ChildItem "$env:LOCALAPPDATA\Packages" -Recurse -Filter "ext4.vhdx" -ErrorAction SilentlyContinue |
                            Where-Object { $_.FullName -match "CanonicalGroupLimited" } |
                            Select-Object -First 1).Length
            if ($currentSize) {
                $requiredSpace = $currentSize * $Multiplier
            }
        }

        # Check drive space
        $drive = Get-PSDrive $DriveLetter -ErrorAction Stop
        $availableSpace = $drive.Free

        Write-Host "Drive ${DriveLetter}: Available: $([math]::Round($availableSpace/1GB, 2)) GB" -ForegroundColor White
        Write-Host "Required: $([math]::Round($requiredSpace/1GB, 2)) GB" -ForegroundColor White

        return ($availableSpace -gt $requiredSpace)
    }
    catch {
        Write-Host "Error checking disk space: $_" -ForegroundColor Red
        return $false
    }
}
# 检查管理员权限
function Test-Administrator {
    $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Host "❌ 错误: 需要管理员权限。请以管理员身份运行 PowerShell。" -ForegroundColor Red
        return $false
    }
    return $true
}
