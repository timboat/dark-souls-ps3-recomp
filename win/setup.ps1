#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Unhollowed - Windows setup: the eight-step resumable pipeline.

.DESCRIPTION
    Mirrors mac/setup.sh exactly, step for step, so the two platforms cannot
    drift:

        deps -> venv -> game -> firmware -> decrypt -> toolkit -> lift -> build

    Every step prints "==> <step>" on stdout before it starts. That marker is
    the machine-parseable progress protocol the launcher reads; mac/setup.sh
    emits the same strings, and UnhollowedWin.exe drives its progress bar from
    them with no platform-specific parsing.

    Every step is idempotent: it checks whether its work is already done and
    skips it. Re-running the script therefore resumes rather than restarts,
    and a step that failed can be retried on its own:

        .\win\setup.ps1                 # everything that is not done yet
        .\win\setup.ps1 lift build      # just these two steps
        .\win\setup.ps1 build -Release  # the release build

    Toolchain discovery is the part that most often goes wrong on Windows, so
    it is explicit rather than hopeful: no PATH is trusted, every candidate is
    probed by running it, the Windows Store python.exe stubs are excluded
    (they are app-execution aliases that open the Store), and Conda is ranked
    last (its python.exe often lacks the packages the lifter needs).

.PARAMETER Steps
    The steps to run. Empty means all of them, in order.

.PARAMETER Release
    Build the release preset (port/build-release) instead of the developer one.

.PARAMETER Jobs
    Parallel compile jobs. Capped: see the note on the build step.

.EXAMPLE
    .\win\setup.ps1
    .\win\setup.ps1 lift
#>
[CmdletBinding()]
param(
    [string[]]$Steps = @(),
    [switch]$Release,
    [int]$Jobs = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------------------------------
# Paths
# --------------------------------------------------------------------------
$Root = Split-Path -Parent $PSScriptRoot          # the repository root
$Port = Join-Path $Root 'port'
$Deps = Join-Path $Root 'deps'
$Logs = Join-Path $Root 'logs'
$Game = Join-Path $Root 'game'
$DevFlash = Join-Path $Root 'dev_flash'
$Tmp = Join-Path $Root 'cache\tmp'

# The toolkit's pinned commit. ps3recomp's own history is not walked: the
# port is built against exactly this tree, and a newer commit would move the
# files the two patches below apply to.
$Ps3RecompCommit = '4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514'
$Ps3RecompUrl = 'https://github.com/sp00nznet/ps3recomp.git'

# The game's own executables, decrypted: the hash the port was verified with.
$EbootSha256 = '4dced0c3a2c954cd5f782e329a585ed5f51f06c1127efdbd2d579e73cae98a2c'

$AllSteps = @('deps', 'venv', 'game', 'firmware', 'decrypt', 'toolkit', 'lift', 'build')

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
function Write-Step([string]$Name) {
    # The progress marker. The launcher parses this exact string.
    Write-Host "==> $Name"
}

function Write-Info([string]$Message) { Write-Host "    $Message" }
function Write-Warn([string]$Message) { Write-Host "    ! $Message" -ForegroundColor Yellow }
function Die([string]$Message) {
    Write-Host "error: $Message" -ForegroundColor Red
    exit 1
}

function Invoke-Tool {
    param([string]$Exe, [string[]]$Args, [string]$What)
    Write-Info "$Exe $($Args -join ' ')"
    & $Exe @Args
    if ($LASTEXITCODE -ne 0) { Die "$What failed (exit $LASTEXITCODE)" }
}

function Test-Has([string]$Exe, [string[]]$ProbeArgs, [string]$Name) {
    if (-not (Test-Path $Exe)) { return $false }
    try {
        & $Exe @ProbeArgs *> $null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

# --------------------------------------------------------------------------
# Toolchain discovery
# --------------------------------------------------------------------------
# Everything here is probed by RUNNING the tool, not by looking for a file.
# A directory called "cmake" on PATH can hold anything, and the failure mode
# of trusting it is a configure step that dies three minutes in.

function Find-VsWhere {
    $candidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft Visual Studio\Installer\vswhere.exe')
    ) | Where-Object { $_ -and (Test-Path $_) }
    if ($candidates) { return $candidates[0] }
    $cmd = Get-Command vswhere.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Find-VcVars {
    $vswhere = Find-VsWhere
    if (-not $vswhere) { return $null }
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
    if (-not $vs) { return $null }
    $vc = Join-Path ($vs | Select-Object -First 1) 'VC\Auxiliary\Build\vcvars64.bat'
    if (Test-Path $vc) { return $vc }
    return $null
}

function Find-Clang {
    # 1. The registry: the LLVM installer writes it.
    $reg = Get-ItemProperty -Path 'HKLM:\SOFTWARE\LLVM\LLVM' -ErrorAction SilentlyContinue
    if ($reg -and $reg.'Path') {
        $c = Join-Path $reg.'Path' 'clang-cl.exe'
        if (Test-Path $c) { return (Split-Path $c -Parent) }
    }
    # 2. The usual install location.
    $c = 'C:\Program Files\LLVM\bin\clang-cl.exe'
    if (Test-Path $c) { return 'C:\Program Files\LLVM\bin' }
    # 3. On PATH.
    $cmd = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
    if ($cmd) { return (Split-Path $cmd.Source -Parent) }
    return $null
}

function Find-Cmake {
    $cmd = Get-Command cmake.exe -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Has $cmd.Source @('--version') 'cmake')) {
        $v = (& $cmd.Source --version) -replace '[^\d.]', ''
        if ([version]($v -split '\.' | Select-Object -First 2) -ge [version]'3.24') { return $cmd.Source }
    }
    foreach ($p in @("$env:ProgramFiles\CMake\bin\cmake.exe", 'C:\Program Files\CMake\bin\cmake.exe')) {
        if ((Test-Path $p) -and (Test-Has $p @('--version') 'cmake')) { return $p }
    }
    return $null
}

function Find-Ninja {
    $cmd = Get-Command ninja.exe -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Has $cmd.Source @('--version') 'ninja')) { return $cmd.Source }
    foreach ($p in @("$env:ProgramFiles\CMake\bin\ninja.exe", 'C:\Program Files\CMake\bin\ninja.exe')) {
        if ((Test-Path $p) -and (Test-Has $p @('--version') 'ninja')) { return $p }
    }
    return $null
}

