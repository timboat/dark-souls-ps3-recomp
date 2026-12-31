#!/bin/zsh
# Unhollowed: Dark Souls (BLUS-30782) on macOS (Apple silicon): from your own disc image to a native arm64 build drawn
# by ps3recomp's Metal backend. Same steps as the Windows recipe in docs/NOTES.md.
#
#   DSR_ISO="/path/to/Dark Souls (USA) (En,Fr,Es).iso" mac/setup.sh          # a .dkey next to it is used
#   DSR_ISO=<Redump .iso> DSR_KEY=<32 hex digits or a .dkey file> mac/setup.sh
#   mac/setup.sh [step ...]                                                   # only those steps
#
# Steps, in order (default: all): deps venv game firmware decrypt toolkit lift build
#   deps     Xcode command-line tools + Homebrew cmake ninja sdl2 glslang spirv-cross python (ffmpeg for movies)
#   venv     .venv with cryptography (disc decryption)
#   game     the disc image -> game/ (tools/iso_extract.py --all, tools/udf_rename.py); skipped once done.
#            A decrypted image needs no key (tools/iso_extract.py status tells which kind it is)
#   firmware dev_flash/ (FMOD's MP3 / ATRAC codecs) from the disc's own PS3_UPDATE/PS3UPDAT.PUP
#            (tools/install_firmware.py); skipped once there
#   decrypt  game/PS3_GAME/USRDIR/EBOOT.BIN -> EBOOT.elf (tools/fetch_keys.py once, tools/decrypt_self.py),
#            checked against the tested ELF (DSR_ANY_EBOOT=1: warn only)
#   toolkit  deps/ps3recomp at the tested commit + patches/ps3recomp-local.patch + patches/darksouls-runtime.patch
#   lift     PPU + SPU code to C (port/recompiled, port/spu), FMOD's SPU plugins position-independent
#   build    cmake + ninja -> port/build_mac/DarkSoulsRecomp and DarkSoulsRecomp_window
#
# Re-running continues where it stopped: each step skips what is already done; the build is incremental.
# Everything it writes (game/, port/, deps/, .venv/) comes from your disc or is fetched, and is .gitignore'd.
# Environment: DSR_ISO, DSR_KEY, DSR_KEYS (key file, default ~/Library/Application Support/dark-souls-recomp/
# keys/self_keys.txt), JOBS (ninja -j), PY (the Python 3.10+ to use), DSR_LIFT_OPT=0 (build the lifted PPU code as it
# is, not tools/lift_opt.py's copy of it), DSR_LIFT_OPT_PASSES=a,b,... (its passes).
set -e
setopt pipefail
here=${0:A:h}
ROOT=${here:h}
cd "$ROOT"

PS3RECOMP_URL=https://github.com/sp00nznet/ps3recomp.git
PS3RECOMP_COMMIT=4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514
EBOOT_ELF_SHA256=4dced0c3a2c954cd5f782e329a585ed5f51f06c1127efdbd2d579e73cae98a2c
CODE_END=0x15704dc

VENV=$ROOT/.venv
VPY=$VENV/bin/python
BUILD=$ROOT/port/build_mac
KEYS=${DSR_KEYS:-$HOME/Library/Application Support/dark-souls-recomp/keys/self_keys.txt}
USRDIR=$ROOT/game/PS3_GAME/USRDIR
ELF=$USRDIR/EBOOT.elf

