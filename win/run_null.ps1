#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Unhollowed - Windows headless runner with the GPU-module guard.

.DESCRIPTION
    The macOS port has tools/run_null.sh: it starts the game with the null
    renderer (no GPU at all) and checks that no GPU driver is loaded, because
    a run that is supposed to be GPU-free must not be quietly using the
    graphics card. On a machine whose PSU has switched itself off under a GPU
    load step, that check is the difference between a useful experiment and
    another power cut.

    The guard watches the process's loaded modules for a vendor user-mode GPU
    driver. The ones that matter are the actual drivers:

        nvwgf2um*.dll    NVIDIA
        nvd3dum*.dll    NVIDIA (D3D)
        amdxc64.dll     AMD
        aticfx64.dll    AMD
        igd12umd64.dll  Intel
        vulkan-1.dll   any Vulkan loader
        nvcuda*.dll     NVIDIA CUDA

    d3d12.dll and dxgi.dll are explicitly NOT in the list: the null renderer
    still links them, they are the system API the game calls into, and they
    are not a driver. Flagging them would make the guard fire on every run
    and mean nothing.

    The check runs every 500 ms. On a hit, the run is killed and the exit code
    is 1.

.PARAMETER Exe
    The executable to run. Defaults to the developer build.

.PARAMETER Args
    Arguments for the game.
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

# The vendor user-mode GPU drivers. A prefix match: NVIDIA ships several
# numbered variants (nvwgf2um64.dll, nvwgf2umv64.dll, ...).
$GpuDriverPrefixes = @(
    'nvwgf2um',
    'nvd3dum',
    'nvcuda',
    'amdxc64',
    'aticfx64',
    'igd12umd64',
    'vulkan-1'
)

# The system graphics API, not a driver. Deliberately not flagged.
$NotDrivers = @('d3d12.dll', 'dxgi.dll', 'dxcore.dll', 'd3d11.dll')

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

# The null renderer: no GPU is created, no swapchain, no driver.
$env:PS3_RSX_NULL = '1'
$env:RSX_LIVE_DRAW = '0'
$env:PS3_NP_STRICT_OFFLINE = '1'
$env:PS3_PRIO_START = '1'
$env:SPU_FLOAT_RZ = '1'
$env:SPU_DISPQ_WAIT = '1'
$env:DSR_JQ_SLOT_GUARD = '1'
$env:GCM_PARK_GRACE_MS = '500'
$env:GCM_NO_TITLE_RECYCLE = '1'
$env:SPURS_JC_EVENTS = '0'
$env:PS3_HDD0_ROOT = Join-Path $Root 'hdd0'
$env:PS3_HDD1_ROOT = Join-Path $Root 'hdd1'
$env:PS3_GAMEDATA_ROOT = Join-Path $Root 'saves'
$env:PAD_SCRIPT = ''
$env:PAD_CMD_FILE = ''

Write-Host "starting $Exe with the null renderer and the GPU module guard"

$proc = Start-Process -FilePath $Exe -ArgumentList (@($Eboot) + $Args) -PassThru `
    -RedirectStandardOutput $Out -RedirectStandardError $Err -WorkingDirectory $Root

while (-not $proc.HasExited) {
    try {
        $mods = $proc.Modules | ForEach-Object { $_.ModuleName }
    } catch {
        # The process ended between the check and the read.
        $mods = @()
    }
    foreach ($m in $mods) {
        $name = $m.ToLowerInvariant()
        if ($NotDrivers -contains $name) { continue }
        foreach ($prefix in $GpuDriverPrefixes) {
            if ($name.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                Write-Host "a GPU driver is loaded: $m" -ForegroundColor Red
                Write-Host 'killing the run: this one was supposed to be GPU-free'
                try { Stop-Process -Id $proc.Id -Force } catch { }
                exit 1
            }
        }
    }
    Start-Sleep -Milliseconds 500
}

$proc.WaitForExit()
$code = $proc.ExitCode
Write-Host "the run finished with code $code, and no GPU driver was loaded"
exit $code
