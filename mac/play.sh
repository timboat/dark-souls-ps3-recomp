#!/bin/sh
# Unhollowed: run Dark Souls (BLUS-30782, ps3recomp) natively on macOS: the arm64 build in port/build_mac, drawn by the
# toolkit's Metal backend inside DarkSoulsRecomp_window (it owns the window; the game renders into shared
# IOSurfaces). Build it first with mac/setup.sh.
#
# Input: a controller through SDL, and keyboard + mouse (mac/input.toml; PS3_INPUT_MAP picks another file).
#
# Settings (environment):
#   DSR_SIZE=<w>x<h>    window size (default 1280x720)
#   DSR_RES_SCALE=1|1.25|1.5|2|3|4
#                       internal resolution: the game's 1280x720 render targets drawn at this scale (1.5 = 1920x1080,
#                       2 = 2560x1440, 3 = 3840x2160) before the picture is scaled to the window. Default 1 (the
#                       original). Exported to the runtime as LD_RES_SCALE; costs GPU time
#   PS3_WINDOW_MODE=windowed|fullscreen|borderless
#                       how the window opens (DarkSoulsRecomp_window's own setting; Cmd+F toggles fullscreen)
#   DSR_NAME=<name>     the character name the on-screen keyboard answers (default Chosen)
#   PS3_VERBOSE=1       the runtime's detailed log in last_run_err.txt (slower; default 0)
#   PS3_INPUT_MODE=both|controller|keyboard   what drives the game (default both)
#   DSR_DEV_FLASH=<dir> a PS3 dev_flash tree for firmware files the game loads (FMOD's MP3 codec:
#                       sys/external/flashMP3.pic). Default: dev_flash/ in this folder if it exists.
#                       Without it the game still runs; its FMOD BGM thread hits a null call
#   DSR_MOVIES=0|1      movies through FFmpeg (default on when Homebrew's libavcodec is found)
#   DSR_DIAG=1          bring-up diagnostics: SPU_DUMP_UNLIFTED=logs/lsdump (dumps for tools/lift_ls_overlays.py),
#                       SPU_INTERP_COUNT=1, AUDIO_RATE=1 (silent-block %, underruns, every 5 s)
#   DSR_60FPS=0|1       frame rate: 1 (default) = 60 fps (the frame-rate unlock, 6 Edge workers; holds 60 through
#                       the Undead Asylum on an M2 Pro), 0 = the game's own 30 fps cap (2 workers, lighter on the CPU)
#   DSR_UNCAPPED=1      test mode: no 60 fps cap (the engine's own no-vsync mode). Not the console's behaviour:
#                       game code with fixed 1/30 or 1/60 steps may run fast above 60 (docs/NOTES.md)
#   DSR_SECONDS=<n>     stop the game after n seconds (test runs)
#   DSR_LOG_DIR=<dir>   where last_run_out.txt / last_run_err.txt go (default logs/)
#   anything else the runtime reads (PAD_SCRIPT, PS3_AUDIO_STEREO, SPU_LSOVL, ...) passes straight through
set -e
D=$(cd "$(dirname "$0")/.." && pwd)
cd "$D"
die() { echo "error: $*" >&2; exit 1; }

BUILD="$D/port/build_mac"
BIN="$BUILD/DarkSoulsRecomp"
WIN="$BUILD/DarkSoulsRecomp_window"
[ -x "$BIN" ] && [ -x "$WIN" ] || die "not built yet ($BUILD): run mac/setup.sh"
EBOOT="$D/game/PS3_GAME/USRDIR/EBOOT.elf"
[ -f "$EBOOT" ] || die "no game/PS3_GAME/USRDIR/EBOOT.elf: run mac/setup.sh"
SIZE=${DSR_SIZE:-1280x720}
case "$SIZE" in *[0-9]x[0-9]*) ;; *) die "DSR_SIZE=$SIZE: use <width>x<height>, e.g. 1920x1080" ;; esac
RES_SCALE=${DSR_RES_SCALE:-${LD_RES_SCALE:-1}}
case "$RES_SCALE" in 1|1.0|1.25|1.5|2|2.0|3|3.0|4|4.0) ;; *) die "DSR_RES_SCALE=$RES_SCALE: use 1, 1.25, 1.5, 2, 3 or 4" ;; esac
export LD_RES_SCALE="$RES_SCALE"

LOGS=${DSR_LOG_DIR:-$D/logs}
export PS3_TITLE="Unhollowed - Dark Souls native port"
export PS3_HDD0_ROOT="${PS3_HDD0_ROOT:-$D/hdd0}" PS3_HDD1_ROOT="${PS3_HDD1_ROOT:-$D/hdd1}"
# The game copies disc files into its HDD1 cache and trusts them next time: a killed run can leave them
# truncated. Start each run without it (Demon's Souls does the same).
rm -rf "${PS3_HDD1_ROOT:?}/cache"
FLASH=${DSR_DEV_FLASH:-$D/dev_flash}
if [ -d "$FLASH" ]; then export PS3_DEV_FLASH="$FLASH"
else mkdir -p "$D/no_flash"; export PS3_DEV_FLASH="$D/no_flash"
     echo "No dev_flash/ (firmware files): FMOD's MP3 codec is missing, music may not play. See docs/MACOS.md."; fi
mkdir -p "$PS3_HDD0_ROOT" "$PS3_HDD1_ROOT" "$LOGS"

