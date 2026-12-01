<#
.SYNOPSIS
Batch-commit and push a list of git repositories, with optional auto-discovery.

.DESCRIPTION
For each repository to process, the script runs:
  1. `git add .` to stage all changes (untracked + tracked modifications).
  2. `git commit -m <Message>` to create a single batch commit.
  3. `git push` to push the new commit(s) to the upstream tracking branch.

Repositories with a clean working tree are skipped (no commit/push performed).
Each step's outcome is logged with a coloured [TAG] prefix.
A failure in one repo does not stop processing of the others.

There are two ways to specify which repositories to process:
  - -RepoPaths  : an explicit list of repository paths.
  - -Root       : a workspace directory; the script discovers git repos inside
                  it and only processes those with pending changes.

.PARAMETER RepoPaths
One or more absolute paths to git repositories. Each must contain a .git directory.
Mutually exclusive with -Root. If neither -RepoPaths nor -Root is given, the script
defaults to -Root <current directory>.

.PARAMETER Root
Absolute path to a workspace directory. The script scans immediate subdirectories
for git repositories (use -Recurse for nested) and processes those with pending
changes. Mutually exclusive with -RepoPaths. Defaults to the current directory.

.PARAMETER Recurse
When -Root is supplied, scan subdirectories recursively instead of one level.

.PARAMETER Message
Commit message used for every repo. When omitted, the script prompts for it
interactively; pressing Enter accepts the default
'batch commit yyyy-mm-dd HH:mm:ss'.

