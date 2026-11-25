#!/usr/bin/env bash
# GPU-free developer run of port/build/DarkSoulsRecomp.exe: the null RSX backend (CPU software raster, GDI window),
# no D3D12 device, no live-draw engine. For the 7950X3D + 4090 PC, whose PSU trips on GPU load steps.
# usage: tools/run_null.sh [seconds=60] [extra VAR=value ...]
# Logs: logs/run_out.txt, logs/run_err.txt. Screenshots: none (the null window is plain GDI).
# Guard: twice a second the process's modules are listed; if any Direct3D / DXGI / NVIDIA user-mode driver
# DLL is loaded, the run is killed at once.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECS="${1:-60}"; shift || true
EXE_NAME=DarkSoulsRecomp.exe
EXE="$ROOT/port/build/$EXE_NAME"
[ -f "$EXE" ] || { echo "not built: $EXE"; exit 2; }
mkdir -p "$ROOT/logs" "$ROOT/hdd0" "$ROOT/hdd1" "$ROOT/port/spu_miss"
W() { cygpath -w "$1"; }
unset RSX_LIVE_DRAW LD_GPU_WARM LD_GPU_TS
export PS3_RSX_NULL=1
export PS3_TITLE="Unhollowed - Dark Souls native port (dev, null RSX)"
export PS3_HDD0_ROOT="$(W "$ROOT/hdd0")"
export PS3_HDD1_ROOT="$(W "$ROOT/hdd1")"
export GCM_NO_TITLE_RECYCLE=1
export PS3_NP_STRICT_OFFLINE=1
export SPU_INTERP_UNLIFTED=1
export SPU_DUMP_MISS="$(W "$ROOT/port/spu_miss")"
export PS3_PRIO_START=1
export SPURS_JC_EVENTS=0
# Firmware files the game loads (FMOD's MP3 codec: /dev_flash/sys/external/flashMP3.pic). Local dev tree only.
if [ -z "${PS3_DEV_FLASH:-}" ] && [ -d "$ROOT/../deps/rpcs3/dev_flash" ]; then
  export PS3_DEV_FLASH="$(W "$(cd "$ROOT/../deps/rpcs3/dev_flash" && pwd)")"
fi
for kv in "$@"; do export "$kv"; done
cd "$ROOT"
"$EXE" "$(W "$ROOT/game/PS3_GAME/USRDIR/EBOOT.elf")" > logs/run_out.txt 2> logs/run_err.txt &
PID=$!
kill_run() { taskkill //F //IM $EXE_NAME > /dev/null 2>&1; echo "$1"; exit 3; }
# d3d12.dll / dxgi.dll are static imports of the exe (loaded at start, no device); the NVIDIA user-mode
# drivers below only load when a D3D / GL / Vulkan device is created -- that is what the guard watches.
gpu_dll() { tasklist //m //fi "imagename eq $EXE_NAME" 2>/dev/null | tr ',' '\n' | grep -i -o -E 'nvwgf2um[a-z_]*\.dll|nvd3dum[a-z_]*\.dll|nvldumd[a-z_]*\.dll|nvoglv64\.dll|nvoglv32\.dll|vulkan-1\.dll|nvcuda[a-z_]*\.dll' | head -1; }
for ((i = 0; i < SECS * 2; i++)); do
  kill -0 $PID 2>/dev/null || break
  D=$(gpu_dll); [ -n "$D" ] && kill_run "GPU GUARD: $D loaded -- run stopped"
  sleep 0.5
done
if kill -0 $PID 2>/dev/null; then
  taskkill //F //IM $EXE_NAME > /dev/null 2>&1
  echo "stopped after ${SECS}s"
else
  wait $PID; echo "exited rc=$?"
fi
