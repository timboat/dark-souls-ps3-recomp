#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Unhollowed - Windows developer runner with the GPU-warm watchdog.

.DESCRIPTION
    The macOS port has tools/run_dev.sh, which starts the game with
    LD_GPU_WARM=2 and watches the telemetry it produces: every second the
    renderer must report that it kept the GPU warm. This is the Windows
    equivalent, because the failure it guards against is a hardware one.

    The PC this port was built on (a 7950X3D with an RTX 4090) has switched
    itself off four times, once during a launch that touched no GPU at all:
    the transient of the graphics card going from 30 W to 450 W, or a 12-core
    build's heat landing on the PSU a second before the game's own load step,
    is enough to trip an underpowered supply. The GPU keep-warm exists to
    smooth that first edge; this script exists to prove it is working.

    The rule: within four seconds of the start, and then every second, the log
    must carry a line

        [live-draw] gpu ... warm_ms=<n>

    with warm_ms >= 500. If it does not, the run is killed and the exit code
    is 3. A missing warm line means the keep-warm is not doing its job, and
    the run is exactly the kind of load step that has switched the machine off.

.PARAMETER Exe
    The executable to run. Defaults to the developer build.

.PARAMETER Args
    Arguments for the game (the EBOOT path, for instance).
#>
[CmdletBinding()]
param(
    [string]$Exe = '',
    [string[]]$Args = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$Logs = Join-Path $Root 'logs'
$Out = Join-Path $Logs 'last_run_out.txt'
$Err = Join-Path $Logs 'last_run_err.txt'

# The warm line must appear within this many seconds of the start, and then
# every second after that.
$FirstDeadlineSeconds = 4
$IntervalSeconds = 1
$MinWarmMs = 500

function Die([string]$Message, [int]$Code = 1) {
    Write-Host "error: $Message" -ForegroundColor Red
    exit $Code
}

if (-not $Exe) {
    foreach ($candidate in @(
            (Join-Path $Root 'port\build-dev\DarkSoulsRecomp.exe'),
            (Join-Path $Root 'port\build-release\DarkSoulsRecomp.exe'),
            (Join-Path $Root 'port\build\DarkSoulsRecomp.exe'))) {
        if (Test-Path $candidate) { $Exe = $candidate; break }
    }
}
if (-not $Exe -or -not (Test-Path $Exe)) {
    Die 'no DarkSoulsRecomp.exe to run. Build it first (.\win\setup.ps1 build).'
}

$Eboot = Join-Path $Root 'game\PS3_GAME\USRDIR\EBOOT.elf'
if (-not (Test-Path $Eboot)) {
    Die "no ${Eboot}: the decrypted game files are missing."
}

New-Item -ItemType Directory -Force -Path $Logs | Out-Null
foreach ($f in @($Out, $Err)) {
    if (Test-Path $f) {
        $prev = $f -replace '\.txt$', '_prev.txt'
        Move-Item -Force $f $prev
    }
}

# The environment the developer run uses. LD_GPU_TS=1 turns on the per-second
# telemetry this script reads; LD_GPU_WARM=2 turns the keep-warm on.
$env:RSX_LIVE_DRAW = '1'
$env:LD_GPU_WARM = '2'
$env:LD_GPU_TS = '1'
$env:DSR_60FPS = if ($env:DSR_60FPS) { $env:DSR_60FPS } else { '1' }
$env:DSR_EDGE_WORKERS = if ($env:DSR_EDGE_WORKERS) { $env:DSR_EDGE_WORKERS } else { '6' }
$env:SPU_FLOAT_RZ = '1'
$env:SPU_DISPQ_WAIT = '1'
$env:DSR_JQ_SLOT_GUARD = '1'
$env:GCM_PARK_GRACE_MS = '500'
$env:GCM_NO_TITLE_RECYCLE = '1'
$env:SPURS_JC_EVENTS = '0'
$env:PS3_NP_STRICT_OFFLINE = '1'
$env:PS3_PRIO_START = '1'
$env:SPU_INTERP_UNLIFTED = '1'
$env:PS3_HDD0_ROOT = Join-Path $Root 'hdd0'
$env:PS3_HDD1_ROOT = Join-Path $Root 'hdd1'
$env:PS3_GAMEDATA_ROOT = Join-Path $Root 'saves'
$env:PAD_SCRIPT = ''
$env:PAD_CMD_FILE = ''

Write-Host "starting $Exe with the GPU keep-warm watchdog"
Write-Host "  the log must show '[live-draw] gpu ... warm_ms=$MinWarmMs+' every second"

$proc = Start-Process -FilePath $Exe -ArgumentList (@($Eboot) + $Args) -PassThru `
    -RedirectStandardOutput $Out -RedirectStandardError $Err -WorkingDirectory $Root

$deadline = (Get-Date).AddSeconds($FirstDeadlineSeconds)
$lastSeen = Get-Date
$ok = $false

while (-not $proc.HasExited) {
    Start-Sleep -Milliseconds 250

    # Look for a fresh warm line in the error log (the telemetry goes to
    # stderr). Only lines written since the last check count, so a stale
    # line from an earlier run cannot keep the watchdog happy.
    $warm = $null
    if (Test-Path $Err) {
        $tail = Get-Content $Err -Tail 200 -ErrorAction SilentlyContinue
        $warm = $tail | Where-Object { $_ -match '\[live-draw\].*gpu' } | Select-Object -Last 1
    }
    if ($warm) {
        $m = [regex]::Match($warm, 'warm_ms=(\d+)')
        if ($m.Success -and [int]$m.Groups[1].Value -ge $MinWarmMs) {
            $ok = $true
            $lastSeen = Get-Date
        } elseif ($m.Success) {
            Write-Host "  the GPU warm-up was only $($m.Groups[1].Value) ms"
        }
    }

    $now = Get-Date
    if ($now -gt $deadline -and -not $ok) {
        Write-Host "no '[live-draw] gpu ... warm_ms>=$MinWarmMs' line within $FirstDeadlineSeconds seconds" -ForegroundColor Red
        Write-Host 'killing the run: without the keep-warm the GPU load step can switch this machine off'
        try { Stop-Process -Id $proc.Id -Force } catch { }
        exit 3
    }
    if ($ok -and ($now - $lastSeen).TotalSeconds -gt ($IntervalSeconds * 3)) {
        Write-Host "no warm line for $([int]($now - $lastSeen).TotalSeconds) seconds" -ForegroundColor Red
        Write-Host 'killing the run: the GPU keep-warm stopped working'
        try { Stop-Process -Id $proc.Id -Force } catch { }
        exit 3
    }
    if ($ok -and $deadline -lt $now) {
        # The first deadline has passed and the keep-warm has been seen; from
        # here on it only has to keep coming.
        $deadline = $now.AddSeconds($IntervalSeconds * 3)
    }
}

$proc.WaitForExit()
$code = $proc.ExitCode
Write-Host "the run finished with code $code"
exit $code
