# Watchdog for the Bambu -> UniFi Protect containers (Windows + Docker Desktop).
# Run every 5 minutes by the scheduled task that setup-watchdog.ps1 registers; safe to run
# by hand too:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\watchdog.ps1 [-DryRun]
#
# Each run:
#  1. Docker engine down -> start Docker Desktop (via the 'Docker Desktop at boot' task if it
#     exists). Still down after 3 runs in a row -> 'docker desktop restart'.
#  2. 'docker image ls' fails with a corrupted-image error -> repair (step 4).
#  3. Any container of the compose file missing, not running, restarting or unhealthy ->
#     'docker compose up -d'. If that fails with a corrupted-image error -> repair.
#  4. Repair: remove the locally built images and their base images, clear the build cache,
#     rebuild without cache, recreate. At most once every 6 hours, so it can't loop.
# Everything it does goes to watchdog.log in the kit folder (next to docker-compose.yml).
#
# Why step 2/4 exist: after an unclean shutdown, Docker's records for locally built images
# (onvif-proxy:local, bambu-status:local) and a base-image layer were found corrupted
# ("invalid desc ... invalid character '\x00'", "wrong diff id calculated on extraction").
# The failing image list made Docker Desktop's engine restart over and over, and a camera
# container disappeared. Deleting those images and the build cache and rebuilding fixed it.

param(
    [string]$ComposeFile,
    [switch]$DryRun
)

$ErrorActionPreference = 'Continue'
$names = @('docker-compose.yml', 'docker-compose.server.yml')
# The kit folder holds the compose file: this script's folder, or its parent (scripts\).
$kit = @($PSScriptRoot, (Split-Path $PSScriptRoot -Parent)) |
    Where-Object { $d = $_; $names | Where-Object { Test-Path (Join-Path $d $_) } } |
    Select-Object -First 1
if (-not $kit) { $kit = $PSScriptRoot }
if (-not $ComposeFile) {
    $ComposeFile = $names | ForEach-Object { Join-Path $kit $_ } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
$logFile   = Join-Path $kit 'watchdog.log'
$stateFile = Join-Path $kit 'watchdog.state.json'
$bootTask  = 'Docker Desktop at boot'
$desktopExe = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
$docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
if (-not (Test-Path $docker)) { $docker = 'docker' }
$corruptPattern = 'invalid desc|wrong diff id|invalid character .\\x00|unexpected EOF|layer does not exist|content digest .* not found'
$repairEvery = [TimeSpan]::FromHours(6)

function Write-Log([string]$msg) {
    if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 1MB) {
        Move-Item $logFile "$logFile.1" -Force
    }
    Add-Content -Path $logFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)
}

function Invoke-Docker([string[]]$argList) {
    $out = & $docker @argList 2>&1 | Out-String
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out.Trim() }
}

function Invoke-Compose([string[]]$argList) {
    Invoke-Docker (@('compose', '-f', $ComposeFile) + $argList)
}

function Get-State {
    if (Test-Path $stateFile) {
        try { return Get-Content $stateFile -Raw | ConvertFrom-Json } catch { }
    }
    [pscustomobject]@{ engineFails = 0; lastRepair = $null }
}

function Save-State($s) { $s | ConvertTo-Json | Set-Content $stateFile }

function Repair-Images($s, [string]$why) {
    if ($s.lastRepair -and ((Get-Date) - [datetime]$s.lastRepair) -lt $repairEvery) {
        Write-Log "REPAIR SKIPPED (last repair $($s.lastRepair), limit once per 6 h): $why"
        return
    }
    Write-Log "REPAIR: $why"
    if ($DryRun) { Write-Log 'dry run: no repair done'; return }
    $s.lastRepair = (Get-Date).ToString('o'); Save-State $s

    # Locally built images, and the base images their Dockerfiles start FROM.
    $cfg = (Invoke-Compose @('config', '--format', 'json')).Out | ConvertFrom-Json
    $images = @()
    foreach ($svc in $cfg.services.PSObject.Properties) {
        $b = $svc.Value.build
        if (-not $b) { continue }
        if ($svc.Value.image) { $images += $svc.Value.image }
        $df = Join-Path $b.context ($(if ($b.dockerfile) { $b.dockerfile } else { 'Dockerfile' }))
        if (Test-Path $df) {
            $images += Select-String -Path $df -Pattern '^\s*FROM\s+(\S+)' |
                ForEach-Object { $_.Matches[0].Groups[1].Value }
        }
    }
    $images = $images | Sort-Object -Unique
    Write-Log "  down: $((Invoke-Compose @('down')).Code)"
    foreach ($img in $images) { Write-Log "  rm $img : $((Invoke-Docker @('image', 'rm', '-f', $img)).Code)" }
    Write-Log "  builder prune: $((Invoke-Docker @('builder', 'prune', '-af')).Code)"
    $r = Invoke-Compose @('build', '--no-cache', '--pull')
    Write-Log "  build: exit $($r.Code)"
    if ($r.Code -ne 0) { Write-Log ("  build output: " + (($r.Out -split "`n" | Select-Object -Last 5) -join ' | ')) }
    $r = Invoke-Compose @('up', '-d', '--force-recreate')
    Write-Log "  up: exit $($r.Code)"
    if ($r.Code -ne 0) { Write-Log ("  up output: " + (($r.Out -split "`n" | Select-Object -Last 5) -join ' | ')) }
}