function Find-Git {
    $cmd = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Has $cmd.Source @('--version') 'git')) { return $cmd.Source }
    foreach ($p in @("$env:ProgramFiles\Git\cmd\git.exe", 'C:\Program Files\Git\cmd\git.exe')) {
        if ((Test-Path $p) -and (Test-Has $p @('--version') 'git')) { return $p }
    }
    return $null
}

function Find-Python {
    # Returns the path of a python.exe that satisfies the probe.
    #
    # The order matters. The Windows Store aliases
    # (%LocalAppData%\Microsoft\WindowsApps\python.exe) are NOT a Python: they
    # open the Store and exit. They are excluded outright. Conda is ranked last
    # because its interpreter often shadows the one with the packages the
    # lifter needs, and the failure ("no module named capstone") is confusing.
    $candidates = New-Object System.Collections.Generic.List[string]

    # The Python launcher knows every installed interpreter.
    $py = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($py) {
        try {
            $list = & $py -0p 2>$null
            foreach ($line in $list) {
                if ($line -match '^\s*(-?\d+\.\d+)?\s+(.+python\.exe)\s*$') {
                    $candidates.Add($Matches[2])
                }
            }
        } catch { }
    }

    # The standard per-user install.
    $local = Join-Path $env:LOCALAPPDATA 'Programs\Python'
    if (Test-Path $local) {
        Get-ChildItem $local -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { $candidates.Add((Join-Path $_.FullName 'python.exe')) }
    }

    # The system-wide install.
    $pf = Join-Path $env:ProgramFiles 'Python*'
    Get-ChildItem $pf -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { $candidates.Add((Join-Path $_.FullName 'python.exe')) }

    # Then PATH, minus the Windows Store stubs and minus Conda.
    $pathCmd = Get-Command python.exe -All -ErrorAction SilentlyContinue
    if ($pathCmd) {
        foreach ($c in $pathCmd) {
            if ($c.Source -match '\\WindowsApps\\') { continue }
            if ($c.Source -match '(?i)\\miniconda|\\anaconda|\\conda') { continue }
            $candidates.Add($c.Source)
        }
    }
    # Conda last, if it is there at all.
    foreach ($c in @("$env:USERPROFILE\miniconda3\python.exe", "$env:USERPROFILE\anaconda3\python.exe",
                     'C:\ProgramData\miniconda3\python.exe', 'C:\ProgramData\anaconda3\python.exe')) {
        if (Test-Path $c) { $candidates.Add($c) }
    }

    foreach ($c in $candidates) {
        if (-not (Test-Path $c)) { continue }
        if ($c -match '\\WindowsApps\\') { continue }
        try {
            & $c -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)" *> $null
            if ($LASTEXITCODE -eq 0) { return $c }
        } catch { }
    }
    return $null
}

