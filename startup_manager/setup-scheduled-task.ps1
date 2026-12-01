# Windows Scheduled Task Setup
# ==================================================================
# Purpose:  Create or remove a scheduled task that launches a VBS
#           script at user logon (truly hidden, no console flash).
#
# Usage:
#   .\setup-scheduled-task.ps1           # interactive menu
#   .\setup-scheduled-task.ps1 -Force    # create directly
#   .\setup-scheduled-task.ps1 -Remove   # remove the task
#   .\setup-scheduled-task.ps1 -Status   # check task status
#
# Architecture:
#   Scheduled Task (AtLogOn trigger)
#     -> wscript.exe //B startup-sequence.vbs  (truly hidden, no flash)
#
# Why VBS + scheduled task:
#   - Task Scheduler: reliable logon trigger with error codes
#   - VBS shell.Run(mode=0): guaranteed invisible, no console flash
# ==================================================================

#requires -Version 7

param(
    [switch]$Remove,
    [switch]$Status,
    [switch]$Force    # skip confirmation when replacing existing task
)

$ErrorActionPreference = "Stop"

# ─── Path Configuration ────────────────────────────────────────────
$LAUNCHER_VBS = "E:\__work\__frequently\__ezAICompany\startup_manager\startup-sequence.vbs"
$TASK_NAME    = "StartupSequence"

# ─── Helpers ───────────────────────────────────────────────────────

function Write-Info  { param([string]$M) Write-Host "[INFO]  $M" -ForegroundColor DarkGray }
function Write-Ok    { param([string]$M) Write-Host "[OK]    $M" -ForegroundColor Green }
function Write-Warn  { param([string]$M) Write-Host "[WARN]  $M" -ForegroundColor Yellow }
function Write-Err   { param([string]$M) Write-Host "[ERROR] $M" -ForegroundColor Red }
function Write-Banner { Write-Host "`n=== Scheduled Task Setup ===" -ForegroundColor Cyan }

function Get-TaskStatus {
    <#
    .SYNOPSIS
    Return a hashtable of task status, or $null if the task doesn't exist.
    Uses native PowerShell cmdlets — no schtasks output parsing needed.
    #>
    $task = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
    if (-not $task) { return $null }

    $info = Get-ScheduledTaskInfo -TaskName $TASK_NAME -ErrorAction SilentlyContinue

    $result = @{
        Name       = $TASK_NAME
        State      = $task.State.ToString()
        Principal  = $task.Principal.UserId
        LogonType  = $task.Principal.LogonType.ToString()
        RunLevel   = $task.Principal.RunLevel.ToString()
        LastRun    = if ($info -and $info.LastRunTime -gt (Get-Date '2000-01-01')) { $info.LastRunTime.ToString('yyyy-MM-dd HH:mm:ss') } else { "never" }
        LastResult = if ($info) { "0x{0:X8}" -f $info.LastTaskResult } else { "unknown" }
        LastResultDecoded = ""
    }

    # Decode result codes
    if ($info) {
        switch ($info.LastTaskResult) {
            0           { $result.LastResultDecoded = "Success" }
            1           { $result.LastResultDecoded = "Unknown error / incorrect function" }
            2           { $result.LastResultDecoded = "File not found (check pwsh / script paths)" }
            267011      { $result.LastResultDecoded = "Task has not yet run (pending)" }
            0x80070002  { $result.LastResultDecoded = "File not found (0x80070002)" }
            0x8007010B  { $result.LastResultDecoded = "Directory name is invalid" }
            0x800704DD  { $result.LastResultDecoded = "Not logged on interactively" }
            default     { $result.LastResultDecoded = "See Task Scheduler for details" }
        }
    }
    return $result
}

# ─── Status ────────────────────────────────────────────────────────

function Show-Status {
    Write-Banner
    $status = Get-TaskStatus
    if (-not $status) {
        Write-Warn "Scheduled task '$TASK_NAME' does not exist."
        Write-Host ""
        Write-Info "Create it with: .\setup-scheduled-task.ps1"
        return
    }
    Write-Host "  Task Name:   $($status.Name)" -ForegroundColor White
    Write-Host "  State:       $($status.State)" -ForegroundColor White
    Write-Host "  Run As:      $($status.Principal) ($($status.LogonType), $($status.RunLevel))" -ForegroundColor White
    Write-Host "  Last Run:    $($status.LastRun)" -ForegroundColor White
    Write-Host "  Last Result: $($status.LastResult) — $($status.LastResultDecoded)" -ForegroundColor $(if ($status.LastResultDecoded -eq 'Success') { 'Green' } else { 'Yellow' })

    Write-Host ""

    # Quick tips
    Write-Info "To run now: Start-ScheduledTask -TaskName '$TASK_NAME'"
}

# ─── Create ────────────────────────────────────────────────────────