for p in /usr/local/bin /opt/homebrew/bin; do [ -d "$p" ] && path=("$p" ${path:#$p}); done
export PATH
BREW=${HOMEBREW_PREFIX:-$(brew --prefix 2>/dev/null)}; BREW=${BREW:-/opt/homebrew}
# Every Python 3.10+ on this Mac, conda's last: a conda Python's venv can fail to load cryptography's OpenSSL
# bindings, and an Anaconda / Miniconda install is often first on the PATH. The venv step takes the first one
# that works; PY=<python3> picks one.
pys=()
if [ -n "$PY" ]; then pys=("$PY")
else
    conda=()
    for v in 3.14 3.13 3.12 3.11 3.10; do
        for c in "$BREW/opt/python@$v/bin/python$v" ${(f)"$(whence -ap python$v 2>/dev/null)"}; do
            [ -x "$c" ] || continue
            (( ${pys[(Ie)$c]} + ${conda[(Ie)$c]} )) && continue
            if [[ "$c" == *conda* ]]; then conda+=("$c"); else pys+=("$c"); fi
        done
    done
    pys+=($conda)
fi
PY=${pys[1]:-}

ALL=(deps venv game firmware decrypt toolkit lift build)
if (( $# )); then steps=("$@"); else steps=($ALL); fi
for s in $steps; do (( ${ALL[(Ie)$s]} )) || { print -u2 -r -- "unknown step '$s' ($ALL)"; exit 2; }; done

say()  { print -r -- "==> $*"; }
fail() { print -r -- "ERROR: $*"; exit 1; }
need_venv() { [ -x "$VPY" ] || fail "no Python environment yet: run mac/setup.sh venv first"; }

for s in $steps; do
    case $s in
    deps)
        say "deps (build tools)"
        xcode-select -p >/dev/null 2>&1 || fail "Apple's command-line tools are missing: xcode-select --install"
        missing=()
        for t in cmake ninja glslangValidator spirv-cross git; do command -v $t >/dev/null || missing+=($t); done
        [ -e "$BREW/lib/libSDL2.dylib" ] || [ -n "$(brew --prefix sdl2 2>/dev/null)" ] || missing+=(sdl2)
        [ -n "$PY" ] || missing+=(python@3.12)
        if (( ${#missing} )); then
            missing=(${missing/glslangValidator/glslang})
            fail "missing: ${missing[*]}. Install with: brew install ${missing[*]}"
        fi
        avc=("$BREW"/lib/libavcodec.[0-9]*.dylib(N))
        (( ${#avc} )) || fail "FFmpeg is missing (the movie decoder is built against its headers): brew install ffmpeg"
        print -r -- "  cmake $(cmake --version | head -n 1 | cut -d' ' -f3), ninja $(ninja --version), $($PY --version 2>&1)" ;;
    venv)
        say "venv (Python environment)"
        # import the cipher module, not just the package: a conda Python's wheel can fail to load OpenSSL there
        vcheck='import sys; from cryptography.hazmat.primitives.ciphers import Cipher; assert sys.version_info >= (3, 10)'
        if ! "$VPY" -c "$vcheck" >/dev/null 2>&1; then
            (( ${#pys} )) || fail "no Python 3.10 or newer (brew install python@3.12)"
            ok=0
            for PY in $pys; do
                rm -rf "$VENV"
                "$PY" -m venv "$VENV" >/dev/null 2>&1 || { print -r -- "  $PY: could not create a venv"; continue; }
                "$VPY" -m pip install --quiet --disable-pip-version-check 'cryptography>=41' ||
                    fail "pip could not install cryptography (internet connection?)"
                if "$VPY" -c "$vcheck" >/dev/null 2>&1; then ok=1; break; fi
                print -r -- "  $PY: cryptography does not load with it, trying the next Python"
            done
            (( ok )) || { rm -rf "$VENV"; fail "no Python here loads cryptography (brew install python@3.12, then run this again)"; }
        fi
        print -r -- "  $("$VPY" --version 2>&1) in $VENV" ;;
    game)
        say "game (files from your disc image)"
        need_venv
        if [ -f "$ROOT/game/.extracted" ]; then print -r -- "  already extracted (game/)"; continue; fi
        [ -n "$DSR_ISO" ] && [ -f "$DSR_ISO" ] || fail "set DSR_ISO to your Dark Souls disc image (.iso)"
        st=$("$VPY" tools/iso_extract.py "$DSR_ISO" status) || true
        keyarg=()
        case $st in
        decrypted) print -r -- "  decrypted disc image: no disc key needed" ;;
        encrypted)
            key=${DSR_KEY:-}
            if [ -z "$key" ]; then
                for dk in "${DSR_ISO:r}".dkey "${DSR_ISO:r}".key; do [ -f "$dk" ] && { key=$dk; break; }; done
            fi
            [ -f "$key" ] && key=$(xxd -p -c 32 "$key" | head -n 1)
            [[ "$key" =~ '^[0-9A-Fa-f]{32}$' ]] ||
                fail "need the disc key: DSR_KEY=<32 hex digits> or a .dkey next to the image (Redump's \"Disc Key\" for your disc)"
            st=$("$VPY" tools/iso_extract.py "$DSR_ISO" status --key "$key") || true
            [ "$st" = key-ok ] || fail "the disc key does not decrypt this image (is the .dkey for this exact disc?)"
            keyarg=(--key "$key") ;;
        *) fail "$DSR_ISO is not a PS3 game disc image (Dark Souls, BLUS-30782)" ;;
        esac
        free=$(( $(df -k "$ROOT" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
        (( free >= 8 )) || fail "need about 8 GB free for game/ ($free GB free)"
        rm -rf "$ROOT/game"
        "$VPY" -u tools/iso_extract.py "$DSR_ISO" get game "${keyarg[@]}" --all || fail "extraction failed"
        # the disc's firmware update too (the firmware step reads it; --all leaves PS3_UPDATE out), so nothing
        # after this step needs the disc image again
        "$VPY" tools/iso_extract.py "$DSR_ISO" get game "${keyarg[@]}" /PS3_UPDATE/PS3UPDAT.PUP >/dev/null ||
            fail "could not copy the disc's PS3_UPDATE/PS3UPDAT.PUP"
        "$VPY" -u tools/udf_rename.py "$DSR_ISO" game || fail "renaming to the disc's real file names failed"
        [ -f "$USRDIR/EBOOT.BIN" ] || fail "no EBOOT.BIN after extraction: is this Dark Souls (BLUS-30782)?"
        touch "$ROOT/game/.extracted" ;;
    firmware)
        say "firmware (dev_flash/ from the disc's PS3 update)"
        need_venv
        FLASH=${DSR_DEV_FLASH:-$ROOT/dev_flash}
        if [ -f "$FLASH/sys/external/flashMP3.pic" ] && [ -f "$FLASH/sys/external/flashATRAC.pic" ]; then
            print -r -- "  already there (${FLASH:t}/)"; continue
        fi
        if [ -f "$ROOT/game/PS3_UPDATE/PS3UPDAT.PUP" ]; then src=(--pup "$ROOT/game/PS3_UPDATE/PS3UPDAT.PUP")
        elif [ -n "$DSR_ISO" ] && [ -f "$DSR_ISO" ]; then src=(--iso "$DSR_ISO")
        else fail "the disc's firmware update is needed once more: choose your disc image again"; fi
        mkdir -p "${KEYS:h}"
        if [ -e "$FLASH" ]; then
            # a dev_flash/ without the codecs: add sys/external, keep everything else in it
            rm -rf "$ROOT/dev_flash.fw" "$ROOT/dev_flash.fw.partial"
            "$VPY" tools/install_firmware.py "${src[@]}" -o "$ROOT/dev_flash.fw" --keys "$KEYS" --only sys/external >/dev/null ||
                fail "could not install the firmware from the disc's update"
            mkdir -p "$FLASH/sys/external"; cp -n "$ROOT"/dev_flash.fw/sys/external/* "$FLASH/sys/external/"
            rm -rf "$ROOT/dev_flash.fw"
        else
            rm -rf "$FLASH.partial"
            "$VPY" tools/install_firmware.py "${src[@]}" -o "$FLASH" --keys "$KEYS" >/dev/null ||
                fail "could not install the firmware from the disc's update"
        fi
        chmod 600 "$KEYS" 2>/dev/null || true
        print -r -- "  ${FLASH:t}/ ok" ;;
    decrypt)
        say "decrypt (EBOOT.BIN -> EBOOT.elf)"
        need_venv
        if [ ! -f "$ELF" ]; then
            [ -f "$KEYS" ] || { mkdir -p "${KEYS:h}"; "$VPY" tools/fetch_keys.py --out "$KEYS" >/dev/null ||
                fail "could not fetch the decryption keys (downloaded once from RPCS3's public source)"; }
            chmod 600 "$KEYS" 2>/dev/null || true
            "$VPY" tools/decrypt_self.py "$USRDIR/EBOOT.BIN" -o "$ELF.partial" --keys "$KEYS" ||
                { rm -f "$ELF.partial"; fail "could not decrypt EBOOT.BIN"; }
            mv "$ELF.partial" "$ELF"
        fi
        sum=$(shasum -a 256 "$ELF" | cut -d' ' -f1)
        if [ "$sum" != "$EBOOT_ELF_SHA256" ]; then
            [ -n "$DSR_ANY_EBOOT" ] && print -r -- "  WARNING: EBOOT.elf $sum is not the tested one" ||
                fail "EBOOT.elf sha256 $sum is not the tested BLUS-30782 v1.00 ELF (DSR_ANY_EBOOT=1 to go on anyway)"
        fi
        mkdir -p port; cp -f "$ELF" port/EBOOT.elf
        print -r -- "  EBOOT.elf ok" ;;
    toolkit)
        say "toolkit (ps3recomp + this port's patches)"
        stamp=$(cat patches/ps3recomp-local.patch patches/darksouls-runtime.patch | shasum -a 256 | cut -c1-16)
        if [ "$(cat deps/.toolkit 2>/dev/null)" != "$stamp" ]; then
            mkdir -p deps
            [ -d deps/ps3recomp/.git ] || git clone -q "$PS3RECOMP_URL" deps/ps3recomp || fail "git clone failed"
            git -C deps/ps3recomp fetch -q origin "$PS3RECOMP_COMMIT" 2>/dev/null || true
            git -C deps/ps3recomp checkout -q -f "$PS3RECOMP_COMMIT" || fail "commit $PS3RECOMP_COMMIT not found"
            git -C deps/ps3recomp clean -q -fd
            # A patch made on the Windows PC can carry CRLF hunks (its checkout is CRLF); the files here are LF,
            # so retry with those sections made LF (tools/patch_eol.py) when the patch does not apply as-is.
            for p in ps3recomp-local darksouls-runtime; do
                pf=$ROOT/patches/$p.patch
                if ! git -C deps/ps3recomp apply --check --whitespace=nowarn "$pf" 2>/dev/null; then
                    # only the sections whose file is LF here (some toolkit files really are CRLF)
                    "${VPY:-python3}" tools/patch_eol.py "$pf" deps/ps3recomp > deps/$p.lf.patch ||
                        fail "could not read $p.patch"
                    pf=$ROOT/deps/$p.lf.patch
                fi
                git -C deps/ps3recomp apply --whitespace=nowarn "$pf" || fail "$p.patch did not apply"
            done
            print -r -- "$stamp" > deps/.toolkit
            rm -f port/.lifted
        fi
        print -r -- "  deps/ps3recomp @ ${PS3RECOMP_COMMIT:0:8} + patches" ;;
    lift)
        say "lift (PPU + SPU code to C; a few minutes)"
        need_venv
        [ -f port/EBOOT.elf ] || fail "no port/EBOOT.elf: run the decrypt step"
        R=$ROOT/deps/ps3recomp/tools
        if [ ! -f port/.lifted ]; then
            # chained with &&: errexit does not apply inside a subshell that is followed by ||
            ( cd port &&
              "$VPY" "$R/ppu_loader.py" EBOOT.elf -o out/ >lift_loader.log 2>&1 &&
              "$VPY" "$R/gen_imports.py" EBOOT.elf -o out/imports_named.json >lift_imports.log 2>&1 &&
              "$VPY" "$R/ppu_lifter.py" EBOOT.elf --functions out/EBOOT.functions.json --hle-stubs out/EBOOT.imports.json \
                     --output recompiled/ --code-end $CODE_END --chunks 64 --jobs ${JOBS:-6} >lift.log 2>&1 &&
              "$VPY" "$R/extract_spu_images.py" EBOOT.elf --output spu/images >lift_spu_extract.log 2>&1 &&
              "$VPY" "$R/build_spu_workloads.py" --images spu/images --lifted spu --out spu/spu_workloads.c --constructor >lift_spu.log 2>&1
            ) || fail "the lift failed (port/lift*.log)"
            touch port/.lifted
        fi
        # SPURS job binaries kept in the EBOOT (Edge Geometry), lifted and registered by fingerprint;
        # then the dispatcher's job queue push/sync are pointed at the runtime (docs/NOTES.md)
        "$VPY" tools/extract_spurs_jobs.py port/EBOOT.elf port/spu_miss || fail "extract_spurs_jobs.py failed"
        "$VPY" tools/lift_spurs_jobs.py deps/ps3recomp port/spu_miss port/spu >port/lift_jobs.log 2>&1 ||
            fail "lift_spurs_jobs.py failed (port/lift_jobs.log)"
        "$VPY" tools/patch_lifted_jq.py port/spu || fail "patch_lifted_jq.py failed"
        # the Edge Geometry job's loops as C loops with the SPU registers in locals (docs/NOTES.md)
        for job in port/spu/job_*/spu_recomp.c(N); do
            "$VPY" tools/patch_lifted_regions.py "$job" >/dev/null || fail "patch_lifted_regions.py failed ($job)"
        done
        # zero-product float forms at Edge's hot fix-up sites (tools/patch_lifted_zp.py)
        for job in port/spu/job_F78892CDA94E44F0/spu_recomp.c(N); do
            "$VPY" tools/patch_lifted_zp.py "$job" || fail "patch_lifted_zp.py failed ($job)"
            # Edge skinning's hot loops in small functions of their own (exact: the statements move verbatim)
            "$VPY" tools/patch_lifted_outline.py "$job" || fail "patch_lifted_outline.py failed ($job)"
        done
        # frame pacing hooks for DSR_60FPS (the original 30 fps code runs without it)
        "$VPY" tools/patch_lifted_fps.py port/recompiled || fail "patch_lifted_fps.py failed"
        # the game's setjmp / longjmp that really jump (Lua errors after the first bonfire rest; docs/NOTES.md)
        "$VPY" tools/patch_lifted_sjlj.py port/recompiled || fail "patch_lifted_sjlj.py failed"
        # the HighGraphics task queue looks again after a blocking wait (a race that corrupted it; docs/WINDOWS.md)
        "$VPY" tools/patch_lifted_hgq.py port/recompiled || fail "patch_lifted_hgq.py failed"
        # the game's menu mask to the runtime: the mouse confirms / goes back in menus (tools/patch_lifted_menumask.py)
        "$VPY" tools/patch_lifted_menumask.py port/recompiled || fail "patch_lifted_menumask.py failed"
        # menu items under the mouse arrow get selected (project/ds_point.cpp; tools/patch_lifted_point.py)
        "$VPY" tools/patch_lifted_point.py port/recompiled || fail "patch_lifted_point.py failed"
        # the hitch recorder's step hook (project/ds_perf.cpp; a no-op off Windows for now)
        "$VPY" tools/patch_lifted_perf.py port/recompiled || fail "patch_lifted_perf.py failed"
        # FMOD's DSP plugins + the dev_flash MP3/ATRAC codecs, lifted position-independent from their ELFs (they run
        # wherever FMOD loads them); LS dumps from DSR_DIAG=1 runs (logs/lsdump) only add callback entries
        mkdir -p logs/lsdump
        extra=()
        for pic in "${DSR_DEV_FLASH:-$ROOT/dev_flash}"/sys/external/flash{MP3,ATRAC}.pic; do [ -f "$pic" ] && extra+=("$pic"); done
        "$VPY" tools/lift_ls_overlays.py deps/ps3recomp logs/lsdump port/spu/images port/spu ${extra:+--extra} "${extra[@]}" |
            tail -n 2 || fail "lift_ls_overlays.py failed"
        # SPU decrementer delay loops wait once, as long as on a PS3 (after the overlays: two are in FMOD plugins)
        "$VPY" tools/patch_lifted_decloop.py port/spu || fail "patch_lifted_decloop.py failed"
        print -r -- "  $(grep -o '[0-9]* functions lifted' port/lift.log | tail -n 1)" ;;
    build)
        say "build (cmake + ninja -> port/build_mac)"
        need_venv
        [ -f port/.lifted ] || fail "nothing lifted yet: run the lift step"
        mkdir -p hdd0 hdd1 logs
        # DS_AVX2=OFF: on arm64 the SPU/VMX helpers take their exact scalar paths
        # every lifted PPU unit at -O2 (the target-wide -O1 is for build time; -O2 is ~9% less PPU time, same results)
        o2=(port/recompiled/ppu_recomp_[0-9]*.cpp(N:t:r)); o2=(${o2#ppu_recomp_})
        # tools/lift_opt.py's copy of the lifted PPU code (port/lift_opt; written at configure). Passed every time:
        # CMake keeps the last value.
        lift_opt=ON; [ "${DSR_LIFT_OPT:-1}" = 0 ] && lift_opt=OFF
        cmake -S project -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Fast -DDS_BOOT_HARNESS=ON -DDS_AVX2=OFF \
              -DDS_PPU_O2_UNITS="${(j:;:)o2}" \
              -DDS_LIFT_OPT=$lift_opt -DDS_LIFT_OPT_PASSES="${DSR_LIFT_OPT_PASSES:-}" \
              -DPS3RECOMP_FFMPEG_RUNTIME=ON \
              -DPS3RECOMP_DIR="$ROOT/deps/ps3recomp" -DRECOMP_DIR="$ROOT/port/recompiled" \
              -DSPU_DIR="$ROOT/port/spu" -DPython3_EXECUTABLE="$VPY" || fail "cmake could not configure the build"
        jobs=(); [ -n "$JOBS" ] && [ "$JOBS" != 0 ] && jobs=(-j "$JOBS")
        ninja -C "$BUILD" "${jobs[@]}" || fail "the build failed (see above)"
        [ -x "$BUILD/DarkSoulsRecomp" ] && [ -x "$BUILD/DarkSoulsRecomp_window" ] ||
            fail "the build ended without DarkSoulsRecomp and DarkSoulsRecomp_window"
        print -r -- "  built: $BUILD/DarkSoulsRecomp  (play: mac/play.sh)" ;;
    esac
done
say "done"
