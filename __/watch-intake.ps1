#Requires -Version 5.1
# Junction Nexus -- auto-intake watcher
# Runs at logon via Task Scheduler (see __\register-task.ps1).
# Watches the nexus directory for newly downloaded model subdirectories,
# waits for the download to finish, then moves the directory to the
# lighter-loaded store drive and replaces it with an NTFS junction.
# All paths are read from .junction-config.json in the nexus root.

Set-StrictMode -Version Latest

# Load config from nexus root (one level above __/)
$configPath = Join-Path $PSScriptRoot '..\junction-config.json'
if (-not (Test-Path $configPath)) {
    Write-Error "Config not found: $configPath"
    exit 1
}
$cfg    = Get-Content $configPath -Raw | ConvertFrom-Json
$nexus  = $cfg.nexus
$stores = @{}
$cfg.stores.PSObject.Properties | ForEach-Object { $stores[$_.Name] = $_.Value }
$log    = Join-Path $PSScriptRoot 'intake.log'

function Write-Log {
    param([string]$msg)
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    try { Add-Content $log $line } catch {}
    Write-Host $line
}

function Get-StoreGB {
    param([string]$storePath)
    $total = 0
    Get-ChildItem $storePath -Directory -EA SilentlyContinue | ForEach-Object {
        $total += (Get-ChildItem $_.FullName -Recurse -File -EA SilentlyContinue |
            Measure-Object Length -Sum).Sum
    }
    return [math]::Round($total / 1GB, 2)
}

function Get-TargetDrive {
    $usage = @{}
    foreach ($label in $stores.Keys) { $usage[$label] = Get-StoreGB $stores[$label] }
    $target = ($usage.GetEnumerator() | Sort-Object Value | Select-Object -First 1).Key
    $summary = ($usage.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value)GB" }) -join '  '
    Write-Log "Store usage -- $summary -- routing to ${target}:"
    return $target
}

# Polls until no partial files exist AND file sizes are stable for 4 checks (~20s).
function Wait-DownloadComplete {
    param([string]$path)
    Write-Log "Waiting for download in: $path"
    $stable    = 0
    $prevSizes = @{}

    while ($stable -lt 4) {
        Start-Sleep -Seconds 5
        $files = @(Get-ChildItem $path -Recurse -File -EA SilentlyContinue)

        if ($files.Count -eq 0) { $stable++; continue }

        $hasPartials = $false
        foreach ($f in $files) {
            if ($f.Extension -in @('.part','.incomplete','.download','.tmp','.crdownload')) {
                $hasPartials = $true; break
            }
        }

        if ($hasPartials) {
            Write-Log "  partial files present -- waiting..."
            $stable = 0; $prevSizes = @{}; continue
        }

        $curSizes = @{}
        foreach ($f in $files) { $curSizes[$f.FullName] = $f.Length }

        $changed = $false
        if ($curSizes.Count -ne $prevSizes.Count) {
            $changed = $true
        } else {
            foreach ($k in $curSizes.Keys) {
                if ($prevSizes[$k] -ne $curSizes[$k]) { $changed = $true; break }
            }
        }

        if ($changed) { $stable = 0; $prevSizes = $curSizes } else { $stable++ }
    }

    Write-Log "Download complete: $path"
}

function Invoke-Intake {
    param([string]$modelName)
    if ([string]::IsNullOrWhiteSpace($modelName)) { return }
    if ($modelName.StartsWith('.') -or $modelName.StartsWith('__')) { return }
    if ($modelName -eq '.github') { return }

    $srcPath = Join-Path $nexus $modelName
    $item    = Get-Item $srcPath -Force -EA SilentlyContinue
    if (-not $item) { Write-Log "SKIP: $modelName -- not found"; return }
    if ($item.LinkType -eq 'Junction') { Write-Log "SKIP: $modelName -- already a junction"; return }
    if (-not $item.PSIsContainer) { return }

    Wait-DownloadComplete $srcPath

    $drive    = Get-TargetDrive
    $destPath = Join-Path $stores[$drive] $modelName

    $moved = $false
    for ($i = 1; $i -le 5; $i++) {
        try {
            if (-not (Test-Path $destPath)) {
                Move-Item $srcPath $destPath -EA Stop
                Write-Log "Moved $modelName to ${drive}:"
            } else {
                Write-Log "WARN: $modelName already exists on ${drive}: -- removing src and linking"
                Remove-Item $srcPath -Recurse -Force -EA SilentlyContinue
            }
            $moved = $true; break
        } catch {
            Write-Log "  move attempt $i failed: $_"
            Start-Sleep -Seconds 10
        }
    }

    if (-not $moved) {
        Write-Log "ERROR: Could not move $modelName after 5 attempts -- leaving as-is"
        return
    }

    New-Item -ItemType Junction -Path $srcPath -Target $destPath | Out-Null
    Write-Log "Junction created: $modelName --> $destPath"
}

# --- Startup: process any orphans that appeared while watcher was offline ---
Write-Log "=== Junction Nexus watcher started (PID $PID) ==="
Get-ChildItem $nexus -Force | Where-Object {
    $_.PSIsContainer -and
    $_.LinkType -ne 'Junction' -and
    (-not $_.Name.StartsWith('.')) -and
    (-not $_.Name.StartsWith('__')) -and
    $_.Name -ne '.github'
} | ForEach-Object {
    Write-Log "Startup orphan: $($_.Name) -- intaking"
    Invoke-Intake $_.Name
}

# --- FileSystemWatcher ---
$watcher = New-Object System.IO.FileSystemWatcher($nexus)
$watcher.NotifyFilter          = [System.IO.NotifyFilters]::DirectoryName
$watcher.IncludeSubdirectories = $false
$watcher.EnableRaisingEvents   = $true

Register-ObjectEvent -InputObject $watcher -EventName 'Created' -Action {
    $evtName = $Event.SourceEventArgs.Name
    if (-not [string]::IsNullOrWhiteSpace($evtName)) { Invoke-Intake $evtName }
} | Out-Null

Write-Log "Watching $nexus for new model directories"
while ($true) { Start-Sleep -Seconds 60 }
