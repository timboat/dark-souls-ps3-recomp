#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Unhollowed - Windows installer: the checks around the setup pipeline.

.DESCRIPTION
    The companion to win\setup.ps1. setup.ps1 does the work; this script is
    everything that has to happen BEFORE it can start, and the safety around
    it:

      - one install at a time (a lock file whose liveness is checked properly:
        Windows reuses process ids, so a bare pid is not enough)
      - a .zip disc archive unpacked with .NET, with no external unzip
      - a disk-space and path-length preflight, so the install does not fail
        halfway through because the disk filled up
      - the user's game data is never touched: a directory holding game\, hdd0\,
        port\ or saves\ is never deleted

    The disc image is the user's own Redump dump of BLUS-30782. Nothing about
    the game is downloaded.

.PARAMETER Iso
    The .iso (or .zip) to install from. Defaults to $env:DSR_ISO.

.PARAMETER Key
    The 32-hex-character disc key, for an encrypted image. Defaults to
    $env:DSR_KEY, then to a .dkey file next to the image.

.EXAMPLE
    .\win\install.ps1 -Iso "D:\Dark Souls (USA).iso"
    .\win\install.ps1 -Iso "D:\Dark Souls (USA).zip"
#>
[CmdletBinding()]
param(
    [string]$Iso = $env:DSR_ISO,
    [string]$Key = $env:DSR_KEY
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$Logs = Join-Path $Root 'logs'
$Cache = Join-Path $Root 'cache'
$Disc = Join-Path $Cache 'disc'
$Game = Join-Path $Root 'game'
$LockFile = Join-Path $Logs 'install.pid'

# The space the install needs: the extracted game (about 5 GB), the lift's
# output (about 600 MB of generated C++) and the build tree (about 2 GB).
# The plan's floor is 15 GB, which is what a fresh install needs.
$NeedGb = if ($env:DSR_NEED_GB) { [int]$env:DSR_NEED_GB } else { 15 }

function Die([string]$Message) {
    Write-Host "error: $Message" -ForegroundColor Red
    exit 1
}

# --------------------------------------------------------------------------
# The single-instance lock
# --------------------------------------------------------------------------
# Windows reuses process ids, so a lock file holding only a pid says nothing:
# the id may belong to a completely different program by now. The lock
# therefore also records the process's start time, and liveness is checked by
# matching both. A crashed install leaves a lock behind; that is fine, it is
# recognised as stale and cleared.

function Get-LockOwner {
    if (-not (Test-Path $LockFile)) { return $null }
    try {
        $lock = Get-Content $LockFile -Raw | ConvertFrom-Json
    } catch {
        return $null   # unreadable: treat as stale
    }
    if (-not $lock -or -not $lock.pid) { return $null }

    $proc = Get-Process -Id ([int]$lock.pid) -ErrorAction SilentlyContinue
    if (-not $proc) { return $null }   # the process is gone: stale

    # The id was reused by another program: not our install.
    try {
        if ($proc.StartTime.ToFileTimeUtc() -ne [int64]$lock.created_ticks) { return $null }
    } catch {
        return $null
    }
    return $lock
}

function Write-Lock {
    $proc = Get-Process -Id $PID
    $lock = [ordered]@{
        pid           = $PID
        created_ticks = $proc.StartTime.ToFileTimeUtc()
        root          = $Root
    }
    $lock | ConvertTo-Json | Set-Content $LockFile -Encoding UTF8
}

# --------------------------------------------------------------------------
# The disc image
# --------------------------------------------------------------------------
function Resolve-Disc {
    param([string]$Path)

    if (-not $Path) { Die 'no disc image given. Pass -Iso <path> or set DSR_ISO.' }
    if (-not (Test-Path $Path)) { Die "no file at $Path" }
    $full = (Get-Item $Path).FullName

    if ($full -notmatch '\.zip$') { return @($full, $null) }

    # A .zip archive: the disc image is inside it. .NET's ZipFile is used
    # rather than an external unzip: it is in the base class library (so
    # there is nothing to install), it handles the names Info-ZIP mangles
    # (a '[' in a path is a glob to Info-ZIP and a literal to .NET), and it
    # reports each entry's uncompressed size, which the disk preflight needs.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($full)
    try {
        $isos = @($zip.Entries | Where-Object { $_.FullName -match '\.iso$' })
        if ($isos.Count -eq 0) { Die 'that .zip has no .iso in it' }
        if ($isos.Count -gt 1) { Die "that .zip has $($isos.Count) .iso files in it; it should have exactly one" }

        New-Item -ItemType Directory -Force -Path $Disc | Out-Null
        $target = Join-Path $Disc $isos[0].Name
        Write-Host "unpacking $($isos[0].FullName) ($([math]::Round($isos[0].Length / 1GB, 2)) GB)"
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($isos[0], $target, $true)
    } finally {
        $zip.Dispose()
    }

    # The disc key, if there is one, sits NEXT TO THE ORIGINAL .zip -- not
    # inside it and not next to the unpacked copy. A Redump .zip is often
    # accompanied by a .dkey.
    $key = $null
    foreach ($suffix in @('.dkey', '.key')) {
        $sidecar = "$full$suffix"
        if (Test-Path $sidecar) {
            $key = (Get-Content $sidecar -Raw).Trim()
            break
        }
    }
    return @($target, $key)
}

# --------------------------------------------------------------------------
# Preflight
# --------------------------------------------------------------------------
function Test-DiskSpace {
    param([string]$Target, [long]$ExtraBytes)

    $drive = [System.IO.DriveInfo]::new((Split-Path -Parent $Target))
    $freeGb = [math]::Round($drive.AvailableFreeSpace / 1GB, 1)

    $need = $NeedGb
    if (Test-Path (Join-Path $Game '.extracted')) {
        $need -= 8     # the game files are already there
    }
    if ($ExtraBytes -gt 0) {
        $need += [math]::Ceiling($ExtraBytes / 1GB)
    }
    $need = [math]::Max($need, 1)

    Write-Host ("disk: {0} GB free, {1} GB needed" -f $freeGb, $need)
    if ($freeGb -lt $need) {
        Die "not enough free space on $([System.IO.Path]::GetPathRoot($Target)): $freeGb GB free, $need GB needed"
    }
}

function Test-PathLength {
    param([string]$Root)

    # Windows' MAX_PATH is 260 characters, and the build writes deeply nested
    # object files. A short install root avoids the whole class of problem.
    $long = $Root.Length
    if ($long -le 80) {
        Write-Host "path: $long characters (fine)"
        return
    }
    $enabled = $false
    try {
        $reg = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -ErrorAction SilentlyContinue
        $enabled = ($reg -and $reg.LongPathsEnabled -eq 1)
    } catch { }
    if ($enabled) {
        Write-Host "path: $long characters, but long paths are enabled"
        return
    }
    Write-Warn "the install path is $long characters long. Windows' 260-character limit can break the build."
    Write-Warn "Move the folder somewhere shorter (for example C:\Games\Unhollowed) and run this again."
}

function Test-Defender {
    # Advisory only. Windows Defender's real-time scan makes the 600 MB
    # compile roughly twice as slow, but excluding a folder needs an elevated
    # PowerShell and a machine-level policy: this script never elevates
    # itself and never changes the machine's settings.
    try {
        $pref = Get-MpPreference -ErrorAction Stop
        $excluded = @($pref.ExclusionPath)
        $port = (Join-Path $Root 'port')
        $hit = $excluded | Where-Object { $_ -and $port.StartsWith($_, [System.StringComparison]::OrdinalIgnoreCase) }
        if ($hit) {
            Write-Host "defender: $port is already excluded"
            return
        }
        Write-Host 'defender: port\ is not excluded from the real-time scan (the build will be slower)'
        Write-Host "         to exclude it, run this in an elevated PowerShell:"
        Write-Host "           Add-MpPreference -ExclusionPath `"$port`""
    } catch {
        # Defender is not there, or the cmdlet is not available: nothing to say.
    }
}

# --------------------------------------------------------------------------
# The user's data is never touched
# --------------------------------------------------------------------------
function Assert-SafeToWrite {
    param([string]$Target)

    # A managed install lives in %LOCALAPPDATA%\Unhollowed\repo. If that
    # directory already holds a game, saves or a build, it is the user's, not
    # ours: refuse rather than delete it.
    foreach ($keep in @('game', 'hdd0', 'port', 'saves')) {
        $p = Join-Path $Target $keep
        if (Test-Path $p) {
            Die "$Target already holds a '$keep' folder, so it is an existing installation and will not be overwritten. Point UNHOLLOWED_ROOT somewhere else, or delete that folder yourself."
        }
    }
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $Logs | Out-Null

$owner = Get-LockOwner
if ($owner) {
    Die "another install is already running (pid $($owner.pid)). Wait for it to finish, or delete $LockFile if you are sure it is dead."
}
Write-Lock
try {
    $resolved = Resolve-Disc -Path $Iso
    $isoPath = $resolved[0]
    $zipKey = $resolved[1]

    if (-not $Key -and $zipKey) {
        $Key = $zipKey
        Write-Host 'found a disc key next to the archive'
    }
    if ($Key) { $env:DSR_KEY = $Key }
    $env:DSR_ISO = $isoPath

    Test-PathLength -Root $Root
    Test-DiskSpace -Target $Root -ExtraBytes (Get-Item $isoPath).Length
    Test-Defender

    Write-Host ''
    Write-Host 'starting the setup pipeline'
    Write-Host ''

    & (Join-Path $PSScriptRoot 'setup.ps1')
    $code = $LASTEXITCODE
    if ($code -ne 0) { Die "the setup pipeline failed (exit $code)" }

    # The unpacked image is 5 GB that nothing needs any more: the game files
    # are extracted into game\.
    if ($isoPath -like "$Disc*") {
        Remove-Item -Recurse -Force $Disc -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host 'install done. Run PLAY.bat, or UnhollowedLauncher.exe, to play.'
} finally {
    # The lock goes away on every exit path, including Ctrl+C.
    Remove-Item -Force $LockFile -ErrorAction SilentlyContinue
}