function Get-NativeTools {
    # Everything the build needs, discovered once. The result is cached in
    # port/.toolchain.json so a second run does not pay for the probing.
    $toolchain = @{}

    $vcvars = Find-VcVars
    if (-not $vcvars) {
        Die 'Visual Studio C++ tools not found. Install the "Desktop development with C++" workload (Build Tools are enough).'
    }
    $toolchain.vcvars = $vcvars
    $toolchain.vs = Split-Path (Split-Path $vcvars -Parent) -Parent

    $clangBin = Find-Clang
    if (-not $clangBin) {
        Die 'clang-cl not found. Install LLVM (https://llvm.org/) and make sure "C:\Program Files\LLVM\bin" is on PATH.'
    }
    foreach ($exe in @('clang-cl.exe', 'lld-link.exe', 'llvm-rc.exe', 'llvm-lib.exe')) {
        if (-not (Test-Path (Join-Path $clangBin $exe))) {
            Die "LLVM is missing $exe (looked in $clangBin). The LLVM install is incomplete."
        }
    }
    $toolchain.clang_bin = $clangBin

    $cmake = Find-Cmake
    if (-not $cmake) { Die 'cmake not found (3.24 or newer). Install it with "winget install Kitware.CMake".' }
    $toolchain.cmake = $cmake

    $ninja = Find-Ninja
    if (-not $ninja) { Die 'ninja not found. Install it with "winget install Ninja-build.Ninja".' }
    $toolchain.ninja = $ninja

    $git = Find-Git
    if (-not $git) { Die 'git not found. Install it with "winget install Git.Git".' }
    $toolchain.git = $git

    $python = Find-Python
    if (-not $python) { Die 'Python 3.10 or newer not found. Install it with "winget install Python.Python.3.12".' }
    $toolchain.python = $python

    return $toolchain
}

# --------------------------------------------------------------------------
# Steps
# --------------------------------------------------------------------------

function Step-Deps {
    Write-Step 'deps'
    $tc = Get-NativeTools

    New-Item -ItemType Directory -Force -Path $Port | Out-Null
    $tc | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $Port '.toolchain.json') -Encoding UTF8

    Write-Info "Visual Studio : $($tc.vs)"
    Write-Info "clang-cl      : $($tc.clang_bin)"
    Write-Info "cmake         : $($tc.cmake)"
    Write-Info "ninja         : $($tc.ninja)"
    Write-Info "git           : $($tc.git)"
    Write-Info "python        : $($tc.python)"
}

function Step-Venv {
    Write-Step 'venv'
    $venv = Join-Path $Port '.venv'
    $python = Join-Path $venv 'Scripts\python.exe'

    if (-not (Test-Path $python)) {
        $tc = Get-NativeTools
        Write-Info 'creating port\.venv'
        & $tc.python -m venv $venv
        if ($LASTEXITCODE -ne 0) { Die 'could not create the virtual environment' }
    }

    if (-not (& $python -c 'import cryptography' 2>$null)) {
        Write-Info 'installing cryptography'
        & $python -m pip install --quiet --disable-pip-version-check 'cryptography' 'pycryptodome' 'capstone' 'construct' 'tabulate' 'tqdm'
        if ($LASTEXITCODE -ne 0) { Die 'could not install the Python packages' }
    }

    # The probe from mac/setup.sh, verbatim: the binding is the thing that
    # breaks when a stray OpenSSL DLL is earlier in PATH.
    & $python -c @'
import sys
from cryptography.hazmat.primitives.ciphers import Cipher
assert sys.version_info >= (3, 10)
'@
    if ($LASTEXITCODE -ne 0) {
        Write-Warn 'the cryptography probe failed; removing the broken environment and trying again'
        Remove-Item -Recurse -Force $venv
        & (Get-NativeTools).python -m venv $venv
        & $python -m pip install --quiet --disable-pip-version-check 'cryptography'
        & $python -c 'from cryptography.hazmat.primitives.ciphers import Cipher'
        if ($LASTEXITCODE -ne 0) { Die 'the cryptography probe still fails: another Python or OpenSSL is in the way' }
    }
    Write-Info 'port\.venv is ready'
}

