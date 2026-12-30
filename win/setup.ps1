<#
.SYNOPSIS
    Unhollowed (Dark Souls native port) on Windows: from your own disc image to DarkSoulsRecomp.exe.

.DESCRIPTION
    The same eight steps as mac/setup.sh, so the two cannot drift:

        deps -> venv -> game -> firmware -> decrypt -> toolkit -> lift -> build

    Each step skips what is already done, so running it again continues where it stopped. SETUP.bat (next to
    PLAY.bat) runs it with a file picker for the disc image; this script is the same thing from a console:

        $env:DSR_ISO = 'D:\Dark Souls (USA) (En,Fr,Es).iso'; .\win\setup.ps1     # a .dkey next to it is used
        .\win\setup.ps1 lift build                                                  # only those steps

    Needs: Visual Studio 2022 (or its Build Tools) with "Desktop development with C++", LLVM (clang-cl), CMake,
    Ninja (CMake and Ninja also come with Visual Studio), Git and Python 3.10+.
    Everything it writes (game\, port\, deps\, dev_flash\, .venv\) comes from your disc or is fetched, and is
    .gitignore'd. Environment: DSR_ISO, DSR_KEY (32 hex digits or a .dkey file), DSR_KEYS (the key file),
    DSR_DEV_FLASH, JOBS (compile / lift jobs, at most 8), DSR_ANY_EBOOT=1 (warn instead of stopping on another EBOOT),
    DSR_LIFT_OPT=0 (build the lifted PPU code as it is, not tools/lift_opt.py's copy), DSR_LIFT_OPT_PASSES=a,b,...

    Built on the Windows setup contributed in PR #2 by huanghuangdaquan-beep (toolchain discovery, the patch apply
    that copes with mixed line endings), with its steps matched to mac/setup.sh.
#>
[CmdletBinding()]
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Steps = @())

Set-StrictMode -Version Latest
# 'Continue', not 'Stop': Windows PowerShell 5.1 turns a native tool's stderr into a terminating error under 'Stop'
# even when the tool succeeds. Every tool's exit code is checked below instead.
$ErrorActionPreference = 'Continue'

$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root   # the tools use repository-relative paths

$Ps3RecompUrl = 'https://github.com/sp00nznet/ps3recomp.git'
$Ps3RecompCommit = '4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514'
$EbootSha256 = '4dced0c3a2c954cd5f782e329a585ed5f51f06c1127efdbd2d579e73cae98a2c'

$Venv = Join-Path $Root '.venv'
$Vpy = Join-Path $Venv 'Scripts\python.exe'
$Build = Join-Path $Root 'port\build'
$Keys = if ($env:DSR_KEYS) { $env:DSR_KEYS } else { Join-Path $env:LOCALAPPDATA 'dark-souls-recomp\keys\self_keys.txt' }
$Game = Join-Path $Root 'game'
$UsrDir = Join-Path $Game 'PS3_GAME\USRDIR'
$Elf = Join-Path $UsrDir 'EBOOT.elf'
$DevFlash = if ($env:DSR_DEV_FLASH) { $env:DSR_DEV_FLASH } else { Join-Path $Root 'dev_flash' }

$AllSteps = @('deps', 'venv', 'game', 'firmware', 'decrypt', 'toolkit', 'lift', 'build')

# --------------------------------------------------------------------------------------------------------------------
# Output
# --------------------------------------------------------------------------------------------------------------------
function Say([string]$Text) { Write-Host "==> $Text" }      # one line per step (the launcher can read these)
function Info([string]$Text) { Write-Host "    $Text" }
function Warn([string]$Text) { Write-Host "    ! $Text" -ForegroundColor Yellow }
function Fail([string]$Text) { Write-Host "ERROR: $Text" -ForegroundColor Red; exit 1 }

function Jobs {
    # The lift and the compile are the heaviest steps. Two CPUs are left free and 8 is the ceiling: a machine
    # running every core flat out is the load step that has switched one of the test PCs off.
    $logical = [Environment]::ProcessorCount
    $max = [Math]::Max(1, [Math]::Min($logical - 2, 8))
    if ($env:JOBS -and [int]$env:JOBS -gt 0) { return [Math]::Min([int]$env:JOBS, $max) }
    return $max
}