function New-Task {
    Write-Banner
    Write-Info "Configuring scheduled task for auto-start at logon..."

    # --- Pre-flight checks ---
    if (-not (Test-Path $LAUNCHER_VBS)) {
        Write-Err "VBS script not found at: $LAUNCHER_VBS"
        exit 1
    }

    # --- Check for existing task ---
    $existing = Get-TaskStatus
    if ($existing) {
        if (-not $Force) {
            Write-Warn "Scheduled task '$TASK_NAME' already exists."
            Write-Info "  State: $($existing.State)"
            Write-Info "  Last Run: $($existing.LastRun)"
            $confirm = Read-Host "Overwrite? (y/N)"
            if ($confirm -ne "y" -and $confirm -ne "Y") {
                Write-Info "Aborted by user."
                return
            }
        }
        Write-Info "Removing existing task..."
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false -ErrorAction Stop
        Write-Ok "Existing task removed."
    }

    # --- Configure task components ---
    # wscript.exe //B runs VBS in batch mode — no dialogs, no console.
    # The VBS then calls pwsh with shell.Run(mode=0) for truly hidden launch.
    $wscriptArgs = '//B "{0}"' -f $LAUNCHER_VBS

    $action    = New-ScheduledTaskAction -Execute "wscript.exe" -Argument $wscriptArgs
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal `
        -UserId $env:USERNAME `
        -LogonType Interactive `
        -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -Compatibility Win8

    Write-Info "Task Name:  $TASK_NAME"
    Write-Info "Run As:     $env:USERNAME (Interactive, Limited)"
    Write-Info "Trigger:    At user logon"
    Write-Info "Action:     wscript.exe"
    Write-Info "Arguments:  $wscriptArgs"
    Write-Info "Target:     $LAUNCHER_VBS"

    # --- Register task ---
    try {
        Register-ScheduledTask `
            -TaskName $TASK_NAME `
            -Action $action `
            -Trigger $trigger `
            -Principal $principal `
            -Settings $settings `
            -Force `
            -ErrorAction Stop | Out-Null

        Write-Ok "Scheduled task '$TASK_NAME' created successfully."
        Write-Host ""
        Write-Info "VBS will launch hidden when you log into Windows."
        Write-Host ""
        Write-Info "To verify after next logon:"
        Write-Info "  .\setup-scheduled-task.ps1 -Status"
        Write-Host ""
        Write-Info "To trigger right now (without logging off):"
        Write-Info "  Start-ScheduledTask -TaskName '$TASK_NAME'"
    } catch {
        Write-Err "Failed to create scheduled task: $_"
        Write-Host ""
        Write-Info "Possible causes:"
        Write-Info "  - Task Scheduler service is not running"
        Write-Info "  - Permissions issue (try Admin, though not required)"
        Write-Info "  - Task name conflict with another task"
        exit 1
    }
}

# ─── Remove ────────────────────────────────────────────────────────

function Remove-Task {
    Write-Banner
    $existing = Get-TaskStatus
    if (-not $existing) {
        Write-Warn "Scheduled task '$TASK_NAME' does not exist. Nothing to remove."
        return
    }

    Write-Info "Removing scheduled task '$TASK_NAME'..."
    try {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false -ErrorAction Stop
        Write-Ok "Scheduled task '$TASK_NAME' removed."
        Write-Info "Task will no longer auto-start at logon."
    } catch {
        Write-Err "Failed to remove task: $_"
        exit 1
    }
}

# ─── Menu ───────────────────────────────────────────────────────────

function Write-Menu {
    $existing = Get-TaskStatus
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Scheduled Task Manager                 " -ForegroundColor Cyan
    Write-Host "  Task: $TASK_NAME" -ForegroundColor DarkGray
    if ($existing) {
        Write-Host "  State: $($existing.State)  |  Last: $($existing.LastRun)  |  Result: $($existing.LastResultDecoded)" -ForegroundColor $(if ($existing.LastResultDecoded -eq 'Success') { 'Green' } else { 'Yellow' })
    } else {
        Write-Host "  State: NOT CONFIGURED" -ForegroundColor Red
    }
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [1] Create / Recreate   — register scheduled task" -ForegroundColor Green
    Write-Host "  [2] Remove              — unregister scheduled task" -ForegroundColor Red
    Write-Host "  [3] Status              — show task details + daemon log" -ForegroundColor Yellow
    Write-Host "  [0] Exit" -ForegroundColor Gray
    Write-Host ""
}

function Show-InteractiveMenu {
    while ($true) {
        try { Clear-Host } catch { Write-Host "" }
        Write-Menu

        $choice = Read-Host "Select an option"

        switch ($choice) {
            "1" { New-Task }
            "2" { Remove-Task }
            "3" { Show-Status }
            "0" {
                Write-Host "`nBye." -ForegroundColor Cyan
                exit 0
            }
            { [string]::IsNullOrWhiteSpace($_) } {
                # If stdin is piped (non-interactive), exit. Otherwise redisplay.
                if ([Console]::IsInputRedirected) {
                    Write-Host "Bye." -ForegroundColor Cyan
                    exit 0
                }
                # Interactive: just pressing Enter — redisplay silently
            }
            default {
                Write-Host "`nInvalid option. Choose 0-3." -ForegroundColor Red
            }
        }

        Write-Host "`nPress Enter to return to menu..." -ForegroundColor DarkGray
        Read-Host | Out-Null
    }
}

# ─── Main ──────────────────────────────────────────────────────────

if ($Status) {
    Show-Status
} elseif ($Remove) {
    Remove-Task
} elseif ($Force) {
    # -Force without menu: create directly ($Force is already $true from param)
    New-Task
} else {
    Show-InteractiveMenu
}
