# Unhollowed on Windows — plan (2026-11-25)

Goal: the Windows build at parity with the Mac (plays into the Undead Asylum, 60 fps, continuous audio, saves),
then packaged like Demon's Souls (SETUP from the disc image, PLAY, launcher). The repo stays private until the
macOS, Linux and Windows versions are all ready.

## Where Windows stands

- Last Windows build: 2026-11-22, before the Mac work. It booted to the title screen, the offline-mode box and
  Brightness with the D3D12 live-draw renderer (frame dumps in NOTES), audio choppy.
- Since then (all on the Mac, 2026-11-23..25): the Edge Geometry job queue (character creation, the Asylum),
  Havok's taskset event flags (the load stall), FMOD plugins lifted at their LS address + dev_flash (audio),
  the 60 fps unlock, Edge worker threads, the ghost-character fix, NV3089 scene copies on the GPU, NEON fast paths.
- Shared by Windows as-is: everything in `patches/darksouls-runtime.patch` outside the Metal backend and the
  arm64-only helpers, and every post-lift tool (`tools/extract_spurs_jobs.py`, `lift_spurs_jobs.py`,
  `patch_lifted_jq.py`, `patch_lifted_regions.py`, `patch_lifted_zp.py`, `patch_lifted_fps.py`,
  `lift_ls_overlays.py`). None of that has been compiled with clang-cl yet.

## Renderer

Windows keeps Demon's Souls' **D3D12 live-draw engine** (`RSX_LIVE_DRAW=1`, libs/video/rsx_live_draw.c): it is
the mature path (Demon's Souls' frame pacing, async shaders, texture heaps, res scale, the GPU keep-warm), and it
already drew Dark Souls' boot and menus correctly here. The Mac fixes that live in the shared draw engine
(`rsx_draw_engine.c` + Metal backend) do not reach it, so each is re-checked on Windows instead of ported blind:

| Mac fix | Windows |
|---|---|
| NV3089 scene copy on the GPU (`color_surface_copy`, Metal only) | live draw has its own GPU blit path (`rsx_live_draw_blit`); check the Asylum picture + frame time |
| Ghost character (narrow views of a render target) | check character creation / the Asylum for the ghost |
| Edge Geometry holes, job queue, park grace | shared (cellGcmSys / cellSpursJq): should just work |

Linux decides later between the native Vulkan backend (shares the draw engine with the Mac, needs
`color_surface_copy`) and the Windows build under Proton (Demon's Souls' AppImage kit).

## Steps

1. **Build recipe.** One script for the lift + post-lift sequence, used by Windows and the Mac alike
   (`tools/lift_all.py`: lift, SPURS job extract + lift, the four lifted-code patches, LS overlays), so the two
   cannot drift; `mac/setup.sh` calls it too. A Windows `BUILD.bat` (VS 2022 + LLVM clang-cl, CMake, Ninja;
   capped jobs) runs it and the build. Later: a one-click `SETUP.bat` from the disc image like Demon's Souls.
2. **First clang-cl compile** of the Mac-era runtime. Expect fixes: arm64/NEON code outside its guards,
   POSIX-only calls, C extensions clang-cl rejects. Goal: `DarkSoulsRecomp.exe` links.
3. **Boot test** (scripted PAD_CMD_FILE path from NOTES): title -> offline -> NEW GAME -> character creation ->
   opening movie -> the Asylum; saves (LOAD GAME). Check the picture against the Mac (ghost, scene copy, Edge holes).
4. **Speed.** Measure 30 and 60 fps (`DSR_60FPS`) in the Asylum and the courtyard. Port the SPU float mode to x86
   (`SPU_FLOAT_RZ`: MXCSR round-toward-zero + FTZ/DAZ, the Mac's biggest Edge speed-up; check exactness with the
   same tests); tune Edge workers for 16 cores; check the AVX2 SPU build (`DS_AVX2`).
5. **Audio.** `AUDIO_RATE=1` + `SPU_INTERP_COUNT=1` on a run with dev_flash and the overlay DB; lift any new
   plugin addresses.
6. **Packaging.** PLAY.bat / launcher, controls (XInput, keyboard + mouse), SETUP.bat with the portable
   toolchain (Demon's Souls fix 82), README.

## Power on the 7950X3D + 4090 PC

That PC cut out four times on 2026-11-22, once on a GPU-free Dark Souls launch (NOTES "Power"). Game runs go to
the 3070 PC (or a run here only when the user asks, with `LD_GPU_WARM=2`); builds here only with capped jobs
(`build.bat -j8`), and not right before a launch.

## Progress (2026-11-25, 7950X3D + RTX 4090, guarded runs: LD_GPU_WARM=2 + power guard, no cut)

- **Builds with clang-cl.** The Mac-era runtime needed four portability fixes (pthread / clock_gettime ->
  Win32 wrappers in cellSpursJq.c, spurs_taskset.c, spu_channels.c, spurs_job.c) and one `far` macro clash.
  `tools/lift_all.py` runs the whole lift (89 s at 8 workers); `tools/regen_runtime_patch.sh` rebuilds the patch.
- **x86 SPU_FLOAT_RZ** (`runtime/spu/spu_x86_rz.h`): MXCSR RZ + FTZ + DAZ and lean SSE/FMA3 float forms, the
  counterpart of the Mac's FPCR mode. tests/test_spu_float_rz_x86.c: 1M random vectors bit-identical to the
  exact forms, all 20 other float helpers identical in both modes; ~2.4x the exact path on an fm/fma mix.
  On by default in tools/run_dev.sh (SPU_FLOAT_RZ=0 = exact forms).
- **Runs** (scripted path `logs/path_asylum.txt`, the Mac's PAD_CMD_FILE route): logos, title, offline,
  NEW GAME, Brightness, Options, character creation with the 3D character (Edge Geometry), face / hair, "OK to
  start", the opening movie, the loading screen. **60.0 fps** throughout, audio 0% silent blocks (the FMOD
  overlays + dev_flash), no SPU code interpreted except two FMOD plugin entries (0x20F20, 0x19558: dump + lift).
- **Blocker: the Asylum's first load never finishes on Windows** (the Mac gets through). Same with
  SPU_FLOAT_RZ=0, so not the x86 float mode. `DSR_HANGDUMP=2` (new: dump when the renderer stops presenting)
  shows: presented 9708, flip requests 9728, `gcm put == get == walker` (io 0x364D50): the RSX walker is idle,
  it has run everything it was given -- the SPU command dispatcher (spu_0001, the Dantelion GCM ring task that
  writes PUT) stopped advancing PUT. The Edge job queue is empty (outstanding 0), every recent hole was filled,
  no cut-short jobs. Next: dump the dispatcher's SPU state at the stall (what it waits on), and compare the
  RSX-side work the D3D12 live-draw engine does differently from the Mac's draw engine during this load
  (NV3089 copies into main memory, reports / labels the dispatcher or HighGraphics polls).