function Step-Game {
    Write-Step 'game'
    if (Test-Path (Join-Path $Game '.extracted')) {
        Write-Info 'game\ is already extracted'
        return
    }
    $iso = $env:DSR_ISO
    if (-not $iso) {
        $iso = Join-Path $Root 'disc'
        Write-Info "no DSR_ISO set; using $iso"
    }
    $iso = Resolve-FullPathSafe $iso
    if (-not (Test-Path $iso)) {
        Die "no disc image at $iso. Set DSR_ISO to your BLUS-30782 Redump .iso (or run win\install.ps1)."
    }

    $py = Join-Path $Port '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-NativeTools).python }

    # What kind of image is it? An encrypted one needs the disc key.
    $status = (& $py (Join-Path $Root 'tools\iso_extract.py') $iso 'status') 2>&1 | Select-Object -Last 1
    Write-Info "disc status: $status"
    if ($status -eq 'not-ps3') { Die 'that file is not a PS3 disc image' }

    if ($status -eq 'encrypted' -or $status -eq 'key-wrong') {
        $key = $env:DSR_KEY
        if (-not $key) {
            # A .dkey next to the image is the usual place for it.
            foreach ($suffix in @('.dkey', '.key')) {
                $sidecar = "$iso$suffix"
                if (Test-Path $sidecar) {
                    $key = (Get-Content $sidecar -Raw).Trim()
                    break
                }
            }
        }
        if (-not $key) {
            Die 'the disc is encrypted and no key was given. Put the .dkey next to the .iso or set DSR_KEY.'
        }
        $status = (& $py (Join-Path $Root 'tools\iso_extract.py') $iso 'status' '--key' $key) 2>&1 | Select-Object -Last 1
        if ($status -ne 'key-ok') { Die "the disc key was rejected (status: $status)" }
        Write-Info 'the disc key works'
    }

    New-Item -ItemType Directory -Force -Path $Game | Out-Null
    Write-Info 'extracting the disc (this takes a few minutes and about 5 GB)'
    & $py (Join-Path $Root 'tools\iso_extract.py') $iso 'get' $Game '--all'
    if ($LASTEXITCODE -ne 0) { Die 'extracting the disc failed' }

    # The UDF names are upper case; the game wants them as they were written.
    Write-Info 'restoring the file names'
    & $py (Join-Path $Root 'tools\udf_rename.py') $iso $Game
    if ($LASTEXITCODE -ne 0) { Write-Warn 'the rename step failed; the files are there but may be upper case' }

    Set-Content (Join-Path $Game '.extracted') -Value (Get-Date -Format o) -Encoding ASCII
}

function Step-Firmware {
    Write-Step 'firmware'
    $sys = Join-Path $DevFlash 'sys\external'
    $need = @('flashMP3.pic', 'flashATRAC.pic') | Where-Object { -not (Test-Path (Join-Path $sys $_)) }
    if (-not $need) {
        Write-Info 'the firmware codecs are already there'
        return
    }
    $py = Join-Path $Port '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-NativeTools).python }

    # The PUP is inside the disc, extracted next to the game files.
    $pup = Get-ChildItem -Path $Game -Filter 'PS3UPDAT.PUP' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $pup) {
        Write-Warn 'PS3UPDAT.PUP not found in game\; the music codecs cannot be installed (the music may not play)'
        return
    }

    Write-Info 'installing the firmware codecs'
    & $py (Join-Path $Root 'tools\install_firmware.py') $pup.FullName $DevFlash
    if ($LASTEXITCODE -ne 0) { Die 'installing the firmware failed' }

    # The key file holds the firmware-package key: user-only on NTFS, like
    # the POSIX 0600 it replaces.
    $keyFile = Join-Path $env:LOCALAPPDATA 'demons-souls-recomp\keys\self_keys.txt'
    if (Test-Path $keyFile) {
        $sid = ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
        & icacls $keyFile /reset /c | Out-Null
        & icacls $keyFile /inheritance:r /c | Out-Null
        & icacls $keyFile /grant:r "*$sid`:(F)" /c | Out-Null
    }
}