export GCM_NO_TITLE_RECYCLE=1 PS3_NP_STRICT_OFFLINE=1 SPU_INTERP_UNLIFTED=1 SPURS_JC_EVENTS=0 PS3_PRIO_START=1
# Edge Geometry jobs run on worker threads (DSR_EDGE_WORKERS, default 6 at 60 fps -- SPU numbers 0-5 --, 2 at 30; 0 = inline): a
# command-buffer hole the GPU reaches before its job is done is waited for instead of skipped. 60 fps needs more of them.
export DSR_60FPS="${DSR_60FPS:-1}"   # 60 fps by default; DSR_60FPS=0 = the game's own 30 fps cap
if [ "$DSR_60FPS" != 0 ]; then EDGE_DEFAULT=6; else EDGE_DEFAULT=2; fi
# DSR_UNCAPPED=1 (test mode, needs DSR_60FPS): no vsync cap -- the game's own no-vsync display mode -- and the
# window shows frames as they come (no hold to 2 refreshes)
if [ "${DSR_UNCAPPED:-0}" != 0 ] && [ "$DSR_60FPS" != 0 ]; then export HOST_WINDOW_PACE_KS="${HOST_WINDOW_PACE_KS-}"; fi
export DSR_EDGE_WORKERS="${DSR_EDGE_WORKERS:-$EDGE_DEFAULT}" GCM_PARK_GRACE_MS="${GCM_PARK_GRACE_MS:-500}"
export SPU_DISPQ_WAIT="${SPU_DISPQ_WAIT:-1}" PS3RECOMP_JOIN_WAIT_MS="${PS3RECOMP_JOIN_WAIT_MS:-0}"
# SPU single-precision math with the host FPU in the SPU's own mode (round toward zero, flush to zero): one native
# op per SPU fa/fm/fma instead of an exact emulation sequence -- Edge jobs a third faster. Exact by design
# (runtime/spu/spu_helpers.h, SPU_FLOAT_RZ); SPU_FLOAT_RZ=0 for the emulated form.
export SPU_FLOAT_RZ="${SPU_FLOAT_RZ:-1}"
export PS3_INPUT_MAP="${PS3_INPUT_MAP:-$D/mac/input.toml}" PAD_KEYMAP="${PAD_KEYMAP:-souls}"
export PAD_MENU_GATE="${PAD_MENU_GATE:-0x7FFFF77F}"   # Dark Souls' menu gate (tools/patch_lifted_menumask.py)
export PS3RECOMP_MSL_CACHE="${PS3RECOMP_MSL_CACHE:-$D/cache/msl}"
# The name the on-screen keyboard answers at character creation (there is no OSK window yet)
export OSK_TEXT="${OSK_TEXT:-${DSR_NAME:-Chosen}}"
mkdir -p "$PS3RECOMP_MSL_CACHE"
export PS3_VERBOSE="${PS3_VERBOSE:-0}"

if [ -z "${PS3RECOMP_FFMPEG_AVCODEC:-}" ]; then
  for P in /opt/homebrew/lib /usr/local/lib; do
    C=$(ls "$P"/libavcodec.[0-9]*.dylib 2>/dev/null | grep -E 'libavcodec\.[0-9]+\.dylib$' | head -n 1)
    U=$(ls "$P"/libavutil.[0-9]*.dylib 2>/dev/null | grep -E 'libavutil\.[0-9]+\.dylib$' | head -n 1)
    if [ -n "$C" ] && [ -n "$U" ]; then export PS3RECOMP_FFMPEG_AVCODEC="$C" PS3RECOMP_FFMPEG_AVUTIL="$U"; break; fi
  done
fi
MOVIES=${DSR_MOVIES:-}
[ -z "$MOVIES" ] && { [ -n "${PS3RECOMP_FFMPEG_AVCODEC:-}" ] && MOVIES=1 || MOVIES=0; }
if [ "$MOVIES" = 1 ]; then unset PS3_NO_SAIL; else export PS3_NO_SAIL=1; echo "Movies off (no FFmpeg: brew install ffmpeg)."; fi

if [ "${DSR_DIAG:-0}" = 1 ]; then
  mkdir -p "$D/logs/lsdump"
  export SPU_DUMP_UNLIFTED="$D/logs/lsdump" SPU_INTERP_COUNT=1 AUDIO_RATE=1
fi

for f in out err; do [ -f "$LOGS/last_run_$f.txt" ] && mv -f "$LOGS/last_run_$f.txt" "$LOGS/last_run_${f}_prev.txt"; done
echo "Dark Souls: game log in $LOGS/last_run_err.txt"
set +e
"$WIN" --title "$PS3_TITLE" --size "$SIZE" -- "$BIN" "$EBOOT" > "$LOGS/last_run_out.txt" 2> "$LOGS/last_run_err.txt" &
PID=$!
if [ -n "${DSR_SECONDS:-}" ]; then
  ( sleep "$DSR_SECONDS"; kill "$PID" 2>/dev/null ) &
fi
wait "$PID"; CODE=$?
[ $CODE -eq 0 ] || echo "Dark Souls exited with code $CODE. Logs: $LOGS/last_run_*.txt"
if [ "${DSR_DIAG:-0}" = 1 ]; then
  grep -a -h "audio-rate\|unlifted-code entries\|dumped LS" "$LOGS/last_run_err.txt" | tail -n 6
  ls "$D"/logs/lsdump/*.bin >/dev/null 2>&1 && echo "LS dumps in logs/lsdump: run mac/setup.sh lift build to lift them."
fi
exit $CODE
