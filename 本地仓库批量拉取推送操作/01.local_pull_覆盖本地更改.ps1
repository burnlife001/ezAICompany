# 读取远程仓库列表
$configPath = Join-Path $PSScriptRoot "remoteList.cfg"
if (-not (Test-Path $configPath)) {
    Write-Host "[错误] 找不到 remoteList.cfg"
    exit 1
}
$remoteList = Get-Content $configPath | ForEach-Object { $_.TrimEnd([char]13).Trim('"', ',', ' ') } | Where-Object { $_ -ne "" }

$anyFailed = $false

# 克隆
foreach ($repo in $remoteList) {
    $repoName = ($repo -split '/')[-1] -replace '\.git[,"]*$', ''
    if (-not (Test-Path $repoName)) {
        Write-Host -NoNewline "==> Cloning $repoName ... "
        git clone $repo 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[失败]" -ForegroundColor Red
            $anyFailed = $true
        } else {
            Write-Host "[成功]" -ForegroundColor Green
        }
    }
}

# Pull
$count = 0
foreach ($repo in $remoteList) {
    $repoName = ($repo -split '/')[-1] -replace '\.git[,"]*$', ''
    if (Test-Path $repoName) {
        $count++
        Write-Host -NoNewline "==> $count Pulling $repoName ... "
        Push-Location $repoName
        git reset --hard 2>&1 | Out-Null
        $resetFailed = $LASTEXITCODE -ne 0
        git pull 2>&1 | Out-Null
        $pullFailed = $LASTEXITCODE -ne 0
        Pop-Location
        if ($resetFailed -or $pullFailed) {
            Write-Host "[失败]" -ForegroundColor Red
            $anyFailed = $true
        } else {
            Write-Host "[成功]" -ForegroundColor Green
        }
    }
}

Write-Host ""
if ($anyFailed) {
    Write-Host "有失败，请检查上面输出" -ForegroundColor Yellow
} else {
    Write-Host "全部成功！" -ForegroundColor Green
}
