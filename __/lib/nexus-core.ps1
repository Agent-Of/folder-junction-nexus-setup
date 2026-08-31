#Requires -Version 5.1
# nexus-core.ps1 -- Generic NTFS directory-junction nexus primitives.
# Neutral terminology: item / source / store / nexus.
# No application-specific assumptions (no download logic, no model naming).
# Dot-source this from adapter scripts.

Set-StrictMode -Version Latest

# Returns total bytes used by all direct subdirectories of $StorePath.
function Get-StoreUsageBytes {
    param([string]$StorePath)
    $total = [long]0
    Get-ChildItem $StorePath -Directory -EA SilentlyContinue | ForEach-Object {
        $total += (Get-ChildItem $_.FullName -Recurse -File -EA SilentlyContinue |
            Measure-Object Length -Sum).Sum
    }
    return $total
}

# $Stores: hashtable of label => path. Returns the label whose store uses fewest bytes.
function Get-LighterStore {
    param([hashtable]$Stores)
    $lightest = $null
    $minBytes = [long]::MaxValue
    foreach ($label in $Stores.Keys) {
        $bytes = Get-StoreUsageBytes $Stores[$label]
        if ($bytes -lt $minBytes) { $minBytes = $bytes; $lightest = $label }
    }
    return $lightest
}

# Moves $SrcPath to $DestPath.  Non-destructive: if $DestPath already exists the
# source is left intact and the caller must resolve the conflict.
# Returns: 'moved' | 'conflict' | 'error'
function Move-NexusItem {
    param(
        [string]$SrcPath,
        [string]$DestPath,
        [scriptblock]$Logger = { param($m) Write-Host $m }
    )
    if (Test-Path $DestPath) {
        & $Logger "CONFLICT: destination already exists -- source left intact: $SrcPath"
        & $Logger "  Existing destination: $DestPath"
        & $Logger "  Resolve manually: verify both trees are equivalent, then remove one and re-run."
        return 'conflict'
    }
    for ($i = 1; $i -le 5; $i++) {
        try {
            Move-Item $SrcPath $DestPath -EA Stop
            & $Logger "Moved: $SrcPath --> $DestPath"
            return 'moved'
        } catch {
            & $Logger "  move attempt $i failed: $_"
            if ($i -lt 5) { Start-Sleep -Seconds 10 }
        }
    }
    & $Logger "ERROR: could not move after 5 attempts: $SrcPath"
    return 'error'
}

# Creates (or replaces) an NTFS directory junction at $JunctionPath pointing to $TargetPath.
function Set-NexusJunction {
    param(
        [string]$JunctionPath,
        [string]$TargetPath
    )
    if (Test-Path $JunctionPath) { Remove-Item $JunctionPath -Force -Recurse }
    New-Item -ItemType Junction -Path $JunctionPath -Target $TargetPath | Out-Null
}

# Returns an array of [PSCustomObject]@{Name; JunctionPath; TargetPath} for every broken junction
# (junction exists but its target does not) directly under $NexusPath.
function Get-BrokenJunctions {
    param([string]$NexusPath)
    $broken = @()
    Get-ChildItem $NexusPath -Force | Where-Object { $_.LinkType -eq 'Junction' } | ForEach-Object {
        $target = $_.Target -join ''
        if (-not (Test-Path $target)) {
            $broken += [PSCustomObject]@{ Name=$_.Name; JunctionPath=$_.FullName; TargetPath=$target }
        }
    }
    return $broken
}

# Scans all stores and returns a hashtable: itemName => @{Label; Path; Bytes}.
# When an item appears in multiple stores (duplicate), last-wins by label enumeration order.
function Get-NexusInventory {
    param([hashtable]$Stores)
    $inv = @{}
    foreach ($label in $Stores.Keys) {
        $storePath = $Stores[$label]
        Get-ChildItem $storePath -Directory -EA SilentlyContinue | ForEach-Object {
            $bytes = (Get-ChildItem $_.FullName -Recurse -File -EA SilentlyContinue |
                Measure-Object Length -Sum).Sum
            $inv[$_.Name] = @{ Label=$label; Path=$_.FullName; Bytes=[long]$bytes }
        }
    }
    return $inv
}