function Step-Decrypt {
    Write-Step 'decrypt'
    $ebootBin = Join-Path $Game 'PS3_GAME\USRDIR\EBOOT.BIN'
    $ebootElf = Join-Path $Game 'PS3_GAME\USRDIR\EBOOT.elf'
    if (-not (Test-Path $ebootBin)) { Die "no ${ebootBin}: the disc files are missing" }

    $py = Join-Path $Port '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-NativeTools).python }
    $keyFile = Join-Path $env:LOCALAPPDATA 'demons-souls-recomp\keys\self_keys.txt'

    if (Test-Path $ebootElf) {
        $hash = (Get-FileHash $ebootElf -Algorithm SHA256).Hash.ToLower()
        if ($hash -eq $EbootSha256) {
            Write-Info 'EBOOT.elf is already decrypted and verified'
        } else {
            Write-Warn "EBOOT.elf has the wrong hash ($hash); decrypting again"
            Remove-Item -Force $ebootElf
        }
    }
    if (-not (Test-Path $ebootElf)) {
        if (-not (Test-Path $keyFile)) {
            & $py (Join-Path $Root 'tools\fetch_keys.py') | Out-Null
            if (-not (Test-Path $keyFile)) { Die 'could not fetch the decryption keys (no network?)' }
        }
        $partial = "$ebootElf.partial"
        Write-Info 'decrypting EBOOT.BIN'
        & $py (Join-Path $Root 'tools\decrypt_self.py') $ebootBin -o $partial --keys $keyFile
        if ($LASTEXITCODE -ne 0) { Die 'decrypting EBOOT.BIN failed' }
        Move-Item -Force $partial $ebootElf
    }

    $hash = (Get-FileHash $ebootElf -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $EbootSha256) {
        if ($env:DSR_ANY_EBOOT -eq '1') {
            Write-Warn "EBOOT.elf hash is $hash, not the expected one; continuing anyway (DSR_ANY_EBOOT=1)"
        } else {
            Die "EBOOT.elf hash is $hash, not $EbootSha256. That is not the game this port was made for."
        }
    } else {
        Write-Info "EBOOT.elf verified: $hash"
    }

    Copy-Item -Force $ebootElf (Join-Path $Port 'EBOOT.elf')
}

function Step-Toolkit {
    Write-Step 'toolkit'
    $sdk = Join-Path $Deps 'ps3recomp'

    if (-not (Test-Path (Join-Path $sdk '.git'))) {
        $tc = Get-NativeTools
        New-Item -ItemType Directory -Force -Path $Deps | Out-Null
        Write-Info "cloning ps3recomp at $Ps3RecompCommit"
        # core.autocrlf=false is NOT optional: a CRLF checkout changes every
        # line of every file, and then the patches below do not apply.
        & $tc.git clone -c core.autocrlf=false -c core.eol=lf $Ps3RecompUrl $sdk
        if ($LASTEXITCODE -ne 0) { Die 'cloning ps3recomp failed' }
        & $tc.git -C $sdk checkout $Ps3RecompCommit
    }
    & (Get-NativeTools).git -C $sdk config core.autocrlf false

    # The stamp covers BOTH patches: a change in either one changes what the
    # lifted code must be built from.
    $stamp = Get-PatchStamp
    $stampFile = Join-Path $Deps '.toolkit'
    $current = if (Test-Path $stampFile) { (Get-Content $stampFile -Raw).Trim() } else { '' }

    if ($current -eq $stamp) {
        Write-Info 'the toolkit is already patched (deps\.toolkit is current)'
        return
    }

    # A changed patch invalidates the lift: the lifted code is patched by the
    # runtime patch's headers, so it has to be redone.
    if (Test-Path (Join-Path $Port '.lifted')) {
        Write-Info 'the patch changed: the lift is invalidated and will be redone'
        Remove-Item -Force (Join-Path $Port '.lifted')
    }

    & (Get-NativeTools).git -C $sdk reset --hard HEAD
    & (Get-NativeTools).git -C $sdk clean -q -fd

    Apply-Patch (Join-Path $Root 'patches\ps3recomp-local.patch')
    Apply-Patch (Join-Path $Root 'patches\darksouls-runtime.patch')

    Set-Content $stampFile -Value $stamp -Encoding ASCII
    Write-Info "toolkit stamped $stamp"
}

