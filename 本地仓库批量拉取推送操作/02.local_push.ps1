# Read remote repo list
$configPath = Join-Path $PSScriptRoot "remoteList.cfg"
if (-not (Test-Path $configPath)) {
    Write-Host "[Error] remoteList.cfg not found"
    exit 1
}
$remoteList = Get-Content $configPath | ForEach-Object { $_.TrimEnd([char]13).Trim('"', ',', ' ') } | Where-Object { $_ -ne "" }

$count = 0
$msg = ""

# Test mode: print success conditions
$testMode = $false
if ($testMode) {
    Write-Host "=== TEST: Success Conditions ===" -ForegroundColor Cyan
    Write-Host "Success: git add exit=0 AND git commit exit=0 AND git push exit=0"
    Write-Host "If all pass -> [Success]"
    Write-Host "If any fails -> [Failed]"
    Write-Host "===============================" -ForegroundColor Cyan
    Write-Host ""
}

foreach ($repo in $remoteList) {
    $repoName = ($repo -split "/")[-1]
    $repoName = $repoName -replace '\.git[.," -]*$', ''
    $repoName = $repoName.Trim()
    $repoPath = Join-Path $PSScriptRoot $repoName

    if ((Test-Path $repoPath -PathType Container) -and (Test-Path (Join-Path $repoPath ".git"))) {
        Push-Location $repoPath

        # First check: git add then check status
        git add .
        Get-ChildItem -Recurse -File -Filter "*.sh" | ForEach-Object {
            $rel = $_.FullName.Substring($PWD.Path.Length + 1)
            git update-index --chmod=+x "$rel" 2>$null
        }

        $statusOutput = git status --porcelain 2>$null
        $hasChanges = ($null -ne $statusOutput) -and ($statusOutput -ne "")
        Pop-Location

        if (-not $hasChanges) {
            Write-Host "[SKIP] $repoName - no changes" -ForegroundColor Yellow
            continue
        }

        # Has changes, ask for message only once
        if ($msg -eq "") {
            $msg = Read-Host "Enter commit message"
        }

        $count++
        Write-Host "==> $count Pushing $repoName"
        Push-Location $repoPath

        git add .
        $addExitCode = $LASTEXITCODE
        $addFailed = $addExitCode -ne 0

        git commit -m "$msg" 2>$null
        $commitExitCode = $LASTEXITCODE
        $commitFailed = $commitExitCode -ne 0

        git push 2>$null
        $pushExitCode = $LASTEXITCODE
        $pushFailed = $pushExitCode -ne 0

        Pop-Location

        # Test output
        if ($testMode) {
            Write-Host "[TEST] Conditions:" -ForegroundColor Cyan
            $addColor = if ($addFailed) { "Red" } else { "Green" }
            $commitColor = if ($commitFailed) { "Red" } else { "Green" }
            $pushColor = if ($pushFailed) { "Red" } else { "Green" }
            Write-Host "  addFailed=$addFailed (add=$addExitCode)" -ForegroundColor $addColor
            Write-Host "  commitFailed=$commitFailed (commit=$commitExitCode)" -ForegroundColor $commitColor
            Write-Host "  pushFailed=$pushFailed (push=$pushExitCode)" -ForegroundColor $pushColor
            Write-Host ""
        }

        if ($addFailed -or $commitFailed -or $pushFailed) {
            Write-Host "[FAILED] $repoName" -ForegroundColor Red
        } else {
            Write-Host "[SUCCESS] $repoName" -ForegroundColor Green
        }
        Write-Host ""
    } else {
        Write-Host "[SKIP] $repoName not found or not a git repo" -ForegroundColor Yellow
    }
}

Write-Host "Done!"
