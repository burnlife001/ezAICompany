# 读取远程仓库列表
$configPath = Join-Path $PSScriptRoot "remoteList.cfg"
if (-not (Test-Path $configPath)) {
    Write-Host "[错误] 找不到 remoteList.cfg"
    exit 1
}
$remoteList = Get-Content $configPath | ForEach-Object { $_.TrimEnd([char]13).Trim('"', ',', ' ') } | Where-Object { $_ -ne "" }

# 解析仓库名称（去掉引号、逗号等）
function Get-RepoName($url) {
    $name = ($url -split '/')[-1]
    $name = $name -replace '[\s",]', ''
    return ($name -replace '\.git$', '')
}

# 显示菜单
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "       危险操作 - Force Push 菜单" -ForegroundColor Red
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$menuItems = @()
for ($i = 0; $i -lt $remoteList.Count; $i++) {
    $repoName = Get-RepoName $remoteList[$i]
    $menuItems += $repoName
    Write-Host "  $($i + 1). 覆盖 $repoName" -ForegroundColor Yellow
}
Write-Host "  $($remoteList.Count + 1). 覆盖所有仓库" -ForegroundColor Red
Write-Host "  0. 退出"
Write-Host ""

$choice = Read-Host "请选择操作"
if ($choice -eq "0") { exit }

# 确定要操作的仓库
$targetRepos = @()
if ($choice -eq ([string]($remoteList.Count + 1))) {
    $targetRepos = $remoteList
} elseif ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $remoteList.Count) {
    $targetRepos = @($remoteList[[int]$choice - 1])
} else {
    Write-Host "[错误] 无效选择"
    exit 1
}

# 执行 force push
foreach ($repo in $targetRepos) {
    # 清理 URL 中的引号和空格
    $cleanRepo = $repo -replace '[\s",]', ''
    $repoName = Get-RepoName $cleanRepo
    $repoPath = Join-Path $PWD $repoName

    if (-not (Test-Path $repoPath)) {
        Write-Host "[跳过] $repoName 文件夹不存在" -ForegroundColor Yellow
        continue
    }

    Write-Host ""
    Write-Host "==> 正在覆盖 $repoName ..." -ForegroundColor Red

    # 进入仓库目录
    Push-Location $repoPath

    # Remove .git directory
    Remove-Item -Recurse -Force .git -ErrorAction SilentlyContinue

    # Reinitialize git repository
    git init
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] git init 失败" -ForegroundColor Red
        Pop-Location
        continue
    }

    # Remove nested .git directories (they cause "unable to index" errors)
    Get-ChildItem -Recurse -Directory | ForEach-Object {
        if ($_.Name -eq '.git' -and $_.FullName -ne (Join-Path $PWD '.git')) {
            Remove-Item -Recurse -Force $_.FullName
        }
    }

    # Add original remote
    git remote add origin $cleanRepo
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] git remote add 失败" -ForegroundColor Red
        Pop-Location
        continue
    }

    # Add all files in this directory
    git add .
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] git add 失败" -ForegroundColor Red
        Pop-Location
        continue
    }

    # Set execute permission for .sh files (Windows git doesn't preserve exec bit automatically)
    Get-ChildItem -Recurse -File -Filter "*.sh" | ForEach-Object {
        git update-index --chmod=+x $_.FullName.Substring($PWD.Path.Length + 1)
    }

    # Commit with message "ORG"
    git commit -m "ORG"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] git commit 失败" -ForegroundColor Red
        Pop-Location
        continue
    }

    # Force push
    git push -f -u origin master
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] git push 失败" -ForegroundColor Red
        Pop-Location
        continue
    }

    # 返回上级目录
    Pop-Location

    Write-Host "==> $repoName 完成" -ForegroundColor Green
}

Write-Host ""
Write-Host "全部完成!" -ForegroundColor Green