# --------------------------------------------------------------------------------------------------------------------
# Toolchain discovery: every tool is probed by running it (a stale PATH entry is a configure that dies minutes in)
# --------------------------------------------------------------------------------------------------------------------
function Test-Runs([string]$Exe, [string[]]$ProbeArgs) {
    if (-not $Exe -or -not (Test-Path $Exe)) { return $false }
    try { & $Exe @ProbeArgs *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

function Find-VsPath {
    foreach ($w in @((Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'),
                     (Join-Path $env:ProgramFiles 'Microsoft Visual Studio\Installer\vswhere.exe'))) {
        if ($w -and (Test-Path $w)) {
            $vs = & $w -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
            if ($vs) { return ($vs | Select-Object -First 1) }
        }
    }
    return $null
}

function Find-Clang {
    $reg = Get-ItemProperty -Path 'HKLM:\SOFTWARE\LLVM\LLVM' -ErrorAction SilentlyContinue   # the LLVM installer's
    if ($reg -and $reg.PSObject.Properties['(default)'] -and (Test-Path (Join-Path $reg.'(default)' 'bin\clang-cl.exe'))) {
        return (Join-Path $reg.'(default)' 'bin')
    }
    if ($env:LLVM_DIR -and (Test-Path (Join-Path $env:LLVM_DIR 'clang-cl.exe'))) { return $env:LLVM_DIR }
    if (Test-Path 'C:\Program Files\LLVM\bin\clang-cl.exe') { return 'C:\Program Files\LLVM\bin' }
    $cmd = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
    if ($cmd) { return (Split-Path $cmd.Source -Parent) }
    return $null
}

function Find-Exe([string]$Name, [string[]]$Extra) {   # on PATH (runs), else the extra places (Visual Studio's copy)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Runs $cmd.Source @('--version'))) { return $cmd.Source }
    foreach ($p in $Extra) { if (Test-Runs $p @('--version')) { return $p } }
    return $null
}

function Find-Python {
    # Every Python 3.10+, conda's last (a conda Python often cannot load cryptography's OpenSSL in a venv) and never
    # the Microsoft Store stubs in WindowsApps (they open the Store instead of running anything).
    if ($env:PY) { return @($env:PY) }
    $c = New-Object System.Collections.Generic.List[string]
    $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($launcher) {
        foreach ($line in (& $launcher.Source -0p 2>$null)) {
            if ($line -match '([A-Za-z]:\\.+python\.exe)\s*$') { $c.Add($Matches[1]) }
        }
    }
    foreach ($base in @((Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles)) {
        Get-ChildItem $base -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | ForEach-Object { $c.Add((Join-Path $_.FullName 'python.exe')) }
    }
    foreach ($p in @(Get-Command python.exe -All -ErrorAction SilentlyContinue)) { $c.Add($p.Source) }
    $ok = New-Object System.Collections.Generic.List[string]
    $conda = New-Object System.Collections.Generic.List[string]
    foreach ($p in ($c | Select-Object -Unique)) {
        if (-not (Test-Path $p) -or $p -match '\\WindowsApps\\') { continue }
        try { & $p -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' *> $null } catch { continue }
        if ($LASTEXITCODE -ne 0) { continue }
        if ($p -match '(?i)conda') { $conda.Add($p) } else { $ok.Add($p) }
    }
    return @($ok) + @($conda)
}

function Get-Tools {
    $t = @{}
    $vs = Find-VsPath
    if (-not $vs) { Fail 'Visual Studio C++ tools not found: install Visual Studio 2022 (or its Build Tools) with "Desktop development with C++"' }
    $t.vs = $vs
    $t.vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
    if (-not (Test-Path $t.vcvars)) { Fail "no vcvars64.bat in $vs" }
    $vsCmake = Join-Path $vs 'Common7\IDE\CommonExtensions\Microsoft\CMake'
    $t.clang = Find-Clang
    if (-not $t.clang) { Fail 'clang-cl not found: install LLVM (winget install LLVM.LLVM)' }
    foreach ($exe in @('clang-cl.exe', 'lld-link.exe', 'llvm-rc.exe', 'llvm-lib.exe')) {
        if (-not (Test-Path (Join-Path $t.clang $exe))) { Fail "LLVM is missing $exe (in $($t.clang))" }
    }
    $t.cmake = Find-Exe 'cmake.exe' @((Join-Path $env:ProgramFiles 'CMake\bin\cmake.exe'), (Join-Path $vsCmake 'CMake\bin\cmake.exe'))
    if (-not $t.cmake) { Fail 'cmake not found: winget install Kitware.CMake (or the C++ CMake tools in Visual Studio)' }
    $t.ninja = Find-Exe 'ninja.exe' @((Join-Path $vsCmake 'Ninja\ninja.exe'))
    if (-not $t.ninja) { Fail 'ninja not found: winget install Ninja-build.Ninja (or the C++ CMake tools in Visual Studio)' }
    $t.git = Find-Exe 'git.exe' @((Join-Path $env:ProgramFiles 'Git\cmd\git.exe'))
    if (-not $t.git) { Fail 'git not found: winget install Git.Git' }
    return $t
}

function Has-Avx2 {
    # PF_AVX2_INSTRUCTIONS_AVAILABLE (40) through IsProcessorFeaturePresent. The build defaults to AVX2 (and FMA): a
    # CPU without it gets the SSE4.1 build, which the exe's own check (project/win_cpu_guard.c) would otherwise ask for.
    try {
        Add-Type -Namespace DsrSetup -Name Cpu -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint f);' -ErrorAction SilentlyContinue
        return [DsrSetup.Cpu]::IsProcessorFeaturePresent(40)
    } catch { return $true }
}

function Has-Avx512 {
    # PF_AVX512F_INSTRUCTIONS_AVAILABLE (41; false on Windows builds that do not know it). With AVX-512 the lifted SPU
    # code gets 32 vector registers instead of 16 (DS_SPU_AVX512): Kiln 51 -> 59 fps on a 7950X3D (2026-12-05).
    # Every CPU with AVX-512F that can run this has VL/BW/DQ too; the exe's own check tests all four.
    # DSR_AVX512=0 builds without it.
    if ($env:DSR_AVX512 -eq '0') { return $false }
    if (-not (Has-Avx2)) { return $false }
    try {
        Add-Type -Namespace DsrSetup -Name Cpu -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint f);' -ErrorAction SilentlyContinue
        return [DsrSetup.Cpu]::IsProcessorFeaturePresent(41)
    } catch { return $false }
}

function Need-Venv { if (-not (Test-Path $Vpy)) { Fail 'no Python environment yet: run win\setup.ps1 venv first' } }

function Disc-Key {
    # DSR_KEY: 32 hex digits or a key file; else a .dkey / .key next to the image. A Redump .dkey is 16 raw bytes.
    $src = $env:DSR_KEY
    if (-not $src) {
        $stem = [System.IO.Path]::ChangeExtension($env:DSR_ISO, $null).TrimEnd('.')
        foreach ($s in @('.dkey', '.key')) { if (Test-Path "$stem$s") { $src = "$stem$s"; break } }
    }
    if (-not $src) { return $null }
    if (Test-Path $src) {
        $b = [System.IO.File]::ReadAllBytes($src)
        if ($b.Length -eq 16) { return (($b | ForEach-Object { $_.ToString('x2') }) -join '') }
        $src = [System.Text.Encoding]::ASCII.GetString($b).Trim()
    }
    if ($src -match '^[0-9A-Fa-f]{32}$') { return $src }
    return $null
}

function Run-Py([string[]]$PyArgs, [string]$What) {
    & $Vpy @PyArgs
    if ($LASTEXITCODE -ne 0) { Fail $What }
}

# --------------------------------------------------------------------------------------------------------------------
# Steps
# --------------------------------------------------------------------------------------------------------------------
if (-not $Steps -or $Steps.Count -eq 0) { $Steps = $AllSteps }
foreach ($s in $Steps) { if ($AllSteps -notcontains $s) { Write-Host "unknown step '$s' ($($AllSteps -join ' '))"; exit 2 } }

foreach ($s in $Steps) {
    switch ($s) {
    'deps' {
        Say 'deps (build tools)'
        $t = Get-Tools
        $py = @(Find-Python)
        if ($py.Count -eq 0) { Fail 'no Python 3.10 or newer: winget install Python.Python.3.12' }
        Info "Visual Studio : $($t.vs)"
        Info "LLVM          : $($t.clang)"
        Info "cmake / ninja : $($t.cmake) / $($t.ninja)"
        Info "git / python  : $($t.git) / $($py[0])"
        if (-not (Has-Avx2)) { Warn 'this CPU has no AVX2: the build will use the SSE4.1 code (a little slower)' }
    }
    'venv' {
        Say 'venv (Python environment)'
        $check = 'import sys; from cryptography.hazmat.primitives.ciphers import Cipher; assert sys.version_info >= (3, 10)'
        $ok = $false
        if (Test-Path $Vpy) { & $Vpy -c $check *> $null; $ok = ($LASTEXITCODE -eq 0) }
        if (-not $ok) {
            $pys = @(Find-Python)
            if ($pys.Count -eq 0) { Fail 'no Python 3.10 or newer: winget install Python.Python.3.12' }
            foreach ($p in $pys) {
                if (Test-Path $Venv) { Remove-Item -Recurse -Force $Venv }
                & $p -m venv $Venv *> $null
                if ($LASTEXITCODE -ne 0) { Info "${p}: could not create a venv"; continue }
                & $Vpy -m pip install --quiet --disable-pip-version-check 'cryptography>=41'
                if ($LASTEXITCODE -ne 0) { Fail 'pip could not install cryptography (internet connection?)' }
                & $Vpy -c $check *> $null
                if ($LASTEXITCODE -eq 0) { $ok = $true; break }
                Info "${p}: cryptography does not load with it, trying the next Python"
            }
            if (-not $ok) {
                if (Test-Path $Venv) { Remove-Item -Recurse -Force $Venv }
                Fail 'no Python here loads cryptography (install Python 3.12 from python.org, then run this again)'
            }
        }
        # Pillow: tools\kbm_icons.py draws the keyboard / mouse and Xbox button icons with it (an older venv gets it now)
        & $Vpy -c 'import PIL' *> $null
        if ($LASTEXITCODE -ne 0) {
            & $Vpy -m pip install --quiet --disable-pip-version-check 'Pillow>=10'
            if ($LASTEXITCODE -ne 0) { Warn 'pip could not install Pillow: the game keeps the PS3 button icons' }
        }
        Info "$(& $Vpy --version 2>&1) in $Venv"
    }
    'game' {
        Say 'game (files from your disc image)'
        Need-Venv
        if (Test-Path (Join-Path $Game '.extracted')) { Info 'already extracted (game\)'; continue }
        if (Test-Path (Join-Path $UsrDir 'EBOOT.BIN')) {
            # game\ from an earlier setup or put there by hand: never wiped here (it may even be a link elsewhere)
            Set-Content (Join-Path $Game '.extracted') -Value 'present' -Encoding ASCII
            Info 'game\ is already there'
            continue
        }
        if (-not $env:DSR_ISO -or -not (Test-Path $env:DSR_ISO)) { Fail 'set DSR_ISO to your Dark Souls disc image (.iso), or run SETUP.bat' }
        $st = (& $Vpy tools\iso_extract.py $env:DSR_ISO status 2>$null | Select-Object -Last 1)
        $keyArgs = @()
        switch ($st) {
            'decrypted' { Info 'decrypted disc image: no disc key needed' }
            'encrypted' {
                $key = Disc-Key
                if (-not $key) { Fail 'need the disc key: put the .dkey next to the image, or set DSR_KEY to its 32 hex digits' }
                $st = (& $Vpy tools\iso_extract.py $env:DSR_ISO status --key $key 2>$null | Select-Object -Last 1)
                if ($st -ne 'key-ok') { Fail 'the disc key does not decrypt this image (is the .dkey for this exact disc?)' }
                $keyArgs = @('--key', $key)
            }
            default { Fail "$($env:DSR_ISO) is not a PS3 game disc image (Dark Souls, BLUS-30782)" }
        }
        $drive = (Get-Item $Root).PSDrive
        if ($drive -and $drive.Free -and $drive.Free -lt 8GB) { Fail "need about 8 GB free for game\ ($([math]::Round($drive.Free / 1GB, 1)) GB free)" }
        New-Item -ItemType Directory -Force -Path $Game | Out-Null
        Run-Py (@('-u', 'tools\iso_extract.py', $env:DSR_ISO, 'get', 'game') + $keyArgs + @('--all')) 'extraction failed'
        # the disc's firmware update too (--all leaves PS3_UPDATE out), so no later step needs the image again
        & $Vpy tools\iso_extract.py $env:DSR_ISO get game @keyArgs /PS3_UPDATE/PS3UPDAT.PUP *> $null
        if ($LASTEXITCODE -ne 0) { Fail "could not copy the disc's PS3_UPDATE/PS3UPDAT.PUP" }
        Run-Py @('-u', 'tools\udf_rename.py', $env:DSR_ISO, 'game') "renaming to the disc's real file names failed"
        if (-not (Test-Path (Join-Path $UsrDir 'EBOOT.BIN'))) { Fail 'no EBOOT.BIN after extraction: is this Dark Souls (BLUS-30782)?' }
        Set-Content (Join-Path $Game '.extracted') -Value (Get-Date -Format o) -Encoding ASCII
    }
    'firmware' {
        Say "firmware (dev_flash\ from the disc's PS3 update)"
        Need-Venv
        $ext = Join-Path $DevFlash 'sys\external'
        if ((Test-Path (Join-Path $ext 'flashMP3.pic')) -and (Test-Path (Join-Path $ext 'flashATRAC.pic'))) {
            Info "already there ($DevFlash)"; continue
        }
        $pup = Join-Path $Game 'PS3_UPDATE\PS3UPDAT.PUP'
        if (Test-Path $pup) { $src = @('--pup', $pup) }
        elseif ($env:DSR_ISO -and (Test-Path $env:DSR_ISO)) { $src = @('--iso', $env:DSR_ISO) }
        else { Fail "the disc's firmware update is needed once more: choose your disc image again (SETUP.bat)" }
        New-Item -ItemType Directory -Force -Path (Split-Path $Keys) | Out-Null
        if (Test-Path $DevFlash) {
            # a dev_flash\ without the codecs: add sys\external, keep everything else in it
            $tmp = Join-Path $Root 'dev_flash.fw'
            if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
            & $Vpy tools\install_firmware.py @src -o $tmp --keys $Keys --only sys/external *> $null
            if ($LASTEXITCODE -ne 0) { Fail "could not install the firmware from the disc's update" }
            New-Item -ItemType Directory -Force -Path $ext | Out-Null
            Get-ChildItem (Join-Path $tmp 'sys\external') | ForEach-Object {
                if (-not (Test-Path (Join-Path $ext $_.Name))) { Copy-Item $_.FullName $ext }
            }
            Remove-Item -Recurse -Force $tmp
        } else {
            & $Vpy tools\install_firmware.py @src -o $DevFlash --keys $Keys *> $null
            if ($LASTEXITCODE -ne 0) { Fail "could not install the firmware from the disc's update" }
        }
        Info "$DevFlash ok"
    }
    'decrypt' {
        Say 'decrypt (EBOOT.BIN -> EBOOT.elf)'
        Need-Venv
        if (-not (Test-Path $Elf)) {
            if (-not (Test-Path $Keys)) {
                New-Item -ItemType Directory -Force -Path (Split-Path $Keys) | Out-Null
                & $Vpy tools\fetch_keys.py --out $Keys *> $null
                if ($LASTEXITCODE -ne 0) { Fail "could not fetch the decryption keys (downloaded once from RPCS3's public source)" }
            }
            & $Vpy tools\decrypt_self.py (Join-Path $UsrDir 'EBOOT.BIN') -o "$Elf.partial" --keys $Keys
            if ($LASTEXITCODE -ne 0) { Remove-Item -Force "$Elf.partial" -ErrorAction SilentlyContinue; Fail 'could not decrypt EBOOT.BIN' }
            Move-Item -Force "$Elf.partial" $Elf
        }
        $sum = (Get-FileHash $Elf -Algorithm SHA256).Hash.ToLower()
        if ($sum -ne $EbootSha256) {
            if ($env:DSR_ANY_EBOOT) { Warn "EBOOT.elf $sum is not the tested one" }
            else { Fail "EBOOT.elf sha256 $sum is not the tested BLUS-30782 v1.00 ELF (DSR_ANY_EBOOT=1 to go on anyway)" }
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'port') | Out-Null
        Copy-Item -Force $Elf (Join-Path $Root 'port\EBOOT.elf')
        Info 'EBOOT.elf ok'
    }
    'toolkit' {
        Say "toolkit (ps3recomp + this port's patches)"
        $t = Get-Tools
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $Root 'patches\ps3recomp-local.patch')) +
                 [System.IO.File]::ReadAllBytes((Join-Path $Root 'patches\darksouls-runtime.patch'))
        $stamp = (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 16)
        $stampFile = Join-Path $Root 'deps\.toolkit'
        $current = if (Test-Path $stampFile) { (Get-Content $stampFile -Raw).Trim() } else { '' }
        if ($current -ne $stamp) {
            $sdk = Join-Path $Root 'deps\ps3recomp'
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'deps') | Out-Null
            if (-not (Test-Path (Join-Path $sdk '.git'))) {
                & $t.git clone -q $Ps3RecompUrl $sdk
                if ($LASTEXITCODE -ne 0) { Fail 'git clone of ps3recomp failed' }
            }
            & $t.git -C $sdk fetch -q origin $Ps3RecompCommit 2>$null
            & $t.git -C $sdk checkout -q -f $Ps3RecompCommit
            if ($LASTEXITCODE -ne 0) { Fail "commit $Ps3RecompCommit not found" }
            & $t.git -C $sdk clean -q -fd
            foreach ($p in @('ps3recomp-local', 'darksouls-runtime')) {
                $pf = Join-Path $Root "patches\$p.patch"
                & $t.git -C $sdk apply --check --whitespace=nowarn $pf 2>$null
                if ($LASTEXITCODE -ne 0) {
                    # The committed patches mix CRLF and LF sections (made on Windows and on the Mac): give each file's
                    # section the line endings that file has in this checkout (tools/patch_eol.py), byte for byte.
                    $lf = Join-Path $Root "deps\$p.eol.patch"
                    $psi = New-Object System.Diagnostics.ProcessStartInfo
                    $psi.FileName = $Vpy
                    $psi.Arguments = "`"$(Join-Path $Root 'tools\patch_eol.py')`" `"$pf`" `"$sdk`""
                    $psi.UseShellExecute = $false
                    $psi.RedirectStandardOutput = $true
                    $proc = [System.Diagnostics.Process]::Start($psi)
                    $out = [System.IO.File]::Create($lf)
                    $proc.StandardOutput.BaseStream.CopyTo($out)
                    $out.Close()
                    $proc.WaitForExit()
                    if ($proc.ExitCode -ne 0) { Fail "could not read $p.patch" }
                    $pf = $lf
                }
                & $t.git -C $sdk apply --whitespace=nowarn $pf
                if ($LASTEXITCODE -ne 0) { Fail "$p.patch did not apply" }
            }
            Set-Content $stampFile -Value $stamp -Encoding ASCII
            Remove-Item -Force (Join-Path $Root 'port\.lifted') -ErrorAction SilentlyContinue
        }
        Info "deps\ps3recomp @ $($Ps3RecompCommit.Substring(0, 8)) + patches"
    }
    'lift' {
        Say 'lift (PPU + SPU code to C; a few minutes)'
        Need-Venv
        if (-not (Test-Path (Join-Path $Root 'port\EBOOT.elf'))) { Fail 'no port\EBOOT.elf: run the decrypt step' }
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'logs\lsdump') | Out-Null
        $n = Jobs
        Info "with $n worker(s)"
        Run-Py @('tools\lift_all.py', '--jobs', "$n", '--dev-flash', $DevFlash) 'the lift failed (port\lift*.log)'
    }
    'build' {
        Say 'build (cmake + ninja -> port\build)'
        Need-Venv
        if (-not (Test-Path (Join-Path $Root 'port\.lifted'))) { Fail 'nothing lifted yet: run the lift step' }
        $t = Get-Tools
        foreach ($d in @('hdd0', 'hdd1', 'logs', 'saves')) { New-Item -ItemType Directory -Force -Path (Join-Path $Root $d) | Out-Null }
        $avx2 = if (Has-Avx2) { 'ON' } else { 'OFF' }
        $avx512 = if (Has-Avx512) { 'ON' } else { 'OFF' }
        # every lifted PPU unit at -O2, as mac/setup.sh does (~9% less PPU time, same results)
        $o2 = (Get-ChildItem (Join-Path $Root 'port\recompiled') -Filter 'ppu_recomp_*.cpp' |
               Where-Object { $_.BaseName -match '^ppu_recomp_\d+$' } |
               ForEach-Object { $_.BaseName.Substring(11) }) -join ';'
        $R = $Root -replace '\\', '/'
        $L = $t.clang -replace '\\', '/'
        # tools/lift_opt.py's copy of the lifted PPU code (the lift step wrote it; configure keeps it current)
        $liftOpt = if ($env:DSR_LIFT_OPT -eq '0') { 'OFF' } else { 'ON' }
        $cfg = @(
            "`"$($t.cmake)`" -S `"$R/project`" -B `"$R/port/build`" -G Ninja -DCMAKE_BUILD_TYPE=Fast -DDS_BOOT_HARNESS=ON",
            "-DCMAKE_MAKE_PROGRAM=`"$($t.ninja -replace '\\', '/')`"",
            "-DPS3RECOMP_DIR=`"$R/deps/ps3recomp`" -DRECOMP_DIR=`"$R/port/recompiled`" -DSPU_DIR=`"$R/port/spu`"",
            "-DCMAKE_C_COMPILER=`"$L/clang-cl.exe`" -DCMAKE_CXX_COMPILER=`"$L/clang-cl.exe`" -DCMAKE_LINKER=`"$L/lld-link.exe`"",
            "-DCMAKE_RC_COMPILER=`"$L/llvm-rc.exe`" -DCMAKE_AR=`"$L/llvm-lib.exe`" -DDS_AVX2=$avx2 -DDS_SPU_AVX512=$avx512 -DDS_PPU_O2_UNITS=`"$o2`" -DDS_LIFT_OPT=$liftOpt `"-DDS_LIFT_OPT_PASSES=$env:DSR_LIFT_OPT_PASSES`""
        ) -join ' '
        $n = Jobs
        # one .cmd so the Visual Studio environment (Windows SDK headers and libraries) is set for both commands
        $cmdFile = Join-Path $Root 'port\setup_build.cmd'
        $lines = @('@echo off', "call `"$($t.vcvars)`" >nul || exit /b 4", "$cfg || exit /b 5")
        # DSR_CONFIGURE_ONLY=1: configure and stop (checks the toolchain and the cmake line without the long compile)
        if (-not $env:DSR_CONFIGURE_ONLY) { $lines += "`"$($t.ninja)`" -C `"$R/port/build`" -j $n || exit /b 6" }
        $lines | Set-Content $cmdFile -Encoding ASCII
        Info "AVX2 $avx2, AVX-512 $avx512, $n compile job(s)"
        & cmd.exe /d /c "`"$cmdFile`""
        $code = $LASTEXITCODE
        Remove-Item -Force $cmdFile -ErrorAction SilentlyContinue
        if ($code -eq 5) { Fail 'cmake could not configure the build' }
        if ($code -ne 0) { Fail 'the build failed (see above)' }
        if ($env:DSR_CONFIGURE_ONLY) { Info 'configured (DSR_CONFIGURE_ONLY: not compiled)'; continue }
        if (-not (Test-Path (Join-Path $Build 'DarkSoulsRecomp.exe'))) { Fail 'the build ended without DarkSoulsRecomp.exe' }
        Info "built: $Build\DarkSoulsRecomp.exe  (play: UnhollowedLauncher.exe or PLAY.bat)"
        # The keyboard / mouse and Xbox button icons, drawn from this disc's own atlases (textures\kbm, textures\xbox;
        # the launcher draws the keyboard ones again when the key bindings change). Not fatal: without them the
        # game shows the PS3 icons.
        & $Vpy -c 'import PIL' *> $null
        if ($LASTEXITCODE -eq 0) {
            & $Vpy (Join-Path $Root 'tools\kbm_icons.py') $UsrDir
            if ($LASTEXITCODE -ne 0) { Warn 'the button icons could not be drawn: the game keeps the PS3 icons' }
        } else { Warn 'no Pillow in the Python environment: the game keeps the PS3 button icons' }
    }
    }
}
Say 'done'