.EXAMPLE
pwsh -File .\batch-commit-push.ps1 `
    -RepoPaths 'E:\repo1','E:\repo2','E:\repo3','E:\repo4'

.EXAMPLE
# Auto-discover git repos under a workspace and process those with changes:
pwsh -File .\batch-commit-push.ps1 -Root 'E:\__electric\__workspace\coding'

.EXAMPLE
# Recursive scan for nested git repos:
pwsh -File .\batch-commit-push.ps1 -Root 'E:\projects' -Recurse
#>
[CmdletBinding(DefaultParameterSetName = 'ByRoot')]
param(
    [Parameter(Position = 0, ParameterSetName = 'ByPaths')]
    [string[]]$RepoPaths,

    [Parameter(ParameterSetName = 'ByRoot')]
    [string]$Root = (Get-Location).Path,

    [Parameter(ParameterSetName = 'ByRoot')]
    [switch]$Recurse,

    [Parameter()]
    [string]$Message
)

$ErrorActionPreference = 'Continue'

# Resolve the git executable once. Depending on how the script is launched
# (e.g. double-click from explorer.exe), git.exe may not be on the inherited PATH.
$git = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue).Source
if (-not $git) {
    $candidates = @(
        "$env:ProgramFiles\Git\cmd\git.exe",
        "$env:ProgramFiles\Git\bin\git.exe",
        "${env:ProgramFiles(x86)}\Git\cmd\git.exe"
    )
    $git = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $git) {
    Write-Host "[FAIL] git.exe not found. Install Git or add it to PATH." -ForegroundColor Red
    exit 1
}
Write-Host "Using git: $git" -ForegroundColor DarkGray

# Commit message: ask the user; an empty answer falls back to a timestamped default.
if (-not $Message) {
    $defaultMessage = 'batch commit {0}' -f (Get-Date -Format 'yyyy-MM-dd:HH:mm:ss')
    $input = Read-Host "Commit message (Enter for '$defaultMessage')"
    if ([string]::IsNullOrWhiteSpace($input)) {
        $Message = $defaultMessage
    } else {
        $Message = $input.Trim()
    }
    Write-Host "Commit message: $Message" -ForegroundColor Cyan
}

# Auto-discovery when -Root is used (parameter set 'ByRoot')
if ($PSCmdlet.ParameterSetName -eq 'ByRoot') {
    if (-not (Test-Path -LiteralPath $Root)) {
        Write-Host "[FAIL] Root path does not exist: $Root" -ForegroundColor Red
        exit 1
    }

    Write-Host "Scanning for git repos with pending changes under: $Root" -ForegroundColor Cyan
    Write-Host ""

    $gciArgs = @{
        LiteralPath = $Root
        Directory   = $true
        ErrorAction = 'SilentlyContinue'
    }
    if ($Recurse) { $gciArgs.Recurse = $true }

    $RepoPaths = @(Get-ChildItem @gciArgs | ForEach-Object {
            $gitPath = Join-Path $_.FullName '.git'
            if (Test-Path $gitPath) {
                Push-Location -LiteralPath $_.FullName
                try {
                    $status = & $git status --porcelain 2>&1
                    if ($status -and $LASTEXITCODE -eq 0) {
                        Write-Host "  [+] $($_.FullName)" -ForegroundColor Green
                        $_.FullName
                    }
                } finally {
                    Pop-Location
                }
            }
        })

    # The root directory itself may also be a git repo
    if (Test-Path (Join-Path $Root '.git')) {
        Push-Location -LiteralPath $Root
        try {
            $status = & $git status --porcelain 2>&1
            if ($status -and $LASTEXITCODE -eq 0 -and $RepoPaths -notcontains $Root) {
                Write-Host "  [+] $Root" -ForegroundColor Green
                $RepoPaths = @($Root) + $RepoPaths
            }
        } finally {
            Pop-Location
        }
    }

    Write-Host ""
    if (-not $RepoPaths -or $RepoPaths.Count -eq 0) {
        Write-Host "No git repos with pending changes found under $Root" -ForegroundColor Yellow
        exit 0
    }
    Write-Host "Processing $($RepoPaths.Count) repo(s):" -ForegroundColor Cyan
}

foreach ($repo in $RepoPaths) {
    Write-Host ''
    Write-Host "=== $repo ===" -ForegroundColor Cyan

    if (-not (Test-Path -LiteralPath $repo)) {
        Write-Host '  [SKIP] Path does not exist' -ForegroundColor Yellow
        continue
    }

    Push-Location -LiteralPath $repo
    try {
        # Verify it is a git working tree
        $null = & $git rev-parse --git-dir 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host '  [SKIP] Not a git repository' -ForegroundColor Yellow
            continue
        }

        # Skip when there is nothing to commit
        $porcelain = & $git status --porcelain
        if ([string]::IsNullOrWhiteSpace($porcelain)) {
            Write-Host '  [SKIP] Working tree clean' -ForegroundColor Yellow
            continue
        }

        Write-Host '  Pending changes:'
        ($porcelain -split "`r?`n") | Where-Object { $_ } |
            ForEach-Object { Write-Host "    $_" }

        # git add .
        Write-Host '  -> git add .' -ForegroundColor DarkGray
        $null = & $git add . 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host '  [FAIL] git add failed' -ForegroundColor Red
            continue
        }

        # Verify something is staged; if not, skip cleanly
        $null = & $git diff --cached --quiet 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host '  [SKIP] Nothing staged after git add .' -ForegroundColor Yellow
            continue
        }

        # git commit
        Write-Host '  -> git commit' -ForegroundColor DarkGray
        $null = & $git commit -m $Message 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host '  [FAIL] git commit failed' -ForegroundColor Red
            continue
        }

        # git push
        Write-Host '  -> git push' -ForegroundColor DarkGray
        $null = & $git push 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host '  [FAIL] git push failed' -ForegroundColor Red
            continue
        }

        Write-Host '  [OK] Pushed' -ForegroundColor Green
    }
    finally {
        Pop-Location
    }
}

Write-Host ''
Write-Host '=== All repositories processed ===' -ForegroundColor Cyan

# Keep the window open when launched by double-click (parent = explorer.exe)
try {
    $parentPid = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
    $parentName = (Get-CimInstance Win32_Process -Filter "ProcessId=$parentPid").Name
    if ($parentName -match '^(explorer|cmd)\.exe$') {
        Read-Host "`nPress Enter to exit"
    }
} catch { }


