#Requires -Version 5.1
# Junction Nexus -- one-time sync/rebalance utility
# Reads store paths from .junction-config.json in the nexus root.
# Usage:
#   .\balance.ps1            -- show status and create missing junctions
#   .\balance.ps1 -Rebalance -- also move models to equalise store sizes
#   .\balance.ps1 -Move <ModelName> <DriveLabel>  -- move one model to a specific store

param(
    [switch]$Rebalance,
    [string]$Move,
    [string]$ToStore
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$configPath = Join-Path $PSScriptRoot '..\junction-config.json'
if (-not (Test-Path $configPath)) { Write-Error "Config not found: $configPath"; exit 1 }
$cfg    = Get-Content $configPath -Raw | ConvertFrom-Json
$nexus  = $cfg.nexus
$stores = @{}
$cfg.stores.PSObject.Properties | ForEach-Object { $stores[$_.Name] = $_.Value }

function Get-ModelSizeGB($path) {
    $bytes = (Get-ChildItem $path -Recurse -File -EA SilentlyContinue | Measure-Object Length -Sum).Sum
    return [math]::Round($bytes / 1GB, 2)
}

function Set-Junction($name, $targetPath) {
    $jPath = Join-Path $nexus $name
    if (Test-Path $jPath) { Remove-Item $jPath -Force -Recurse }
    New-Item -ItemType Junction -Path $jPath -Target $targetPath | Out-Null
    Write-Host "  junction: $name --> $targetPath"
}

function Move-ModelToStore($name, $destLabel) {
    $destRoot = $stores[$destLabel]
    $destPath = Join-Path $destRoot $name
    # Find current physical location
    $jPath = Join-Path $nexus $name
    $j = Get-Item $jPath -Force -EA SilentlyContinue
    $srcPath = if ($j -and $j.LinkType -eq 'Junction') { $j.Target -join '' } else { $jPath }

    if ($srcPath -eq $destPath) { Write-Host "  $name already on $destLabel"; return }
    Write-Host "  Moving $name to $destLabel (this may take a while)..."
    Move-Item $srcPath $destPath
    Set-Junction $name $destPath
    Write-Host "  Done."
}

# --- Status ---
Write-Host "`n=== Store inventory ==="
$inventory = @{}
foreach ($label in $stores.Keys) {
    $path = $stores[$label]
    $models = Get-ChildItem $path -Directory -EA SilentlyContinue
    $totalGB = 0
    foreach ($m in $models) {
        $gb = Get-ModelSizeGB $m.FullName
        $inventory[$m.Name] = @{ Drive=$label; Path=$m.FullName; GB=$gb }
        $totalGB += $gb
    }
    Write-Host "  $label ($path): $($models.Count) models, $([math]::Round($totalGB,1)) GB"
}

# --- Sync: create missing junctions ---
Write-Host "`n=== Syncing junctions ==="
$created = 0
foreach ($name in $inventory.Keys) {
    $jPath = Join-Path $nexus $name
    if (-not (Test-Path $jPath)) {
        Set-Junction $name $inventory[$name].Path
        $created++
    }
}
if ($created -eq 0) { Write-Host "  All junctions present." }

# --- Verify ---
Write-Host "`n=== Verifying junctions ==="
$broken = 0
Get-ChildItem $nexus -Force | Where-Object { $_.LinkType -eq 'Junction' } | ForEach-Object {
    $target = $_.Target -join ''
    if (-not (Test-Path $target)) { Write-Host "  BROKEN: $($_.Name) --> $target"; $broken++ }
}
if ($broken -eq 0) { Write-Host "  All junctions healthy." }

# --- Single model move ---
if ($Move -and $ToStore) {
    Write-Host "`n=== Moving $Move to $ToStore ==="
    Move-ModelToStore $Move $ToStore
    exit 0
}

# --- Rebalance ---
if ($Rebalance) {
    Write-Host "`n=== Rebalancing ==="
    $byDrive = @{}
    foreach ($label in $stores.Keys) { $byDrive[$label] = @{ Models=@(); TotalGB=0 } }
    foreach ($name in $inventory.Keys) {
        $d = $inventory[$name].Drive
        $byDrive[$d].Models += $name
        $byDrive[$d].TotalGB += $inventory[$name].GB
    }

    # Sort drives by total size; move largest outlier model from heaviest to lightest
    $sorted = $byDrive.GetEnumerator() | Sort-Object { $_.Value.TotalGB }
    $lightest = $sorted | Select-Object -First 1
    $heaviest = $sorted | Select-Object -Last 1

    $diff = $heaviest.Value.TotalGB - $lightest.Value.TotalGB
    if ($diff -lt 5) {
        Write-Host "  Stores are balanced within 5 GB (diff: $([math]::Round($diff,1)) GB). Nothing to do."
    } else {
        # Find largest model on heaviest drive that fits within half the gap
        $candidate = $heaviest.Value.Models |
            ForEach-Object { [PSCustomObject]@{ Name=$_; GB=$inventory[$_].GB } } |
            Where-Object { $_.GB -le ($diff / 2) } |
            Sort-Object GB -Descending | Select-Object -First 1
        if ($candidate) {
            Write-Host "  Moving $($candidate.Name) ($($candidate.GB) GB): $($heaviest.Key) --> $($lightest.Key)"
            Move-ModelToStore $candidate.Name $lightest.Key
        } else {
            Write-Host "  No single model can reduce imbalance. Use -Move <model> -ToStore <label> manually."
        }
    }
}

Write-Host "`nDone."