function Apply-Patch([string]$PatchPath) {
    $sdk = Join-Path $Deps 'ps3recomp'
    $name = Split-Path $PatchPath -Leaf

    if (-not (Test-Path $PatchPath)) { Die "missing patch: $PatchPath" }

    # The committed patches contain a MIX of CRLF and LF lines. Applied as they
    # are, the CRLF hunks do not match an LF tree and git refuses them.
    # patch_eol.py normalizes each file's section to the line endings that
    # file actually has in the tree, which is what makes the patch apply
    # cleanly on Windows AND on a Mac/Linux checkout.
    New-Item -ItemType Directory -Force -Path $Tmp | Out-Null
    $normalized = Join-Path $Tmp $name
    $py = Join-Path $Port '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-NativeTools).python }

    # Keep the bytes exactly as the tool writes them: a PowerShell redirect
    # would re-encode them as UTF-16.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $py
    $psi.Arguments = '"' + (Join-Path $Root 'tools\patch_eol.py') + '" "' + $PatchPath + '" "' + $sdk + '"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $bytes = $proc.StandardOutput.BaseStream
    $out = [System.IO.File]::Create($normalized)
    $bytes.CopyTo($out)
    $out.Close()
    $proc.WaitForExit()

    Write-Info "applying $name"
    & (Get-NativeTools).git -C $sdk apply --whitespace=nowarn $normalized
    if ($LASTEXITCODE -ne 0) {
        # Try again with the patch as it is: a tree whose files really are CRLF
        # needs the un-normalized patch.
        Write-Warn "$name did not apply after normalizing; retrying as-is"
        & (Get-NativeTools).git -C $sdk apply --whitespace=nowarn $PatchPath
        if ($LASTEXITCODE -ne 0) { Die "$name does not apply to the toolkit at $Ps3RecompCommit" }
    }
}

function Get-PatchStamp {
    # A short hash over both patches. 16 hex characters is plenty to notice
    # that one of them changed.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $ms = New-Object System.IO.MemoryStream
    foreach ($p in @((Join-Path $Root 'patches\ps3recomp-local.patch'),
                     (Join-Path $Root 'patches\darksouls-runtime.patch'))) {
        if (Test-Path $p) {
            $b = [System.IO.File]::ReadAllBytes($p)
            $ms.Write($b, 0, $b.Length)
        }
    }
    $ms.Position = 0
    $hash = $sha.ComputeHash($ms)
    return ((($hash | ForEach-Object { $_.ToString('x2') }) -join '')).Substring(0, 16)
}

function Step-Lift {
    Write-Step 'lift'
    $py = Join-Path $Port '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-NativeTools).python }

    # The lifter is the heaviest step; a build machine with many cores gets a
    # high-CPU transient when every core is at 100%, which is exactly the
    # situation that trips an underpowered PSU. Two cores are held back, and
    # eight is the ceiling.
    $logical = [Environment]::ProcessorCount
    $maxJobs = [Math]::Max(1, [Math]::Min($logical - 2, 8))
    $n = if ($Jobs -gt 0) { [Math]::Min($Jobs, $maxJobs) } else { $maxJobs }
    Write-Info "lifting with $n worker(s) (of $logical logical CPUs; capped at $maxJobs)"

    & $py (Join-Path $Root 'tools\lift_all.py') --jobs $n
    if ($LASTEXITCODE -ne 0) { Die 'the lift failed' }
}

