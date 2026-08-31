#Requires -Version 5.1
# Junction Nexus -- sync/rebalance utility (adapter over __\lib\nexus-core.ps1)
# Reads store paths from .junction-config.json in the nexus root.
# Usage:
#   .\balance.ps1                          -- show status and create missing junctions
#   .\balance.ps1 -Rebalance               -- also move models to equalise store sizes
#   .\balance.ps1 -Move <Model> -ToStore <Label>  -- move one model to a specific store

param(
    [switch]$Rebalance,
    [string]$Move,
    [string]$ToStore
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\nexus-core.ps1')

$configPath = Join-Path $PSScriptRoot '..\junction-config.json'
if (-not (Test-Path $configPath)) { Write-Error "Config not found: $configPath"; exit 1 }
$cfg    = Get-Content $configPath -Raw | ConvertFrom-Json
$nexus  = $cfg.nexus
$stores = @{}
$cfg.stores.PSObject.Properties | ForEach-Object { $stores[$_.Name] = $_.Value }

function Move-ModelToStore {
    param([string]$name, [string]$destLabel)
    $destPath = Join-Path $stores[$destLabel] $name
    $jPath    = Join-Path $nexus $name
    $j        = Get-Item $jPath -Force -EA SilentlyContinue
    $srcPath  = if ($j -and $j.LinkType -eq 'Junction') { $j.Target -join '' } else { $jPath }

    if ($srcPath -eq $destPath) { Write-Host "  $name already on $destLabel"; return }
    Write-Host "  Moving $name to $destLabel (this may take a while)..."
    $result = Move-NexusItem $srcPath $destPath
    if ($result -eq 'moved') {
        Set-NexusJunction $jPath $destPath
        Write-Host "  Done."
    }
}

# --- Status ---
Write-Host "`n=== Store inventory ==="
$inventory = Get-NexusInventory $stores
foreach ($label in $stores.Keys) {
    $labelItems = @($inventory.GetEnumerator() | Where-Object { $_.Value.Label -eq $label })
    $totalBytes = ($labelItems | ForEach-Object { $_.Value.Bytes } | Measure-Object -Sum).Sum
    $totalGB    = [math]::Round($totalBytes / 1GB, 1)
    Write-Host "  $label ($($stores[$label])): $($labelItems.Count) models, $totalGB GB"
}

# --- Sync: create missing junctions ---
Write-Host "`n=== Syncing junctions ==="
$created = 0
foreach ($name in $inventory.Keys) {
    $jPath = Join-Path $nexus $name
    if (-not (Test-Path $jPath)) {
        Set-NexusJunction $jPath $inventory[$name].Path
        Write-Host "  junction: $name --> $($inventory[$name].Path)"
        $created++
    }
}
if ($created -eq 0) { Write-Host "  All junctions present." }

# --- Verify ---
Write-Host "`n=== Verifying junctions ==="
$broken = Get-BrokenJunctions $nexus
if ($broken.Count -eq 0) {
    Write-Host "  All junctions healthy."
} else {
    foreach ($b in $broken) { Write-Host "  BROKEN: $($b.Name) --> $($b.TargetPath)" }
}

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
    foreach ($label in $stores.Keys) { $byDrive[$label] = @{ Models=@(); TotalGB=[double]0 } }
    foreach ($name in $inventory.Keys) {
        $d  = $inventory[$name].Label
        $gb = [math]::Round($inventory[$name].Bytes / 1GB, 2)
        $byDrive[$d].Models += $name
        $byDrive[$d].TotalGB += $gb
    }

    $sorted   = $byDrive.GetEnumerator() | Sort-Object { $_.Value.TotalGB }
    $lightest = ($sorted | Select-Object -First 1).Key
    $heaviest = ($sorted | Select-Object -Last 1).Key

    $diff = $byDrive[$heaviest].TotalGB - $byDrive[$lightest].TotalGB
    if ($diff -lt 5) {
        Write-Host "  Balanced within 5 GB (diff: $([math]::Round($diff,1)) GB). Nothing to do."
    } else {
        $candidate = $byDrive[$heaviest].Models |
            ForEach-Object { [PSCustomObject]@{ Name=$_; GB=[math]::Round($inventory[$_].Bytes / 1GB, 2) } } |
            Where-Object { $_.GB -le ($diff / 2) } |
            Sort-Object GB -Descending | Select-Object -First 1
        if ($candidate) {
            Write-Host "  Moving $($candidate.Name) ($($candidate.GB) GB): $heaviest --> $lightest"
            Move-ModelToStore $candidate.Name $lightest
        } else {
            Write-Host "  No single model can reduce imbalance. Use -Move <model> -ToStore <label> manually."
        }
    }
}

Write-Host "`nDone."
