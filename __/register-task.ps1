#Requires -Version 5.1
# Registers the auto-intake watcher as a Windows scheduled task (at logon).
# Run once after initial setup. Safe to re-run -- uses -Force to overwrite.

$scriptDir  = $PSScriptRoot
$watchScript = Join-Path $scriptDir 'watch-intake.ps1'

if (-not (Test-Path $watchScript)) {
    Write-Error "watch-intake.ps1 not found at $watchScript"
    exit 1
}

# Derive a unique task name from the nexus path to avoid collisions
$configPath = Join-Path $scriptDir '..\junction-config.json'
$cfg        = Get-Content $configPath -Raw | ConvertFrom-Json
$nexusLeaf  = Split-Path $cfg.nexus -Leaf
$taskName   = "JunctionNexus-Watcher-$nexusLeaf"

$action   = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$watchScript`""
$trigger  = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 5 `
    -RestartInterval (New-TimeSpan -Minutes 2) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger `
    -Settings $settings -Force | Out-Null

Write-Host "Registered: $taskName"
Write-Host "To start now: Start-ScheduledTask -TaskName '$taskName'"