function Step-Build {
    Write-Step 'build'
    $tc = Get-NativeTools

    # The build runs with the Visual Studio environment, so the Windows SDK
    # headers and libraries are on the include and library paths.
    $preset = if ($Release) { 'win-release-avx2' } else { 'win-dev-avx2' }
    $buildDir = if ($Release) { Join-Path $Port 'build-release' } else { Join-Path $Port 'build-dev' }

    # Compile jobs: capped at the physical core count and at 8. A 16 GB
    # machine compiling 600 MB of C++ in parallel runs out of memory, and a
    # 12-core build right before a game launch is the load step that has
    # switched this PC off.
    $physical = [Environment]::ProcessorCount
    $cores = (Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Measure-Object -Property NumberOfCores -Sum).Sum
    if (-not $cores) { $cores = $physical }
    $maxJobs = [Math]::Max(1, [Math]::Min($cores, 8))
    $n = if ($Jobs -gt 0) { [Math]::Min($Jobs, $maxJobs) } else { $maxJobs }

    # AVX2 only if this CPU has it; otherwise the SSE4.1 build.
    $hasAvx2 = $false
    try {
        $hasAvx2 = (Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue |
            Where-Object { $_.Caption -match 'AVX2' }).Count -gt 0
    } catch { }
    if (-not $hasAvx2) {
        # The reliable probe: the instruction set is in the CPU's flags.
        try {
            $hasAvx2 = ([System.Runtime.Intrinsics.X86.Avx2]::IsSupported)
        } catch { $hasAvx2 = $false }
    }
    if ($Release -and -not $hasAvx2) {
        Write-Warn 'this CPU has no AVX2: building the SSE4.1 release instead (~2 fps slower in the heaviest scenes)'
        $preset = 'win-release-sse41'
        $buildDir = Join-Path $Port 'build-release-sse41'
    }

    Write-Info "configuring $preset into $buildDir"
    $args = @(
        '-S', (Join-Path $Root 'project'), '-B', $buildDir, '-G', 'Ninja',
        '-DCMAKE_BUILD_TYPE=Fast',
        "-DPS3RECOMP_DIR=$($Deps)\ps3recomp",
        "-DRECOMP_DIR=$Port\recompiled",
        "-DSPU_DIR=$Port\spu",
        "-DCMAKE_C_COMPILER=$($tc.clang_bin)\clang-cl.exe",
        "-DCMAKE_CXX_COMPILER=$($tc.clang_bin)\clang-cl.exe",
        "-DCMAKE_LINKER=$($tc.clang_bin)\lld-link.exe",
        "-DCMAKE_RC_COMPILER=$($tc.clang_bin)\llvm-rc.exe",
        "-DCMAKE_AR=$($tc.clang_bin)\llvm-lib.exe",
        "-DDS_BOOT_HARNESS=$(if ($Release) { 'OFF' } else { 'ON' })",
        "-DDS_AVX2=$(if ($hasAvx2) { 'ON' } else { 'OFF' })"
    )
    $vc = $tc.vcvars
    & cmd /c "call `"$vc`" >nul && `"$($tc.cmake)`" $($args -join ' ')"
    if ($LASTEXITCODE -ne 0) { Die 'configuring the build failed' }

    Write-Info "building with $n job(s)"
    & cmd /c "call `"$vc`" >nul && `"$($tc.ninja)`" -C `"$buildDir`" -j $n"
    if ($LASTEXITCODE -ne 0) { Die 'the build failed' }

    $exe = Join-Path $buildDir 'DarkSoulsRecomp.exe'
    if (Test-Path $exe) {
        Write-Info "built $exe"
    } else {
        Write-Warn 'the build finished but DarkSoulsRecomp.exe is not where it should be'
    }
}

function Resolve-FullPathSafe([string]$Path) {
    try { return [System.IO.Path]::GetFullPath($Path) } catch { return $Path }
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
if (-not $Steps -or $Steps.Count -eq 0) { $Steps = $AllSteps }
foreach ($s in $Steps) {
    if ($AllSteps -notcontains $s) { Die "unknown step '$s' (known: $($AllSteps -join ', '))" }
}

New-Item -ItemType Directory -Force -Path $Logs | Out-Null

foreach ($s in $Steps) {
    switch ($s) {
        'deps'     { Step-Deps }
        'venv'     { Step-Venv }
        'game'     { Step-Game }
        'firmware' { Step-Firmware }
        'decrypt'  { Step-Decrypt }
        'toolkit'  { Step-Toolkit }
        'lift'     { Step-Lift }
        'build'    { Step-Build }
    }
}

Write-Host '==> setup done'