# Only one run at a time (a repair can take several minutes).
$mutex = New-Object System.Threading.Mutex($false, 'Global\BambuProtectWatchdog')
if (-not $mutex.WaitOne(0)) { exit 0 }
try {
    if (-not $ComposeFile) { Write-Log 'ERROR: no docker-compose.yml found in the kit folder'; exit 1 }
    Set-Location $kit
    $state = Get-State

    # 1. Engine
    $info = Invoke-Docker @('info', '--format', '{{.ServerVersion}}')
    if ($info.Code -ne 0) {
        $state.engineFails = [int]$state.engineFails + 1
        Save-State $state
        $running = Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue
        if (-not $running) {
            Write-Log "ENGINE DOWN, Docker Desktop not running: starting it (failure $($state.engineFails))"
            if (-not $DryRun) {
                if (Get-ScheduledTask -TaskName $bootTask -ErrorAction SilentlyContinue) { Start-ScheduledTask -TaskName $bootTask }
                else { Start-Process $desktopExe }
            }
        } elseif ($state.engineFails -ge 3) {
            Write-Log "ENGINE DOWN for $($state.engineFails) runs with Docker Desktop running: docker desktop restart"
            if (-not $DryRun) { Write-Log "  restart: $((Invoke-Docker @('desktop', 'restart')).Code)" }
            $state.engineFails = 0; Save-State $state
        } else {
            Write-Log "ENGINE DOWN (failure $($state.engineFails)), Docker Desktop running: waiting"
        }
        exit 0
    }
    if ($state.engineFails -gt 0) { Write-Log "engine back after $($state.engineFails) failed check(s)"; $state.engineFails = 0; Save-State $state }

    # 2. Image store
    $ls = Invoke-Docker @('image', 'ls', '-q')
    if ($ls.Code -ne 0 -and $ls.Out -match $corruptPattern) {
        Repair-Images $state ("image list fails: " + ($ls.Out -split "`n")[0])
        exit 0
    }

    # 3. Containers
    $cfg = (Invoke-Compose @('config', '--format', 'json')).Out | ConvertFrom-Json
    $want = foreach ($svc in $cfg.services.PSObject.Properties) {
        if ($svc.Value.container_name) { $svc.Value.container_name } else { $svc.Name }
    }
    $have = @{}
    (Invoke-Docker @('ps', '-a', '--format', '{{.Names}}|{{.State}}|{{.Status}}')).Out -split "`r?`n" |
        Where-Object { $_ } | ForEach-Object { $p = $_ -split '\|', 3; $have[$p[0]] = $p }
    $bad = foreach ($n in $want) {
        if (-not $have.ContainsKey($n)) { "$n missing" }
        elseif ($have[$n][1] -ne 'running') { "$n $($have[$n][1])" }
        elseif ($have[$n][2] -match 'unhealthy|Restarting') { "$n $($have[$n][2])" }
    }
    if (-not $bad) { exit 0 }

    Write-Log ("PROBLEM: " + ($bad -join ', ') + " -> docker compose up -d")
    if ($DryRun) { Write-Log 'dry run: nothing changed'; exit 0 }
    $up = Invoke-Compose @('up', '-d')
    if ($up.Code -eq 0) {
        Write-Log '  up -d: ok'
    } elseif ($up.Out -match $corruptPattern) {
        Repair-Images $state ("up -d failed: " + (($up.Out -split "`n") | Where-Object { $_ -match $corruptPattern } | Select-Object -First 1))
    } else {
        Write-Log ("  up -d failed (exit $($up.Code)): " + (($up.Out -split "`n" | Select-Object -Last 3) -join ' | '))
    }
}
finally {
    $mutex.ReleaseMutex()
}
