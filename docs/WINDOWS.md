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
- **Fixed: the Asylum's first load "never finished".** It was not a game hang. With `DSR_HANGDUMP_TRACE=1`
  (`[frames] req/presented/labelFF/get/put` each second) the game kept running: flips at 60/s, the walker
  caught up (get == put), label 0xFF followed the flip requests. Only live-draw stopped presenting. The D3D12
  debug layer showed why: `ld_blit_gpu` (the NV3089 GPU blit, first used for the Asylum's scene copy)
  multiplied coordinates by the surface's `sq`, which is the resolution scale in *quarters* (4 = 1x). The
  CopyTextureRegion box was 4x too big (4096x2880 for a 1024x720 copy), the command list's Close failed with
  E_INVALIDARG, and the renderer switched itself off (`g.ready = 0`) with no message. Now it uses `ld_sd()` and
  clamps to both surfaces, and a failed kick Close logs `[d3d-fail]` + DRED. Run 30: past the load into the
  Asylum cell with the HUD, **60.0 fps**, no hang dumps.
- New diagnostics kept: `DSR_HANGDUMP=2` (dump when presents stop), `DSR_HANGDUMP_TRACE=1`, the
  AddressToOffset ring in the GCM hang dump, a label-0xFF tripwire, `DS_LINK_MAP` (port/build/DarkSoulsRecomp.map).
- **FMOD plugins lifted position-independent.** The two leftover entries were the dev_flash MP3 decoder
  (flashMP3.pic, 0x20F20) and spu_0012 (0x19558). Lifting them at their address only moved the miss: the next
  run another plugin sat in that LS region (0x19710/0x197D0, ~540 interpreted entries/s), because FMOD loads
  plugins from an LS heap (the same plugin was seen at two bases). Their .text is position-independent (a
  dump's copy is byte-identical to the ELF), so `spu_lifter --pic` now lifts each plugin once at its ELF
  address with every pc-derived LS address as `SPU_PIC(a)` = a + `ctx->pic_delta`, and
  `spu_lsovl_register_pic` finds the bytes around a miss and sets the delta. All 21 (19 DSPs + MP3 + ATRAC)
  are lifted from the ELFs, no dumps needed. Run 33: **0 interpreted SPU entries**, audio 0% silent, 60 fps.
- **Playable: `PLAY.bat`** (2026-11-26). The player launch from tools/run_dev.sh's settings: D3D12 live draw,
  60 fps (DSR_60FPS=0: 30), 6 Edge workers, SPU_FLOAT_RZ, the souls keyboard + mouse layout and XInput,
  LD_GPU_WARM=2 on by default (DSR_GPU_WARM=0 off), HDD1 cache cleared each run, dev_flash from dev_flash\ or
  ..\deps\rpcs3\dev_flash, saves in `saves\` (PS3_GAMEDATA_ROOT; test runs keep using gamedata\, so moving it
  aside never touches real saves), refuses a second copy. Verified with guarded runs: CONTINUE from the title
  loads the save ("Data List": the character, level, Northern Undead Asylum) back into the cell; with
  OSK_TEXT unset the runtime's Windows name box asks "Enter character name" at character creation (typed
  "Ashen" via OSK_BOX_AUTO). With a save present the title shows two more boxes first ("Last time, the game
  may have been closed...", the PSN notice): logs/path_continue.txt presses through them.
- Scripted walk (logs/path_walk.txt: CONTINUE, then `L`/`R` stick holds and CROSS): out of the cell door and
  down the corridor, 60.0 fps in 46 of 48 five-second windows, nothing interpreted (run 39).
- One silent death in ~10 runs (run 37, the Asylum's first load, right after `[sem] create id=12`, as live
  draw makes the scene's render targets): no [CRASH] line, no WER event, not a window close. The repeat ran
  clean. A stack overflow dies exactly like that (the unhandled filter never runs), so boot_main now writes
  `logs\crash_<pid>.dmp` for stack overflow / heap corruption / /GS (a vectored handler, the dump from a
  fresh thread) and for every crash the filter reports; `PS3_CRASH_TEST=1` overflows a thread at startup to
  check it (dump written, 1.1 MB).
- **Fixed: crash at the first bonfire** (user play-test 2026-11-26; also every load of that save). Not a host
  crash: the game quit with exit(1) after `[null-read]` / `[null-call]` lines in `func_00E71B08` (Lua 5.0's
  luaV_execute; FromSoftware's AI scripts are Lua 5.0 bytecode, SCRIPT/m18_01_00_00.luabnd). After the rest the
  Asylum Demon's AI (223200_battle.lua, MiniGreaterDemon223200Battle_Activate) compares a nil value ->
  luaG_ordererror -> luaG_runerror -> luaD_throw -> the game's longjmp (func_001207B8). A lifted longjmp
  restores the catcher's guest registers and then *returns into the thrower*: the VM went on with r23 (L) = 0,
  hit a bogus "attempt to index" with no handler and Lua's panic path called exit(1). On a PS3 the pcall
  catches the error and the AI just skips that update. Fix: `tools/patch_lifted_sjlj.py` (run by lift_all.py
  after the fps patch) finds setjmp / longjmp by their register save/restore pattern (func_00120694 /
  func_001207B8), gives every setjmp call site (316) a host setjmp in the same frame keyed by the guest
  jmp_buf (runtime/platform/ps3_sjlj.c), and ends longjmp with a host longjmp there. The user's save now
  loads and plays; `[sjlj] guest longjmp ... back to its setjmp` shows the error being caught every AI update.
  How it was found: PS3_NULL_READ_STACK=2 (new: walks r20-r31 -> the AI function name), then temporary
  prints in luaG_typeerror (L = 0) and an r23 check after every call in the VM (func_00E536C0 returned it 0).
- **Fixed: no character shadows** (user report from Firelink, 2026-11-26). Dark Souls bakes the world's shadows
  into lightmaps; only characters go into a 2048x2048 **D16** shadow map (fmt 0xB2 = DEPTH16 linear, zeta at
  0xED0000) sampled with depth compare (zfunc 1). live draw only took D24 depth textures from the zeta snapshot,
  so the D16 one went to guest decode, failed and was bound WHITE (`binds[white=11.4M]` in the user's log): every
  shadow test passed. `ld_tex_is_depth()` now accepts D16 at the four D24-only sites (compare, snapshot size,
  zeta-before-colour, snapshot bind): white binds 0, depth binds up. Diagnostics added: LD_SHADOW_LOG=1 (each
  sampled format / zfunc / compare verdict / zeta match once), `[tex-white]` (each format bound white once),
  `[prim-drop]` (dropped primitive types: only 1-vertex POINTS into the 2048x720 scene, ~5k per run), and
  LD_SURF_DUMP now also writes each zeta snapshot as .pgm with min/max/near counts.
- Saves: Dark Souls keeps three rotating copies (01/101/201USER.DAT, plus 1USER/2USER); the Data List can hold
  several characters -- logs/path_roo.txt picks the second slot (a 3-poll DOWN tap; a 40-poll hold auto-repeats).
- **Fixed: fog gates opaque grey with a shifted character-shaped hole, Firelink smoke with a hard edge** (user
  screenshots). Soft effects fade against a 512x360 half-res depth (zeta 0x2B40000) the game builds from its scene
  depth read as A8R8G8B8. That depth zeta (0x2280000) is first cleared at 1280x720, then drawn and sampled at
  1024x720; the snapshot is 1280 wide with the scene in its top-left 1024, and zdepth_argb packed the WHOLE
  snapshot, so the normalized 1024x720 read squeezed the scene to 0.8x: the half-res depth held a second
  silhouette at 0.8x (LD_SURF_DUMP zeta .pgm showed it) and only 80% of the width. zdepth_argb now packs the
  sampled texture's size from the snapshot's top-left (as the RSX reads VRAM). The half-res depth is clean and
  full-width. Confirmed by the user in play (fog gates, Asylum smoke, the Fireball explosion on the Asylum Demon);
  a scripted black firebomb throw at Firelink (logs/path_bomb.txt, SQUARE) shows normal flames.
- **Fixed: Havok physics task halts** (heqi at LS 0x204D0 in spu_0007, 1-5 per two-minute run). The check is
  the SPU-side task JOIN on CellSpursTaskset2's task_exit_code[] record (taskset + 0x1980 + 16 * task, state in
  byte 15): it accepts 1 (running: register 0x10 -> 0x11, wait) or 0x12 (exited). Our host exit wrote a plain 2,
  so a worker that exited before Havok's master reached its join failed the assert (exit-record history in the
  halt dump, run 73: worker 9 exited 45 us earlier; the workers it had already registered on went 0x11 -> 0x12).
  Exit now writes 0x12. Also, closer to the real kernel: a started task's record is 1 (set in the start scan,
  i.e. in the creating SPU's thread, and at task start), the joiner flag is kept on exit, the record is written
  after the task's ready/enabled bits are cleared, and concurrently running taskset tasks get distinct
  cellSpursGetCurrentSpuId numbers 0-5 (LS 0x1C8; all were 0). Runs 75-77: 0 halts (17 in the 9 runs before);
  new-game route unchanged (60 fps, audio 0% silent). Switches: TS_RUN_STATE=0, SPU_VSPU=0; TS_EXIT_HIST=1.
- **Launcher** (2026-11-26): `UnhollowedLauncher.exe` next to PLAY.bat (project/launcher, built by build.bat and
  copied to the repo root). The Demon's Souls launcher's look (frameless, dark, Georgia, gold rules) with this port's
  settings: Resolution 1x-4x (LD_RES_SCALE 1/1.25/1.5/2/3/4; 1x = 1280x720 targets), Frame rate 60 / 30 (DSR_60FPS),
  Fullscreen (DES_FULLSCREEN), Keep the GPU warm (DSR_GPU_WARM, default on), Saves / Logs links. Saved in
  launcher.ini; starts PLAY.bat hidden with DSR_LAUNCHER=1 (no pause / choice prompts), hides while the game runs and
  reports a non-zero exit with the log path. --play = the saved settings without the window. Checked: the env it
  passes (stub PLAY.bat), 2x at Firelink (2560x1440, 60 fps, sharp), 30 fps at 1.5x (steady 30.0).
- Frame rate note: the firebomb route ends facing the Firelink ruins at ~52 fps (other views 60) -- view-dependent,
  not a regression; worth a profile later.
- Old note on the Havok physics SPU task (img 8 = spu_0007, taskset 0x606B9C00 tasks 0-4) halt-asserts at LS 0x204D0:
  the per-slot state byte in its lock line (0x606BB580 / 0x606BB600, slot = r82) is 2 or 0x11, it expects 1
  or 0x12 -- another task already took that slot, likely a task started again while running ("start task 3"
  many times). Not fatal; seen in some runs only, one with ~49 fps after the load. The halt dump now prints
  r2/r9/r17/r22/r31/r79/r82 and the GETLLAR line next to main memory.
- Next: check the Asylum picture against the Mac (ghost,
  Edge holes), measure fps further in, saves / LOAD GAME, then packaging (SETUP / PLAY).

## The Windows version: SETUP.bat + launcher (2026-12-05)

Built from the good parts of PR #2 (huanghuangdaquan-beep), reviewed and reworked:

- **`SETUP.bat` -> `win/setup.ps1`**: the eight steps of mac/setup.sh (deps, venv, game, firmware, decrypt, toolkit,
  lift, build), each skipped once done. The PR's toolchain discovery (Visual Studio via vswhere, LLVM via the
  registry, CMake / Ninja also from Visual Studio's own copy, Python without the Store stubs, conda last) and its
  line-ending-safe patch apply (tools/patch_eol.py through a byte pipe) are kept. Changed from the PR: the firmware
  step now copies PS3_UPDATE/PS3UPDAT.PUP during extraction and calls install_firmware.py with --pup/-o/--keys
  (the PR's call had the wrong arguments and looked for a PUP that --all does not extract, so music was missing);
  it runs from the repo root (lift_all.py uses relative paths); AVX2 is detected with IsProcessorFeaturePresent
  (the PR's WMI caption / .NET probe always said no on Windows PowerShell 5.1); the build goes to port\build with
  the boot harness, as build.bat and the Mac (the PR's release preset switched the harness off, never run on
  Windows); every PPU unit at -O2 like the Mac; jobs capped at min(CPUs - 2, 8); a .dkey is read as 16 raw bytes;
  an existing game\ is never wiped (it can be a link); no ACL change on the Demon's Souls key file; keys in
  %LOCALAPPDATA%\dark-souls-recomp\keys (DSR_KEYS). DSR_CONFIGURE_ONLY=1 configures the build and stops.
- **Runtime (patch)**: spu_edgecap.c (the Mac's Edge capture / replay) built for Windows (QPC clock, Sleep,
  _beginthreadex, a directory listing through win32_compat.h's new ps3_list_dir), so main compiles with clang-cl
  again; sys_fs.c retries a missed path with ISO9660 names (upper case, inner dots as '_') for a game\ extracted
  without udf_rename. Everything else in the PR's patch was line-ending churn and is not taken.
- **project/win_cpu_guard.c**: a pre-main AVX2 / FMA / SSE4.1 check in the AVX2 build (message box, exit 78), built
  without AVX2 itself; PLAY.bat and the launcher explain code 78.
- **Launcher**: SET UP instead of PLAY until the game is built (runs SETUP.bat in its own console, then refreshes),
  "Play the movies", test / diagnostic variables (PAD_CMD_FILE, LD_FRAME_DUMP, OSK_BOX_AUTO, ...) cleared from the
  game's environment, `--status` and `--print-play-env` (headless checks). It still starts the game through PLAY.bat
  (the PR's direct start forced dev_flash to <repo>\dev_flash, left the HDD1 cache's subfolders, and pointed the
  input map at a file nothing writes).
- **tools/resolve_map.py**: an address -> linker-map function, for crash reports.
- Not taken: the frame clock (new and never called, though the PR described it as a drift fix), CMakePresets.json
  and win/install.ps1 / run_dev.ps1 / run_null.ps1 (duplicates of build.bat, SETUP.bat and tools/run_*.sh), the
  regenerated patch's CRLF rewrites, the portability audit doc.
- Checked here (no game launch on this PC): lift + full build of main with these changes (clang-cl, -j8); setup's
  deps / venv / game / firmware / decrypt / toolkit in a scratch clone from the real disc image; the build step's
  configure (DSR_CONFIGURE_ONLY); the launcher on a stubbed copy (status, env, SET UP). A full SETUP.bat run to
  PLAY is for the 3070 PC.

## Speed on Windows (2026-12-05)

Measured on the 7950X3D + RTX 4090 (guarded runs), the user's character Big Lodge loaded at Firelink
(`logs/path_lodge_stand.txt`: LOAD GAME, 6th slot, stand). Facing the cliff and the far ruins the build ran at
**~39-40 fps** (the Mac holds 60 there); the other directions of a slow camera spin, 56-60.

Where the time went (`tools/win_thread_sample.py`: per-thread CPU, and a RIP sampler named from the linker
map / DLL exports):
- **rsx render ~95% busy**, over half of it vertex fetching: `rsx_vertex_fetch_many` 24%, `rsx_vertex_remap_build`
  13%, `fetch_batches_hoisted` 7.5%, `ld_vc_hash` 5%. Both functions had fast paths for arm64 only (NEON, Demon's
  Souls fix 135 / Mac fifth round); x86 ran the scalar per-component loop and the hash-table remap.
- Edge workers ~77% busy (6, the cap: each is one of the six SPU numbers Edge keeps per-SPU state for), ~100
  us/job (Mac: 63). A quarter of their time waiting for jobs.
- One "spu job" thread at 100% = FMOD's SPURS mixer polling its job counters (spu_llar_pollset): on Windows the
  idle backoff is SwitchToThread / Sleep(0), which return at once when cores are free. Costs a core, not frames,
  on 16 cores.

**Fix: the x86 fast paths** (libs/video/rsx_vertex_compact.c, SSE4.1; the runtime is built with -msse4.1). The NEON
forms lane for lane: pshufb byte swaps, pmovzx/pmovsx widening, cvtdq2ps, divps, blendvps for the 0,0,0,1 defaults;
the element list once per draw; the dense stamped-array remap (one base, ids within 2^20) instead of the hash table,
with an SSE4.1 range scan. The arm64 code is unchanged. Exact: tests/test_vertex_fetch_plan.c (fetch_many against
fetch_one, 6000 random plans, both PS3_S1_D3D modes) and a new tests/test_vertex_remap.c (20000 random lists
against a first-use-order reference), both with and without -msse4.1; planted bugs (byte swap, SNORM divisor, lane
mask, element off-by-one, remap minimum) all caught.

A/B at Big Lodge's view, same route, SPU_JOBPROF=5 on both, last 70 s: before 38.7 (run 84) / 39.7 (run 86, the
old exe again after the new one); after **46.3** (run 85), +17-20%. Without the job profiler the new build holds
~49 (run 87). After it the six Edge workers are ~100% busy and the render thread ~98% (fetch_many 12%):
the next limits are Edge's per-job cost on x86 (the Mac's NEON-only SPU helpers: shli/shlhi/rotmi/rotmhi,
frest/frsqest, constant shifts -- check their x86 forms) and the renderer's remaining per-draw work.

### Second round (2026-12-05): Edge's backoff, and the vertex cache

Same view, no profiler on (the vertex-fetch build: ~49-50 fps there).
- **Edge's backoff loop** (LS 0x6BC-0x6C0 in the Edge job): between polls of a busy resource it reads the
  decrementer 2400 times and keeps nothing. ~6 us on a PS3; here every read was a channel dispatch,
  QueryPerformanceCounter and two 64-bit divides (~40 ns), so ~100 us a backoff and ~14% of the Edge workers'
  samples in spu_rdch / RtlQueryPerformanceCounter. tools/patch_lifted_decloop.py (run by lift_all.py after the
  overlays) rewrites every such loop (6: Edge, FMOD's mixer, spu_0011/0012 and their overlays) into one wait of
  the PS3's length (runtime spu_dec_delay, DSR_DECLOOP_NS10 = 25 tenths of a ns an iteration) plus the loop's
  final register state: the counter + k in all four words, one real decrementer read, the compare.
  tools/test_patch_lifted_decloop.py checks it against the loop (4000 cases, planted bugs caught).
  DSR_DECLOOP=0 = the old reads. A/B: 50.8 vs 50.0 (runs 89 / 90) -- within noise: the workers were waiting on
  the renderer either way (Edge's resource is ring-buffer space the RSX frees). Kept: exact, and the wait no
  longer hammers QPC. Audio 0 underruns, 0% silent.
- **The converted-vertex cache** (Demon's Souls fix 48/49) is now off by default for this port (LD_VCACHE=1 turns
  it on). LD_VCACHE_STATS / LD_RSTATS at the view: 6.3k hits against 361k misses per 300 frames (1.7%), and
  ~24 MB of guest data hashed a frame (index keys 1.8 MB, source validation 22.3 MB) with the 256 MB arena full:
  Dark Souls' geometry is Edge output, rewritten every frame. Off: 50.4 -> 54.2 (run 92); a slow full spin holds
  60 in the other directions either way. Every draw then takes the fetch path the misses already took.
- With both (defaults, run 95): **54.2-55.8, median ~55.0** at the view that was ~39 at the start of the day.
  Still render-thread bound (~97%): vertex fetch + remap + index walk ~40% of it, the FIFO walk ~12%.

### Third round (2026-12-05): the index walk -- Big Lodge's view at 60

- fetch_batches_hoisted walked each indexed batch one index at a time (byte decode, restart test,
  push_compact_ref with its capacity test): ~10% of the render thread. ld_idx_push_fast (rsx_live_draw.c, SSE4.1):
  capacity reserved once per batch, then 8 u16 (or 4 u32) indices per step -- pshufb swap, widen, store the
  {vertex_id, base_index} pairs; a block holding the restart index takes the scalar steps, so its cut lands at the
  same position (a u16 index never matches a restart value above 0xFFFF, as in the scalar u32 compare). Contiguous
  batches only; the rest keep the scalar walk.
- write_topology_indices for triangle lists: the occurrence map copied (or the identity) instead of a call into
  rsx_vertex_compact.c per index (~5%).
- Checked in game with LD_FETCH_CHECK=1 (both walks on every contiguous batch, the scalar result used): title,
  load and a full spin, 17.8 M batches, 0 differ (run 96).
- Big Lodge's view, defaults: **60.0** (cap; run 97) from 55.0 (run 95). The render thread now has ~10% idle;
  fetch_many 14%, remap_build 11%, the upload memcpy 7.5%, the FIFO walk ~13% are what is left.

### Fourth round (2026-12-05): the heavy areas -- Edge Geometry on x86

Tour (guarded runs; warps from the Big Lodge save: `G 14 0 1400980` Blighttown, `G 10 1 -1` Burg, `G 14 1 -1`
Demon Ruins / Izalith start, `G 15 1 1510980` Anor Londo, `G 18 0 -1` Kiln entrance). At 0848690 Blighttown, the
Burg start and Anor Londo held 60; Izalith ~54 and the Kiln ~47. At the Kiln the six Edge workers were each 100%
busy and the render thread ~76%: the lifted Edge job (image 36) is the limit, as on the Mac.

- x86 RZ-only build (DS_SPU_RZ_ONLY, default ON with FMA; spu_x86_rz.h): the lifted SPU code is compiled with
  -DSPU_FLOAT_RZ_ONLY, as the arm64 build: each float op is only the lean round-toward-zero form (no global flag
  load + branch, no inlined exact form; the fix-up still calls the exact forms out of line), and the runtime always
  runs SPU code with MXCSR at RZ + FTZ + DAZ (SPU_FLOAT_RZ=0 is ignored with a message). Exe -7 MB.
  tests/test_spu_float_rz_x86.c passes both ways (500k vectors). Kiln 46.8 -> 50.7.
- spu_context.h: SSSE3 local-store accessors on x86 (one pshufb for the quadword swap) and real `_b` forms that use
  the region's LS base (`rg_ls`); they were macros onto spu_ls_read128 / write128, so every access in a register
  region reloaded ctx->ls after any store. Kiln 51.3.
- Then about half the Edge samples sat on stack loads / stores (tools/win_thread_sample.py `WTS_RIPS=<file>` writes
  each sampled address; annotated with llvm-objdump): the lifted regions keep more SPU registers live than AVX2's 16
  vector registers hold (arm64 has 32). DS_SPU_AVX512 builds the lifted SPU code with -mavx512f/vl/bw/dq: the same
  128-bit operations, EVEX-encoded, with 32 registers. Kiln **59.2** (frames match the AVX2 build's within the
  scene's own frame-to-frame change). win/setup.ps1 turns it on when the CPU has AVX-512 (Has-Avx512,
  IsProcessorFeaturePresent 41; DSR_AVX512=0 opts out); win_cpu_guard.c checks F/DQ/BW/VL and the OS's ZMM state
  (XCR0) for such a build and asks to run SETUP again on a CPU without it (exit 78).

| View (standing) | 0848690 | RZ-only + LS (AVX2) | + AVX-512 |
|---|---|---|---|
| Kiln entrance | 46.8 | 51.3 | 59.2 |
| Demon Ruins / Izalith start | 54.0 | 55.6 | 57.2 |

AVX-512 helps only CPUs that have it (Zen 4 / Zen 5, Intel Ice Lake / Tiger Lake / Rocket Lake and Xeons); the
other two changes help every x86 CPU. Not measured on the 3070 PC or the 1070 laptop yet.

Found on the way, not from these changes: on the tour route (Blighttown and Burg with camera turns, then the
Izalith start) the game stops ~35 s after arriving in Izalith -- two PPU threads call through objects whose
function tables are zero (`bctr to NULL from func_0012C34C`), then the game's own assert path exits. The
0848690 exe does the same on that route (run 107); warping straight to Izalith does not.

#### The Izalith stop: a race in the HighGraphics task queue (2026-12-06)

- The three stops had one signature: the "HG_Watchdog" worker's non-blocking pop (func_00D4C74C, r4 = 0) took a
  NULL head (r3 = 0xFFFFFFDC = NULL - 0x24), and HighGraphics then called through zeroed objects. The queue: an
  lwmutex at obj+0x30 + 8, a manual-reset "not empty" event at obj+0x58 (func_00C28EB8 waits on a sys_cond and
  returns as soon as it is woken; func_00C28CF8 sets / resets it, waking with sys_cond_signal_all), a list sentinel
  at obj+0x8C (+4 = head; a task is node - 0x24). Consumers: HighGraphics' blocking pop (func_00EEBB68, r4 = 1) and
  the worker's peek / pop (func_00EEBD20, r4 = 0).
- The blocking pop and peek wait on the event when the list is empty, relock, and take the head without looking
  again. If the worker's non-blocking pop takes the pushed task between the event set and the woken consumer's
  relock (and resets the event), the woken one "takes" the sentinel as a task, and the lists are garbage from
  then on. Our sys_cond_wait has no spurious returns (per-waiter records), so it is this interleaving, which a
  PS3 rarely produces and a PC with a core per thread can.
- tools/patch_lifted_hgq.py (lift_all.py and mac/setup.sh run it): after the relock an empty list goes back to
  the wait; nothing else changes. Each re-wait prints "[hgq] ... woke to an empty queue".
- Not confirmed: the stop did not come back today on the same route -- 0 of 6 runs without the fix (2 of them
  with the game held to 8 logical CPUs), 0 of 3 with it, and no "[hgq]" line yet. It stays open until a run
  either prints "[hgq]" or stops again with the fix in.

## Picture filters and key bindings (2026-12-06)

- Picture filters: the Demon's Souls port's picture options (its NOTES fix 217), carried over as that commit's
  exact toolkit diff (rebuilt from its ps3recomp-local.patch before / after; all 18 rsx_live_draw.c hunks applied,
  ~300 lines offset by this port's own changes): libs/video/rsx_post_fx.h (option parsing, LUT presets, HLSL),
  the D3D12 pass in rsx_live_draw.c (ld_post_*, run in the present on the presented surface before it is scaled
  to the window), the Vulkan pass (rsx_vulkan_backend.c, for the coming Linux build) and SMAA 1x
  (third_party/smaa/smaa_hlsl.h, the same SMAA.hlsl the Metal backend uses). Variables, as on the Mac:
  PS3_AA=fxaa|smaa, PS3_SHARPEN (AMD CAS), PS3_VIBRANCE, PS3_CONTRAST, PS3_LUT / PS3_LUT_PRESET /
  PS3_LUT_STRENGTH, PS3_VIGNETTE, PS3_GRAIN, PS3_DISPLAY_GAMMA, PS3_ANISO. All off = the present as before.
  Checked: Big Lodge with SMAA + sharpen 0.75 + vibrance 0.5 + vignette 0.75 + grain 0.5 holds 60.0, and a
  desktop grab shows the filtered image against the unfiltered frame dump (LD_FRAME_DUMP reads the surface
  before the filters). No DLSS / FSR 2: they need per-pixel motion vectors, which a PS3 renderer never makes.
- Launcher: "Controls..." (every keyboard / mouse action, two keys each, stored in launcher.ini [controls]; the
  ones that differ from the defaults reach the game as PAD_KEYS, read by cellPad.c's souls layout; letters by key
  position, so AZERTY works; F1 / F11 / F12 are fixed) and "Picture..." (one dropdown per filter, the same
  values as the Demon's Souls launchers). Both windows ported from the Demon's Souls launcher (fixes 103, 217).

## Button icons: keyboard / mouse and Xbox (2026-12-06)

- tools/kbm_icons.py (ported from the Demon's Souls port's, its fixes 91 / 103 / 163) draws textures\kbm and
  textures\xbox from YOUR disc: Dark Souls' glyph page DSFont24_1000 (in /font/english/dsfont24.tpf.dcx; texture
  pack KEY 9AD1B8C4BE633291) and Menu11 (the item / equipment menus' tab hints L1< >R1 L2< >R2; dvdbnd entry hash
  2071192D, KEY B0C1FEE47FF78E42), read out of USRDIR\dvdbnd.bdt through the BHD5 index (path hash h = h*37 + c
  over the lower-case path; files DCX-compressed). sha1 guards: 2bb08999a64520cf / 95b26c75989681d7 (BLUS-30782).
  Letters are the game's own dsfont24 (/font/english/dsfont24.ccm.dcx, the same format as Demon's Souls').
- Dark Souls keeps Demon's Souls' glyph order on that page but not its 26-px grid, so each cell box is the glyph's
  own, measured from the alpha. Found by dumping textures (LD_TEX_DUMP=1) at the bonfire and matching decoded
  pixels against every TPF in dvdbnd (a one-off scan).
- The runtime part was already in the shared toolkit: rsx_tex_pack.c loads both folders, rsx_live_draw.c shows
  textures\kbm while the keyboard / mouse was used last and textures\xbox while an XInput pad was (LD_TEX_KBM,
  LD_TEX_PAD to force either). SETUP's build step draws both sets (Pillow joins the venv); the launcher draws the
  keyboard set again before Play when the bindings changed (--if-stale, 0.2 s when they did not).
- Checked in game (forced sets): the START panel reads "Select / E: Enter / Space: Close" with the mouse buttons on
  its tabs, and "Select / A: Enter / B: Close" with LB / RB for the Xbox pad. Not done yet: the title screen's
  PRESS START BUTTON text, and the Mac (its input map is not PAD_KEYS; no Xbox set there).
- Test aids added while looking for the game's menu state (cellPad.c): PAD_CMD_FILE "M <file>" (queued) writes guest
  memory 0..512 MB to a file; PAD_WATCH=<ea>,... logs every change of up to 8 words with the pad-read count.

## Mouse in menus (2026-12-06)

- func_00A7DB30 is Dark Souls' menu bitmask, the counterpart of Demon's Souls' func_00720F80: the same
  menu-manager fields at the same offsets set the same bits (+0x5C 0x4, +0x98 0x20, +0x94 0x10, +0x80 0x400,
  +0x34 0x40, +0x40/44/48 0x1000/2000/4000, ...), the rest from helper calls. Found by its idiom (read a field, test
  it, OR a bit, over and over), which ranks Demon's Souls' own function first there and only this one here; whole-
  memory snapshot diffs (PAD_CMD_FILE M) were too noisy (frame-parity words, reused buffers).
- The player input code calls it every frame (33 sites around 0x00193B00-0x00194200) and ignores its action buttons
  while mask & 0x7FFFF77F != 0 (Demon's Souls: 0x7FFF777F). tools/patch_lifted_menumask.py (lift_all.py and
  mac/setup.sh run it) hands each mask to ps3_host_menu_state() at the function's return; cellPad.c's gate is now
  PAD_MENU_GATE (default Demon's Souls' value), set to 0x7FFFF77F by PLAY.bat, mac/play.sh and tools/run_dev.sh.
- The menu mouse then works as in the Demon's Souls port (its fix 89): left click = confirm, right click = back, the
  wheel = d-pad up / down, mouse 4 / 5 and Page Up / Down = L1 / R1.
- Checked in game (DES_MENU_LOG=1): the START panel gives mask 0x40, the inventory 0x240, back to the panel 0x40,
  closed 0; title and load screens 0x08. With PAD_TEST_WHEEL, wheel notches while the inventory was open moved its
  highlight down the list (Estus Flask -> ... -> Gold Pine Resin).
- Pointing: see "Hover to select in menus" below.

## Hover to select in menus (2026-12-07)

- project/ds_point.cpp + tools/patch_lifted_point.py (lift_all.py and mac/setup.sh run it), ported from the Demon's
  Souls port's fix 93. Its functions were found in Dark Souls' lift by a similarity ranking against Demon's Souls'
  (memory offsets, constants, calls; it ranks func_00A7DB30 first for the menu mask, as found by hand): the dialog
  draw loops func_0110F508 / func_0110F504 (dialog r21, child r28, drawer r31, the child's rect at r1+0x1B0) and
  func_0110E750 (r15, r31, r19, r1+0x174), the input gate func_01109940 (only the dialog with input calls it with
  dlg+0xA4 bit 31 set: Dark Souls' base dialog fields sit 4 bytes after Demon's Souls'), the list class's vf34
  func_00957A44 (line for line Demon's Souls' 0x00781658).
- Item rectangles: the menu items are Null shapes with Demon's Souls' names (cursor%d_%d, button%d_%d,
  list_cursor%d_%d, cursor_button%d_%d), drawn right after the dialog's world matrix is put at drawer+0x30 (drawer
  class 017C84D8); the rect through it is the item in 1280x720 menu units -- checked by drawing them on frame dumps
  (inventory rows, Start tabs). Each entry keeps the frame it was drawn in (no per-step table swap needed).
- Per family, the selection moves the game's own way (its sound, help text, highlight):
  - lists (vf34 0x00957A44: inventory, equipment lists, the title's load list, ...): row +0x100 of +0xF4 visible,
    count +0x104, top +0x108 (Demon's Souls' offsets); write, then vf33 + vf35 as Demon's Souls does;
  - the Start panel tabs (dialog 017C1238): the tab is the menu manager's parameter 0x4B (mm+0x140, mm =
    **(*(TOC-0x6C3C)-0x8000); Demon's Souls' slot too), found by logging the manager's words while stepping;
  - button groups (vf34 0x00906BA0 / vf35 0x009113E0: the equipment grid I02-00): row +0xF4, column +0xF8 of
    +0xFC x +0x100.
  The last two move only by input, so the pointer asks cellPad.c for d-pad presses (new ps3_host_menu_step(dx, dy),
  on the wheel's pulse queue; those presses do not take the pointer's authority); the grid's rows are irregular,
  so it walks there one press at a time, reading back where the game put the cursor.
- The click rule is the Demon's Souls port's (cellPad.c): ds_point.cpp publishes what the arrow is over; a click on
  the selected item confirms, on another item selects it first, on no item does nothing; a dialog without pointing
  keeps the plain menu mouse (a click confirms anywhere).
- Checked in game with a scripted pointer (new PAD_CMD_FILE "P x y", queued with the presses, and PAD_TEST_POINT=1,
  which now also works with the window in the back): inventory rows 0 -> 2 -> 3 -> 0, Start tabs 0 -> 3 -> 0 -> 1
  (then Cross opened tab 1), equipment grid (2,0) -> (1,4) -> (0,4) -> (0,0), each confirmed on frame dumps.
- Second round (2026-12-07), from a logged tour (d-pad steps in each screen, the field that moves = the selection):
  the bonfire menu (017C0E70) is a list (covered as it was); the item popup Ins_I01-01 (017C3BB8, vf34 0x00952B10:
  Use / Drop / Change Order / Reset Order) has the button-group layout and joins the grid walker (it steps over a
  greyed-out row); the Start menu's fourth tab, the System menu (017C6988: Options / Brightness / Quit Game, row
  +0xF8), and the title's NEW GAME / LOAD GAME (017C2980, row +0x100) get a one-column walker. All checked on frame
  dumps. The third tab (017C3ED0) does not move on d-pad presses: a view, nothing to select.
  Test aid: PAD_CMD_FILE "X <n>" presses Circle only while a menu is open (at most n times): backing out of menus
  without rolling in the game (blind Circle presses once rolled the test character off the Lodge).
- Not done: level-up, shops and talk choices (not reachable from the test save; Demon's Souls' are lists, as
  Dark Souls' bonfire menu, inventory and load list are), a real mouse click (no click test hook on Windows),
  the Mac (no d-pad steps).
- DS_POINT=0 turns hover-select off; DS_POINT_LOG=1 logs drawn items (every DS_POINT_EVERY frames), the focused
  dialogs' fields and every move.

## Hitch recorder (2026-12-19)

Every PLAY.bat run records frame timing to `perf\<date_time>\perf.txt` (the newest 10 runs are kept; a few MB an
hour, no visible cost; `set DSR_RECORD=0` turns it off). Press **F8** in the game right after a hitch or slowdown:
the window title counts the marks. Then

    python tools\perf_report.py            (the newest run; or give a run folder / perf.txt)

says, for every hitch (a frame on screen longer than usual, or a late present / game step) and for the 10 s before
each F8 mark, what happened: shader compiles, texture creation, slow file reads, a late game step (the game thread
busy or waiting), the game blocked on Edge geometry jobs, a graphics resync (dropped draws), page faults, a
blocked Present or GPU wait -- and, when a game step ran 28 ms or more (45 ms at 30 fps), the functions the main
thread, HighGraphics and the renderer were in (stack samples, named from `port\build\DarkSoulsRecomp.map`; the
report warns when the game was rebuilt after the run). Also: thread CPU, memory over the run (with a leak warning),
Edge wait time and resync count.

The pieces: the perf log and stack sampler are the shared runtime's (rsx_live_draw.c, from the Demon's Souls port's
fixes 46-79), driven by DES_PERF / LD_PRESENT_LOG / DES_PERF_STACKS(_THREADS, _MS). New for Dark Souls: the game's
step hook (`project/ds_perf.cpp`, called once per game step from func_001423A0 by `tools/patch_lifted_perf.py`, run
by lift_all.py / mac/setup.sh), the once-a-second `edge` (cellSpursJq.c: time the dispatcher thread waited for the
Edge workers) and `mem` lines, a `resync` line per FIFO resync, and the exe's link stamp. Windows only for now: the
perf log lives in the D3D12 renderer, and ds_perf_step is a no-op on the other hosts. tools/resolve_map.py now
reads lld-link's map layout too (it found no symbols before).

## Lower-end machines: CPU (2026-12-19)

At 60 fps the game uses about 7 cores' worth of CPU on the 7950X3D (Izalith 700%: Edge geometry workers ~300%,
the other SPU job threads ~220%, render 53%, HighGraphics 45-50%, main 35%). A 6-core laptop cannot supply that, so
CPU total is what to cut. First finding (thread sampler, tools/win_thread_sample.py): two `spu job` threads sat at
99% and 94% of a core, SPU wait loops polling a line another agent will write (Dark Souls' command dispatcher
between frames). Windows only yielded there (SwitchToThread / Sleep(0) return at once on a free core), while
macOS and Linux already slept 50 us. spu_channels.c now naps with a high-resolution waitable timer (~0.5 ms) after
3 ms of the same line unchanged: `SPU_LLAR_NAP_US=<us>` (default 100, 0 = off), `SPU_LLAR_NAP_AFTER_US` (default
3000). Without a high-resolution timer (Windows before 10 1803) it keeps yielding. Measured (4 + 2 runs, alternating,
Izalith / Firelink / Burg / Kiln): process CPU 700-750% -> 630-710% (spu_job 220% -> 170%), frame rates unchanged
(60.0 everywhere but Izalith standing, 53-54 either way).

### What limits a 6-core machine, and what did not help (2026-12-19)

Measured on the 7950X3D limited to 6 cores / 12 threads (`AFFINITY=0xFFF` in the scratchpad tour script), Izalith standing:
~46 fps (unrestricted 54-55).
- **The render thread is the ceiling.** It is ~93% busy: Izalith is ~1250 draws a frame at ~13-16 us each on a fast CPU,
  so a slower core is slower by the same factor. HighGraphics (45-50%) and main (35-45%) mostly wait. The profile of
  the render thread is flat: rsx_vertex_remap_build 13%, rsx_vertex_fetch_many 11%, rsx_dispatch_method_run 9%, FIFO walk 6.5%,
  sink_end 5%, a wait 8%. Standing still is slower than turning (what is in view sets the draw count).
- **Edge workers:** 4, 5, 6 and 8 give the same frame rate (45.9-46.8); 3 is clearly worse (38). The default 6 is fine.
- **Thread priorities** (render thread up, Edge workers down, both): 46.4 / 47.4 / 46.4 / 46.9 fps. No effect; not kept.
- **Direct vertex remap** (no stamp table for draws with a dense vertex range; verified identical on 262,144 draws):
  render CPU per frame within 1-2% of the stamped pass at every cutoff tried, i.e. noise; not kept. Draw shapes (by
  references): only 20% are in draws with 3+ references per range vertex, 27% in 2-3, 37% of draws are sparse subsets.
- Bigger levers, not tried: splitting the render thread (FIFO decode / vertex fetch vs D3D recording), moving vertex fetch to
  the GPU, culling draws the game made that nothing can see.
- **Frame pipelining (`LD_PIPELINE=2`, next frame recorded while the GPU finishes this one):** 52.9-54.1 fps against
  53.7-54.7 for the default mode 1, alternating runs, 0 resyncs either way. No gain; the render thread's CPU work is
  already as long as the frame (17.0-17.4 ms of ~18.6), so there is nothing to overlap. Not worth the readback risk.
- **What would help next is data from a real low-end machine:** the bottleneck there (thermals, AVX2-only SPU code, a
  slower core) may differ from this PC limited to 6 cores. PLAY.bat records every run now: after a session, `python tools\perf_report.py`
  (attach its output, or the newest `perf\` folder) shows what ran late and where.

### Without AVX-512, and on 4 cores (2026-12-19)

Every CPU without AVX-512 (all the Intel laptops and desktops before 2022 and most others) runs the lifted SPU code built for
AVX2; the tests above used the AVX-512 build, so a dev switch now builds the SPU sources without it
(`cmake -DDS_TEST_AVX2_SPU=ON`, only ~60 SPU files rebuild in about a minute; `DSR_EXE=<exe>` makes tools/run_dev.sh run a
variant kept aside, e.g. `port/build_variants/avx2/`). On the 7950X3D limited with `AFFINITY`:
- **6 cores / 12 threads:** same frame rates (Izalith spawn view 43.0 vs 42.6, Kiln 60 vs 60); Edge workers use 11% more CPU
  (360% -> 399% of a core).
- **4 cores / 8 threads (an older quad-core):** the Kiln spawn view 45 fps with AVX2 against 58 with AVX-512; Izalith 26 against 29.
  The whole game wants ~510% of a core and the machine has about five cores' worth, so every point of CPU saved is frame rate.
- `-O3` for the lifted SPU code (the build uses -O2): no measurable difference (Kiln 25.2 / 24.9 against 24.2 / 25.6, two runs each).
- **The heavy views:** the spawn view of both Izalith and the Kiln is ~1200 draws a frame (a view of a vista; the Kiln drops to
  ~400-600 once the camera turns, Izalith stays ~1150-1250); at 4 cores the render thread then needs ~21 ms a frame (17 ms at 6 cores,
  13 at all cores), because it shares cores with the Edge workers. Test scripts: the spawn view is the worst case.

### Cheaper Edge jobs: record / replay, and what it bought (2026-12-19)

The Edge geometry workers are the biggest CPU consumer (300-400% of a core at 60 fps), and a CPU without AVX-512 pays 11-17% more for
them. To work on that without a game running, the runtime's own job capture is used as a harness:
- **Capture:** `DSR_EDGE_CAP=logs/edgecap_iz:40:400 DSR_EDGE_CAP_AFTER=95` (a RELATIVE path: the value splits on `:`) in a normal run records
  every 40th Edge job (400 of them, 103 MB) from the Izalith spawn view, the heaviest.
- **Replay:** `DSR_EDGE_REPLAY=logs/edgecap_iz DSR_EDGE_REPLAY_REPS=30` through tools/run_dev.sh replays all 400 through the lifted code,
  compares every byte the job sends against the recording, and prints `400 job(s) exact ... best-of-30 ... (49.5 us/job)`; it takes 1.4 s.
  Run-to-run spread is 2-4%, so `tools/edge_replay_cmp.sh <rounds> <variant dirs...>` alternates exes kept in port/build_variants/<name>/
  and reports medians. `tools/edge_hotinsn.py` turns a win_thread_sample.py RIP dump into per-function / per-mnemonic profiles.
  `cmake -DDS_TEST_AVX2_SPU=ON` builds the SPU code without AVX-512 (what most low-end CPUs run) in about a minute.
- **What was found** (nine analysts + nine skeptics reading the real profile; `logs/edge_opt/` while it lasts): the cost is spread over float
  exactness checks, byte swaps, shuffles and spills; compiler flags (-O3, scheduler options) are noise; the function entry/exit is 0.4%.
- **Kept** (all exact on the 400 jobs): (1) `spu_cuflt(x, 155)` fast path, one `cvtdq2ps` when every lane is below 2^24 (spu_helpers.h): -4.2% AVX2;
  (2) swap-free x86 `spu_shufb`, working in host byte order with a nibble lookup for the special selectors (spu_helpers.h): -8% AVX2;
  (3) a hand-written exact kernel for the 75C0 dequantisation loop (tools/native/edge_hand_75C0.inc, hooked by
  tools/patch_lifted_hand75c0.py from lift_all.py; AVX2+FMA only, `DSR_EDGE_HAND=0` = the lifted loop; the patcher keeps only a hash of the lifted loop
  it was written against): -1.7%. **Edge job, median us per job: AVX2 58.77 -> 50.96 (-13.3%), AVX-512 50.30 -> 44.63 (-11.3%).**
  In the game on 4 cores (AVX2 build, two alternating runs each): Izalith spawn view 27.7 -> 29.0 / 30.6 fps, turned views +3-9%; noisy.
- **Not kept / not done:** compiler flags (noise), preserve_all on the cold float path (a latent miscompile unless guarded), the 8760 skinning kernel
  (1.1x on AVX-512, unproven end to end), table-driven quadword rotates (0.25%), cflts fast path (0.4%), job-result memoisation (needs
  moving-camera captures), clearing only the dirty part of the local store per job: tried, measured (the clear costs 1.0 us per job instead of 2.9, fps
  unchanged on this CPU) and dropped. `DSR_LS_VERIFY=1` showed that Edge jobs do NOT stay inside the layout the runtime sets up (spurs_job.c): in
  ~2*10^7 jobs a few write from the layout's end to ~1.5 KB past it, and some write at fixed addresses 14 KB or more past it (0x16680, 0x17280 with
  a layout ending at 0x11C00-0x13000). A margin that covers that eats most of the saving (a 32 KB margin leaves ~0.9 of the 1.9 us), for a change in
  runtime code every platform shares; stale bytes outside the layout would be harmless on real hardware (the store is not zeroed there either), but
  that is an assumption about the jobs rather than something tested. Another round for: domain tracking so lqd -> shufb -> stqd needs no swaps (the swap shuffle is ~2.6% of
  samples), the straight-line 84B8 / 86A8 regions, captures from other worlds (this one is Izalith only), and a measurement on a real Intel low-end CPU.

### Cheaper Edge jobs, round 2: more hand kernels (2026-12-30)

Five more loops of the Edge job got exact hand kernels (x86 AVX2 builds only; `DSR_EDGE_HAND=0` runs every lifted loop again,
`DSR_EDGE_HAND_4870=0` only that one). Each was added on top of the accepted ones and measured on the five corpora (logs/edgecap_iz,
_blight, _burg, _anor, _kiln; 400 jobs each, every byte exact on both instruction sets), medians of 7-9 alternating runs, mean of the five:

| kernel (in the order added) | AVX2 us/job, gain | AVX-512 us/job, gain | |
|---|---|---|---|
| 0CF8 normalise loop | +0.2% (two runs, -0.7 / +1.1) | -0.8% | dropped: under 1.5% |
| 4D68 decompression | 50.69 -> 48.46, 4.4% | 45.08 -> 43.93, 2.5% | kept |
| 8520 skinning, version 2 | 48.18 -> 46.65, 3.2% | 43.84 -> 42.11, 3.9% | kept |
| 8760 skinning (both twins) | 45.98 -> 44.72, 2.7% | 42.05 -> 41.53, 1.2% | kept |
| 68E8 bit-field extract | 44.17 -> 43.54, 1.4% | 41.38 -> 40.69, 1.7% | kept |
| 4870 cull / classify | 43.20 -> 42.68, 1.2% (second run 1.6%) | 40.79 -> 40.32, 1.2% | kept |

**All together, mean us per job: AVX2 51.74 -> 42.56 (-17.7%), AVX-512 44.80 -> 40.49 (-9.6%).** Per corpus (iz, blight, burg, anor, kiln):
AVX2 55.81 54.97 38.41 48.60 60.90 -> 45.92 44.48 32.48 39.60 50.33; AVX-512 47.75 48.58 33.44 42.24 51.98 -> 43.18 43.19 29.65 38.47 47.95.
Run-to-run spread is 2-4% and the order of the two exes in a round shifts a result by about 1%, so the small steps are the least certain.
Not measured in the game yet. These figures are not comparable with the round 1 figures above (this PC's memory speed changed).

No kernel holds lifted statements: a kernel either leaves the last iteration to the lifted loop (4D68, 68E8, 4870), hands it to the
first 8520 kernel (version 2), or is a template the patcher fills from the lifted function (8760). Each patcher checks a fingerprint of the
loop and leaves the lifted code alone if it differs.

## Bug reports (REPORT.bat)

`REPORT.bat` runs `tools/make_report.py` (also `mac/report.command` and the app's Report a problem) and writes
`logs\report_<date>.zip`: system.txt, `last_run_*` and `_prev` logs (first 1 MB and last 3 MB of a big one), the two
newest `logs\crash*.dmp`, any `crash*.txt` / `hang*.txt`, the game's entries in the Application event log, and the two
newest `perf\` recordings with perf_report.py's output. Names and home folders are replaced in text and overwritten
in place in dumps; hex strings of 32 digits or more are removed from text. `--no-open` skips Explorer and the browser.
Check the redaction with `python tools\test_make_report.py`.

