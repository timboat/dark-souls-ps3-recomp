#!/usr/bin/env bash
# Developer test run of port/build/DarkSoulsRecomp.exe (boot harness build).
# usage: tools/run_dev.sh [seconds=60] [extra VAR=value ...]
# Logs: logs/run_out.txt, logs/run_err.txt. SPU images/jobs the build has no lift for are dumped to port/spu_miss.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECS="${1:-60}"; shift || true
EXE="${DSR_EXE:-$ROOT/port/build/DarkSoulsRecomp.exe}"   # DSR_EXE: another build of the exe (a variant kept aside)
[ -f "$EXE" ] || { echo "not built: $EXE"; exit 2; }
mkdir -p "$ROOT/logs" "$ROOT/hdd0" "$ROOT/hdd1" "$ROOT/port/spu_miss"
W() { cygpath -w "$1"; }
export PS3_TITLE="Unhollowed - Dark Souls native port (dev)"
export PS3_HDD0_ROOT="$(W "$ROOT/hdd0")"
export PS3_HDD1_ROOT="$(W "$ROOT/hdd1")"
export RSX_LIVE_DRAW=1
export GCM_NO_TITLE_RECYCLE=1
export PS3_NP_STRICT_OFFLINE=1
export SPU_INTERP_UNLIFTED=1
export SPU_DUMP_MISS="$(W "$ROOT/port/spu_miss")"
export PS3_PRIO_START=1
export LD_GPU_WARM=2            # REQUIRED on this PC: fills GPU idle gaps; without it the 4090 power steps trip the PSU (DS fix 203/207)
export LD_GPU_TS=1              # once-a-second "[live-draw] gpu busy idle maxidle gaps>2ms submits chunks warm_ms" line (guard below)
export SPURS_JC_EVENTS=0          # chain-done events went to every attached queue (StreamManager's too); DS does the same
# Firmware files the game loads (FMOD's MP3 codec: /dev_flash/sys/external/flashMP3.pic). Local dev tree only.
if [ -z "${PS3_DEV_FLASH:-}" ] && [ -d "$ROOT/../deps/rpcs3/dev_flash" ]; then
  export PS3_DEV_FLASH="$(W "$(cd "$ROOT/../deps/rpcs3/dev_flash" && pwd)")"
fi
# The Mac's settings (mac/play.sh), the same on Windows: 60 fps with 6 Edge workers (DSR_60FPS=0: 30 fps, 2),
# the dispatcher sleeps while idle, SPU float in round toward zero (spu_x86_rz.h), the OSK name.
export DSR_60FPS="${DSR_60FPS:-1}"
[ "$DSR_60FPS" = 0 ] && EDGE_DEFAULT=2 || EDGE_DEFAULT=6
export DSR_EDGE_WORKERS="${DSR_EDGE_WORKERS:-$EDGE_DEFAULT}" GCM_PARK_GRACE_MS="${GCM_PARK_GRACE_MS:-500}"
export SPU_DISPQ_WAIT="${SPU_DISPQ_WAIT:-1}" SPU_FLOAT_RZ="${SPU_FLOAT_RZ:-1}"
export OSK_TEXT="${OSK_TEXT:-${DSR_NAME:-Chosen}}" PAD_KEYMAP="${PAD_KEYMAP:-souls}"
export PAD_MENU_GATE="${PAD_MENU_GATE:-0x7FFFF77F}"   # Dark Souls' menu gate (tools/patch_lifted_menumask.py)
for kv in "$@"; do export "$kv"; done
cd "$ROOT"
"$EXE" "$(W "$ROOT/game/PS3_GAME/USRDIR/EBOOT.elf")" > logs/run_out.txt 2> logs/run_err.txt &
PID=$!
kill_run() { taskkill //F //IM DarkSoulsRecomp.exe > /dev/null 2>&1; echo "$1"; exit 3; }
# Power guard: the PC hard-shuts on GPU burst/idle cycling (2 cuts on 2026-11-15). Within 4 s the first gpu line
# must show the warmer filling the GPU (warm ms >= 500 of the second); otherwise stop before it can trip the PSU.
# With LD_PRESENT_LOG (the hitch recorder) the gpu lines go to that file as "# <us> gpu ...": read them there.
gpu_lines() {
  if [ -n "${LD_PRESENT_LOG:-}" ]; then
    # (its first line can be written before the warmer's first full second: judge from the second line)
    # (the file is flushed once a second, so its last line can be cut off: only complete 7-number lines count)
    sed '$d' "$(cygpath -u "$LD_PRESENT_LOG")" 2>/dev/null | grep -a -E '^# [0-9]+ gpu [0-9]' | awk 'NF == 10' | tail -n +2 | sed -E 's/^# [0-9]+ gpu /[live-draw] gpu /'
  else
    grep -a -E '^\[live-draw\] gpu [0-9]' logs/run_err.txt 2>/dev/null
  fi
}
GUARD_OK=0
GUARD_TICKS=40; [ -n "${LD_PRESENT_LOG:-}" ] && GUARD_TICKS=60   # the second line: a second later
for ((t = 0; t < GUARD_TICKS; t++)); do
  kill -0 $PID 2>/dev/null || break
  L=$(gpu_lines | head -1)
  if [ -n "$L" ]; then
    WMS=$(echo "$L" | awk '{print int($NF)}')
    [ "$WMS" -ge 500 ] || kill_run "POWER GUARD: warm only ${WMS} ms in the first second -- run stopped ($L)"
    echo "power guard OK: $L"; GUARD_OK=1; break
  fi
  sleep 0.1
done
kill -0 $PID 2>/dev/null && [ $GUARD_OK = 0 ] && kill_run "POWER GUARD: no gpu line within $((GUARD_TICKS / 10)) s -- run stopped"
for ((i = 0; i < SECS; i++)); do
  kill -0 $PID 2>/dev/null || break
  # keep watching: any later second with warm under 500 ms also stops the run
  if gpu_lines | awk '{ if (int($NF) < 500) bad=1 } END { exit !bad }'; then
    kill_run "POWER GUARD: a later second had warm < 500 ms -- run stopped"
  fi
  sleep 1
done
if kill -0 $PID 2>/dev/null; then
  taskkill //F //IM DarkSoulsRecomp.exe > /dev/null 2>&1
  echo "stopped after ${SECS}s"
else
  wait $PID; echo "exited rc=$?"
fi
