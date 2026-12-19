# Unhollowed (Dark Souls native port) — notes

## Build recipe (Windows dev box; git-bash)

You need your own Redump ISO (CRC32 `928348b2`) and its disc key (32 hex digits: your `.dkey`, or the
"Disc Key" on the Redump page for your disc), Python 3 with `cryptography`, Visual Studio 2022 C++ tools,
LLVM (clang-cl / lld-link), CMake and Ninja. The key and everything extracted stay local; `.gitignore` covers them.

```bash
# 0. runtime: ps3recomp at the Demon's Souls base + DS's patch + this port's patch
git clone https://github.com/sp00nznet/ps3recomp deps/ps3recomp
git -C deps/ps3recomp checkout 4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514
git -C deps/ps3recomp apply --whitespace=nowarn ../../patches/ps3recomp-local.patch
git -C deps/ps3recomp apply --whitespace=nowarn ../../patches/darksouls-runtime.patch
# 1. game files (multi-extent aware), then the real UDF names (lower-case, full .sdat extensions)
python -P tools/iso_extract.py "<your>.iso" get game --key <32 hex digits> --all
python -P tools/udf_rename.py "<your>.iso" game
# 2. EBOOT: SELF -> ELF (key rev 0x16)
python -P tools/fetch_keys.py
python -P tools/decrypt_self.py game/PS3_GAME/USRDIR/EBOOT.BIN -o port/EBOOT.elf --keys "$LOCALAPPDATA/demons-souls-recomp/keys/self_keys.txt"
cp port/EBOOT.elf game/PS3_GAME/USRDIR/EBOOT.elf      # sha256 4dced0c3...
# 3. lift (run from port/; ps3recomp tools must NOT get -P/-I: they import siblings)
R=../deps/ps3recomp/tools
python $R/ppu_loader.py EBOOT.elf -o out/
python $R/gen_imports.py EBOOT.elf -o out/imports_named.json
python $R/ppu_lifter.py EBOOT.elf --functions out/EBOOT.functions.json --hle-stubs out/EBOOT.imports.json \
       --output recompiled/ --code-end 0x15704dc --chunks 64 --jobs 8          # ~70 s, 607 MB
python $R/extract_spu_images.py EBOOT.elf --output spu/images
python $R/build_spu_workloads.py --images spu/images --lifted spu --out spu/spu_workloads.c --constructor
# 4. build (port/build)
cmd /c build.bat -j12
# 5. run: see "Power" below first. tools/run_dev.sh has a GPU power guard for the 4090 PC.
```

Git-bash rewrites arguments that start with `/` into Windows paths: pass disc paths as `PS3_GAME/...`.

## Power (7950X3D + 4090 PC)
That PC hard-shuts on GPU burst/idle cycling; Spider-Man cut it three times at launch on 2026-11-15, the last
within the first second even with `LD_GPU_WARM=2`. On 2026-11-22 Dark Souls ran there 11 times without a cut
(5 GPU runs with `LD_GPU_WARM=2` + guard, 6 GPU-free), then the **12th, a GPU-free `run_null.sh` launch right
after a 12-job build, cut the power** (build done 22:42:05, log stops 22:42:14, reboot 22:43:45). A GPU-free run
does NOT protect that PC: the launch's CPU load step is enough. Runs go to the MacBook Pro (M2 Pro, macOS,
Metal) or the 3070 PC.

## Log
- 2026-11-22: scoped, extracted (multi-extent fix), lifted PPU (81,594 funcs, 0 unhandled) and 30 SPU ELFs,
  first Windows build. Added Taskset2/Task2 handlers and a Windows `PS3_RSX_NULL=1` switch (`patches/darksouls-runtime.patch`). The Win32 null backend only clears to the RSX clear colour, so a null run shows boot progress in the log, not the picture; the menu needs a GPU backend (Metal on the Mac). `tools/run_null.sh` runs it with a kill guard on NVIDIA driver DLLs.
- 2026-11-22, GPU-free runs (tools/run_null.sh, 60 s each, guard never tripped):
  - run 1: boots (archives, ~18 engine threads, Havok via Taskset2, first RSX draws), then the main thread waits
    forever in cellSpursEventFlagWait(0x01B20800, bit 0x4). Cause: Dantelion's SPU memcpy (func_00C7135C) sends
    each 16 KB-multiple body to the SpursTaskDmaCopy task (spu_0002) and waits for the flag; the task gets the flag
    EA from the **taskset argument**, which `_cellSpursTasksetAttributeInitialize` / `CreateTasksetWithAttribute`
    dropped (passed 0). Fixed in darksouls-runtime.patch (attr->args carried through).
  - run 2: no stall. Reaches the **title screen stage**: opens script/title.menuesdbnd.dcx.sdat, starts cellSail on
    movna/frpg_title.pam (PlayerStart, then PlayerFinalize), polls the pad, renders 1280x720 frames for the rest of
    the 60 s. Open: null calls on MOMainThread (tid 11) and the FMOD BGM thread (tid 12, likely the missing
    /dev_flash/sys/external/flashMP3.pic), the title movie stopping right away, the job-queue stub.
  - The picture needs a GPU backend: next is the Mac (Metal).
  - runs 3-6 (same guard):
    - `PS3_DEV_FLASH` -> a real dev_flash tree (run_null.sh uses `../deps/rpcs3/dev_flash` when present): FMOD
      opens flashMP3.pic, and the null calls on tid 11 and tid 12 are gone. Shipping: extract dev_flash from the
      disc's own PS3_UPDATE/PS3UPDAT.PUP (fw 3.70), as Demon's Souls setup does for its firmware.
    - `cellGcmGetTileInfo` takes no argument and returns the guest EA of the packed tile table. The runtime's
      `(u8 index)` form read a junk r3 (192) and logged thousands of "out of range" lines; it now writes a BE
      table at HLE base + 0x7000 (RPCS3 GcmTileInfo::pack layout).
    - The title movie is fine: with `PS3_SAIL_LOG=1` it plays all 335 frames (~11 s, 30 fps) to end of stream.
      Boot timeline on the null backend: movie starts ~30 s in, ends ~41 s, then the title screen loop.
    - `PAD_SCRIPT=<s>:<mask>,...` (START 0x8, CROSS 0x4000) presses reach the pad; whether START opens the main menu
      can't be read from the log (same 13,254 reads / 837 MB with and without presses, one 1280x720 target per
      frame). Needs the picture.
- 2026-11-22, GPU runs (tools/run_dev.sh, LD_GPU_WARM=2 + power guard, user's OK): the real renderer works.
  LD_FRAME_DUMP frames show the autosave notice, Bandai Namco / FromSoftware / Havok logos, the DARK SOULS title
  with PRESS START BUTTON, the PSN box -> "Start game in Offline Mode", and the Brightness screen (PAD_SCRIPT
  START/CROSS). The user watched it live: menus work, **audio choppy**.
- Choppy audio: the host device never underruns, but ~60% of cellAudio blocks are silent. FMOD's SPU mixer
  (image 10 = spu_0009) loads its DSP plugins (spu_0011..0029, also firmware .pic codecs) into swap slots at
  runtime LS addresses and relocates them there, so the lift at the ELF address never matches and every call
  ran in the SPU interpreter (~235 entries/s).
  - `PS3_AUDIO_STEREO=1` (cellAvconfExt): report stereo-only output. Dark Souls still opens an 8-channel port;
    no measurable change. Off by default.
  - `SPU_DUMP_UNLIFTED=<dir>` dumps the whole LS once per missed (image, pc); `SPU_INTERP_COUNT=1` counts
    interpreter entries. `tools/lift_ls_overlays.py` finds which plugin sits where (32-byte probe voting),
    lifts its relocated .text from the dump at that LS address, keeps every (plugin, address) in
    port/spu_lsovl_db, and writes port/spu/lsovl_*/ + lsovl_register.c. The runtime (`spu_lsovl_lookup`, on a
    dispatch miss, outside the dispatch cache) uses an overlay only while LS holds exactly those bytes.
    `SPU_LSOVL=0` turns them off (A/B, or to re-dump).
  - Seen so far: echo spu_0017 @ .text 0x148C0, lowpass spu_0023 @ 0x14840 (same slot, swapped), sfxreverb
    spu_0028 @ 0x1C6C0 (entries 0x1F270, 0x1F350). With the first three entries: interpreter 235 -> 82/s, silent
    blocks 59% -> 56% (GPU-free, title screen) -- not the whole story yet. Unverified with the 0x1F350 entry.
  - Next: rebuild (overlay DB already regenerated), measure on the Mac/3070 PC; if blocks stay silent, look at
    the mixer task's WAIT_SIGNAL latency (a 5.3 ms block needs the SPU task woken on time) before more overlays.
- 2026-11-23, first Mac (M2 Pro, Metal) bring-up: mac/setup.sh end to end (setup fixes: the CRLF runtime patch now
  retried with CRs stripped; the venv check imports cryptography's cipher module, miniconda's python3.13 cannot load
  it -- the venv is python.org 3.12). Build ~6 min. Metal picture works: logos, title, PSN notice, "Start game in
  Offline Mode", NEW GAME, Brightness, Options -- PAD_SCRIPT "45:0x8,52:0x4000,58:0x4000,64:0x8,72:0x8,80:0x4000"
  (START on the title again after the offline OK). Frames: PS3RECOMP_METAL_FRAME_DUMP=<file.ppm> (one file,
  rewritten every 120 flips; snapshot it from a loop).
  - **Blocker: confirming Options (loading character creation) hangs.** Chain: HighGraphics (func_00C3B810)
    usleep-polls an RSX label; the RSX is parked on a self-JUMP; SpursTaskCommandDispatcher (img 2) is idle. The
    parks are **Edge Geometry holes**: 128-byte-aligned blocks pre-filled with a self-JUMP, the stream JUMPs into
    them, and an Edge job is meant to write the draw and patch the jump. No SPU PUT or atomic ever touches them
    (GCM_PARK_DBG=1 below). The jobs never run because the game's **"EdgeGeometry_JobQueue" is never created**:
    `_cellSpursCreateJobQueue` (0xF244E799), `cellSpursJobQueueAttributeSetSubmitWithEntryLock` (0x0F03F712) and
    `cellSpursJobQueuePortInitializeWithDescriptorBuffer` (0xF5DE6363, args fit exactly) were unresolved.
    - Setup: func_00C6DC98 -> Create(2, sdk 0x330000, spurs 0x01B1F800, jq 0x17A69A80 [0x1000 B], attr,
      "EdgeGeometry_JobQueue", list 0x17A6AB00, 0x660); PortInit(port 0x183FF100, jq, descBuf 0x17A6E680, 0x100,
      43, 0). Context struct at 0x01ADBC20 = {jq, port, ...}, used by func_00242860/243568/2445B0/2463B8/247658.
    - Those PPU functions do not push themselves: they queue command **0x2B** (32 B) to the dispatcher (same ring
      as HighGraphics, +0x80 = write ptr). The dispatcher's 0x2B handler (SPU 0xD348, jump table at LS 0x55DC)
      builds a job descriptor at LS 0x2BD80 and keeps its pointer at LS 0x15BE0; the SPU-side push then reads the
      queue header (a 240 B GET at 0x17A69A10, pc 0x9AA8) and, the queue being all zero, never pushes.
    - To do: a real job queue. RPCS3 has none (LLE of the firmware's libspurs_jq), so the CellSpursJobQueue /
      Port layout must be reverse-engineered from the dispatcher's SPU push code, then Create/PortInit must lay it
      out and a consumer must run each pushed descriptor through spu_workload_dispatch_job (jm2 staging, as job
      chains do). The Edge job binary is likely not an ELF (SPU_DUMP_MISS + tools/lift_spurs_jobs.py, or the SPU
      interpreter).
    - **Fixed (same night):** the push is reached through two lifted SPU functions of the dispatcher,
      0x122B0 (libspurs_jq SPU port push: r3 = port, r4 = CellSpursJob256 in LS, r5 = 256, r8 = isSync; the caller
      retries on 0x80410A01) and 0x12500 (port sync). tools/patch_lifted_jq.py (setup's lift step) points them at
      ds_jq_spu_push / ds_jq_spu_sync (cellSpursJq.c): the descriptor is copied into the port's descriptor buffer
      and run at once through spu_workload_dispatch_job (jm2 staging). The Edge job binary sits in the EBOOT at
      0x01675500 (44,064 B, fp F78892CDA94E44F0); tools/extract_spurs_jobs.py copies it out and
      tools/lift_spurs_jobs.py lifts it (615 functions). Character creation now renders the 3D character, and
      the name entry answers from OSK_TEXT (play.sh: DSR_NAME, default "Chosen").
    - Now reached: character creation (name from OSK_TEXT), "OK to start game" (CANCEL is the default:
      LEFT 0x80 then CROSS), the opening movie (frpg_opening.pam; START skips it), the loading screen with item
      tips. Path as PAD_CMD_FILE lines: W 2400, X, W 150, X, W 150, START, W 300, X, W 240, X, W 240, X, W 900,
      18 x (X, W 150), W 120, X, W 300, `0x80 30`, W 60, X, W 900, `0x8 30` (X = 0x4000, START = 0x8).
    - **PLAYABLE (2026-11-23):** the Undead Asylum loads, the HUD is up, and the player walks, opens the
      item menu etc. with a controller / keyboard in the window. The load stall (below) was Havok's master SPU
      task (image 8) failing every SPU-side cellSpursCreateTask2 with CELL_SPURS_TASK_ERROR_FAULT (0x80410909)
      and then looping over TryJoin of all 128 ids: the SPU task library checks the taskset's two lv2 event-flag
      ids (CellSpursTaskset +0x1898/+0x189C, the line at +0x1880 also holds the size 0x2900) and both were 0.
      cellSpurs.c's taskset creation now makes two real lv2 event flags and stores their ids. Also kept:
      SPU-created tasks are started when their taskset's first line is committed
      (spu_taskset_line_pending_check; spu_taskset_start_pending was never called). Debug aids:
      PS3_MEMWATCH=<ea>:<len>,... [PS3_MEMWATCH_SECS] (periodic guest-memory + taskset-bitset dumps),
      PS3_STDOUT_LINEBUF=1, TS_SLOT_DBG names the creating thread.
    - Saves work: LOAD GAME lists "Chosen, Level 4, Northern Undead Asylum" and loads back in. Load path as
      PAD_CMD_FILE lines (T = wall-clock ms, new): `0x4000 20` (the "closed without quitting" notice),
      T 45000, `0x4000 20`, T 2500, `0x4000 20`, T 2500, `0x8 20`, T 4000, `0x4000 20` (LOAD GAME),
      T 4000, `0x4000 20`.
    - **Frame rate: 30 fps (the game's cap) in the Asylum** with two Edge workers (play.sh default:
      DSR_EDGE_WORKERS=2, GCM_PARK_GRACE_MS=500). Inline (0) gives 24-26 fps: the dispatcher's thread ran every
      Edge job (~5,900 jobs/s at 0.14 ms, 80% of a core). Measured: 1 worker = same fps (it is 91% busy);
      2 workers (SPU numbers 0 and 1) = 29-30 fps, p95 33 ms, no resyncs over minutes; 3 workers on SPU
      numbers 1-3 deadlocked once (jobs polling, DMA GET loop at job func 0x51C/0x644, what looks like an
      Edge output-ring position in RSX memory, e.g. 0xC0123390) -- untested on 0-2, not needed for 30 fps.
      -O3 -mcpu=apple-m1 for the SPU code (DS_SPU_OPT cache var) changed nothing (0.13-0.14 ms/job).
    - **60 fps (DSR_60FPS, play.sh default 1 since 2026-11-23; 5 Edge workers, DSR_60FPS=0 = 30): holds 60 on the scripted Asylum
      walk** (M2 Pro, 6 P + 4 E cores): corridor 60.0, middle 59.3, late/heaviest 60.0 fps averaged, three runs,
      no freezes or resyncs. Default 30 fps unchanged (29-30, 2 workers). tools/patch_lifted_fps.py (run by
      setup's lift step) wires Whatcookie's RPCS3 unlock for BLUS30782 into the lifted PPU code behind
      ds_fps_unlock(): the frame-interval stores at 0x00146E40 and the fixed 1/30 s step at 0x001423E8 (replaced
      by the measured frame time, capped at 0.05 s). What got it there, in order of effect:
      - The freeze fix below (more Edge workers became usable): corridor 2 workers 27 -> 5 workers 55 fps.
      - **NV3089 copy on the GPU.** Every frame the game copies its 1024x720 scene surface (local 0x02C10000,
        pitch 4096) 1:1 into a 1280x720 surface (local 0x00B20000, pitch 5120) that its draws sample. Through
        guest memory that was a full GPU flush and readback (the FIFO walker blocked in waitUntilCompleted, ~4 ms
        a frame, 23% of the walker), a CPU copy -- and the copy never even reached the destination surface: the
        Metal backend has no color_target_write, and draws sample the surface. Now rsx_draw_engine_blit_alias
        records a backend color_surface_copy (Metal: an in-order blit copy into the existing texture) and marks
        the destination written; guest memory at the destination is not written. Local -> local only (a copy
        into main memory is usually there for the PPU/SPU to read); DSR_BLIT_ALIAS=0 = the old path,
        =2 also snapshots copies into plain memory (untested).
      - **SPU_FLOAT_RZ=1 (now set by play.sh).** The runtime's exact mode for SPU single precision with the
        host FPCR at round-toward-zero + flush-to-zero: one native op per fa/fm/fma instead of the ~25-instruction
        exact emulation (the hot Edge functions were nearly all of that). Edge jobs 0.12-0.13 -> 0.08-0.09 ms.
        Neither change alone gets there: GPU copy only 57/46/34, RZ only 56/52-54/42-48 (corridor/middle/late).
      - Overhead fixes (MFC engine reset in place, stack trim at most every 250 ms, sampled image fingerprint).
    - **The Asylum courtyard (second save, at the bonfire below the boss door), 2026-11-23:** 43.3 -> 49-50 fps
      (the game's own rate; 6 workers). A frame trace (PS3_FTRACE + tools/ftrace_report.py) showed HighGraphics
      waiting ~11 ms a frame for the SPU command dispatcher to answer its flip command, and the dispatcher
      blocked in ds_jq_spu_push; with every queue/worker/walker thread counted it is ~6 busy cores, i.e. bound
      by the 6 P-cores. Changes:
      - Edge jobs run from private descriptor copies (512 x 1 KB at VM_HLE_INJECT_BASE + 0xE00000), so the
        game's 43-slot ring is free when push returns (DSR_JQ_PRIVATE=0 = the slot guard).
      - 6 Edge workers by default at 60 fps (SPU numbers 0-5): +1.5-2 fps over 5.
      - Lifted SPU code built with -DSPU_FLOAT_RZ_ONLY (DS_SPU_OPT default on arm64): only the native RZ forms
        are compiled, and the runtime always enters the RZ mode for such code (g_spu_float_rz_force).
      - NEON spu_shufb without byte reversals (host-order index (C & 0x9F) ^ 3, specials by two compares):
        13 -> 8 instructions, checked against spu_shufb_ref; ~+2 fps here.
      - The Metal message pump is posted to the main queue instead of dispatch_sync from the FIFO walker
        (it waited for the main thread on every pass: a fifth of the walker; PS3_METAL_PUMP_SYNC=1 = old).
      - tests/test_spu_float_rz_exact.c: the RZ float helpers are bit-identical to the references (2M vectors).
        Dropping their zero-product masking stayed exact but sent Edge's mask multiplies (0 x all-ones) to the
        per-lane fix-up: kept as is.
      - Second pass (no fps change, kept or recorded): the per-lane float fix-ups are vectorized and exact
        (spu__nv_fma_exact: SPU singles -> doubles, spu__nv_fma2, pack with the SPU saturation/flush; both float
        tests pass) -- Edge runs fma on extended-range words (0xFFFFFFFF, ~-6.8e38 to the SPU) about a million
        times a second, but the scalar route was only ~0.1 core. Not kept: leaving the job's local store as
        the last job left it (44 vs 49 fps: stale scratch sends lanes to the fix-ups); -O3 -mcpu=apple-m1 (48).
        What is left is the generated code itself (~1,500 instructions for the hot Edge loop, about 20 per
        SPU op: ctx->gpr loads/stores, constants) and the lifted PPU render thread (~60% of a core): lifter work.
      - Third pass, the courtyard SHOWN at 40 -> 52-54 fps:
        - The window host's frame pacing held frames to K refreshes when they arrived ~K apart, and steered
          the game's clock to that hold (publish_phase). A game running just under 60 fell into K = 3 and stayed:
          54 fps produced, exactly 40 shown (25 ms apart, vsync on or off). Now only K = 2 and 4 are held
          (HOST_WINDOW_PACE_KS, default "2,4"); 60 fps stays 16.67 ms even, 30 fps 33.33 ms.
        - Edge job queue 60 -> 500 deep (DSR_JQ_DEPTH): the dispatcher emits Edge jobs in bursts, blocked on
          a full queue (37% of its time) and the workers then ran dry; produced rate 48 -> 54.
        - Lean exact RZ float forms in the RZ-only build: the op, |s| < FLT_MAX, the +0 flush; anything else
          (zero x extended-range, overflow, extended inputs) takes the exact vector fix-up, inlined on the
          unlikely branch. Edge jobs 0.08 -> 0.07 ms; fps unchanged (Edge was no longer the limit).
        - Measured and not the limit: QoS for the serial threads (DSR_QOS_CRITICAL=1, kept, off by default),
          a bare-float probe (60 fps, but only because wrong results culled geometry).
        Frame trace now: HighGraphics ~12 ms of its own work a frame plus the dispatcher's serial work; the
        lifted PPU render thread is the next target.
      - Area tour (2026-11-24). PAD_CMD_FILE "G <area> <block> [entity]" warps the player the way the game's
        WarpNextStage (func_0066E264) does: GameMan = *(u32*)0x1AC57BC; +0x8 = area<<24 | block<<16,
        +0xC = bonfire / start entity (-1 = the map's default), +0x4 = 1. Bonfires from the warp menu
        (func_0062FC20): 1020980 Firelink, 1400980 Blighttown, 1510980 Anor Londo, 1600980 New Londo,
        1320980 m13_02. Warping autosaves: back the save up first (the test knight in slot 1 moved for good
        until restored, which made the "cell walk" a Blighttown walk for a while).
        At 60 fps, 20 s each with the camera turning, after the NEON VMX change below:
        Darkroot 60.0, Depths 59.8, Archives 59.7, Tomb 59.7, Ash Lake 59.6, New Londo 59.6, Catacombs 59.5,
        Sen's 59.2, Painted World 59.0, Firelink 54.8, Kiln 53.4, Burg 51.5, Izalith 51.4,
        Anor Londo 52 turning / 59.9 standing, Blighttown 52.
      - PPU VMX float ops had no fast path on arm64 (SSE/FMA only): every vmaddfp/vaddfp/vsubfp/vnmsubfp ran
        four scalar fmaf/adds. Havok's vector code on the PPU main thread made it the limit in Anor Londo
        (48 fps). NEON forms, bit-identical to the references (runtime/ppu/tests/test_ppu_vmx_neon.c, 3M
        vectors, NJ on/off), inlined into the lifted code: Anor Londo 48 -> 59.9 standing.
      - Fixed: the intermittent early crash (signal 10 in the "FMOD BGM status query" thread). The unresolved
        indirect call it hit (FMOD's MP3 codec is missing without dev_flash) was handled; the crash was the
        diagnostic dump scanning 700 words up a 16 KB guest stack into its guard page. Bounded to sp's page.
      - Remaining limit in Blighttown/Burg/Izalith: Edge Geometry compute (6 workers ~94% busy); uncapped
        (PS3_VBLANK_HZ=240) Blighttown runs 37-41, no higher than capped. Sleeping instead of yielding in the
        dispatcher's GETLLAR wait cut its spinning but cost light scenes ~20% (command latency): reverted.
      - Host sync overhead (2026-11-24). A SIGPROF pc sampler (DSR_PCPROF=<start s>:<secs>:<path>, in
        cellSpursJq.c; symbolize with atos -o for the app, atos -p <pid> for system libraries) put ~40% of
        process CPU in Blighttown in pthread mutex/condvar calls. Cut: getenv in per-job paths (cached), the MFC
        engine lookup (cached per SPU context), done-waiter broadcasts and walker kicks only when someone waits /
        the walker is parked, and the Edge job queue is now lock-free (sequence-numbered ring, one producer, a
        worker reads an entry before its head CAS; workers spin DSR_JQ_SPIN=<worker>[:<dispatcher>] iterations,
        default 4000:2000, then sleep, woken only when asleep). Cell walk 60, 0 freezes. Frame rate unchanged
        (Blighttown 51-54, Burg 52-54, Izalith 52, Anor 52, Firelink 54, Kiln 51; spin 0/200/4000 all within
        noise): `sample` shows the 6 Edge workers ~97% busy in the Edge job's own code (funcs 0CF8 25%, 4D68,
        4870, 8760, 8D30), the RSX thread ~70%, ~8.5 of 10 cores busy. SIGPROF over-weights kernel time; trust
        `sample` per thread for "who is the limit".
        Edge worker count is capped at 6 (each is an SPU number with its own Edge output ring).
        Tried: a cheaper all-lanes check (xtn + fmov x instead of uminv): no change. Stubbing the range check out
        reaches 58-59 but drops most world geometry (the extended-range fix-ups are load-bearing), so the
        float checks are not the cost; the instruction profile is flat over the Edge functions. What is left is
        Edge compute itself: lifted SPU code quality (context register traffic ~30% of samples) or less Edge work.
      - Edge job code (2026-11-24), measured with DSR_JOBTIME=1 (spurs_job.c: average wall time per job by image
        every 2 s; standing at the Blighttown bonfire, ~44k Edge jobs/s): 121 -> 85 us/job.
        - tools/patch_lifted_regions.py (setup runs it on the lifted job sources): each loop of the direct-transfer
          graph (multi-block SCCs: CF8+E38, 4D60+4D68, the 16-block 8xxx group; and blocks that loop on themselves)
          becomes one C function with labels, the SPU registers in locals, internal transfers a goto under the same
          guard SPU_DIRECT checks (event word read atomically), registers stored back before any other exit or
          barrier. Every block keeps its own function. 121 -> 112 (multi-block) and 90 -> 85 (self-loops).
        - The exact fix-up was half of CF8's time. A tally (SPU_RZL_TALLY in spu_helpers.h, define it in one
          lifted file) showed ~93% of fix-up lanes were fm 0 x extended-range word (Edge multiplies by 0 /
          all-ones mask words; the host gives NaN) and most of the rest zero-product or extended x extended fma.
          spu__rzl_fix now handles those exactly in vector form (zero factor -> the addend or +0; ext x ext ->
          sign | 0x7FFFFFFF, |product| >= 2^256) and only the rest takes the double emulation: 112 -> 95.
        - fceq/fcgt/fcmeq/fcmgt had no arm64 vector form (scalar 64-bit keys); NEON forms: 95 -> 90.
        - Checked: tests/test_spu_float_rz_exact.c (now also mask words, extended words, zeros with a fraction,
          and the four compares; two deliberate bugs in the new tier were caught), frames in the tour.
        - No gain: -mno-outline (the outliner's calls are on cold paths), a cheaper all-lanes check.
        Tour at 60 fps (20 s each, camera turning): Blighttown 51.7 -> 54.3, Burg 52.7 -> 57.0, Izalith
        51.8 -> 53.9, Anor Londo 52.2 -> 57.6, Firelink 53.7 -> 58.8, Kiln 50.7 -> 56.1. Edge workers ~87%
        busy now (were ~97%); the RSX thread ~79% (rsx_vertex_fetch_many / remap_build) is close behind.
      - Against RPCS3 (2026-11-24; RPCS3 v0.0.43-20662 macOS arm64, Vulkan/MoltenVK, firmware 3.70 from the disc,
        its patch database's "Unlock FPS" for BLUS30782 by Whatcookie, uncapped). Same M2 Pro, standing still at
        the same spot, 30 s settle, 20 s average (RPCS3: window-title FPS once a second; the warp through its
        PINE IPC server -- ipc.yml "IPC Server enabled: true" -- writing the same GameMan fields as our G
        command). Ours (60 cap) vs RPCS3: Blighttown 55.4 vs 35.2, Burg 53.0 vs 28.8, Izalith 50.3 vs 27.2,
        Anor Londo 59.8 vs 47.4, Firelink 58.4 vs 34.8, Kiln 48.0 vs 28.1 (1.3-1.8x). RPCS3 ran its first visit to
        each area (shader caches cold, 30 s settle). OneDrive held one core busy through both runs.
        That run used RPCS3's defaults. Rerun 2026-11-25 with the RPCS3 wiki's Dark Souls settings (page edited
        2025-12-08): Write Color Buffers on (the defaults render too dark), Accurate RSX reservation access on,
        Asynchronous Texture Streaming on, ZCULL "Relaxed" -- except that on MoltenVK `Relaxed ZCULL Sync: true`
        kills the shader-precompile workers ("Invalid input structure. Some input bindings were not declared!",
        VKProgramPipeline.cpp:690) and boot hangs at "precompiling shaders"; ZCULL "Approximate" (`Accurate ZCULL
        stats: false`) instead. RPCS3: Blighttown 47.8, Burg 39.8, Izalith 40.6, Anor Londo 60.0, Firelink 50.5,
        Kiln 36.8 (ours stays ahead 1.0-1.3x; Anor Londo now ties at the 60 cap). Shader cache cold again (the first run's
        cache moved aside), same OneDrive load: the gain is the settings.
      - Audio on the Mac (2026-11-24): music missing (no dev_flash: flashMP3.pic failed to open) and the rest
        choppy (FMOD's DSP plugins in the SPU interpreter, ~161 entries/s). dev_flash from the disc's firmware PUP
        (installed in RPCS3), then two rounds of `DSR_DIAG=1` + `mac/setup.sh lift build` (5 overlays incl.
        flashMP3's decoder; interpreter entries 161/s -> none logged). AUDIO_WAV recordings of the same 200 s walk:
        non-silent blocks 3.1% -> 57.5% (gameplay part 0% -> 98%); interpreted, the output was ~60 ms bursts ~16
        times a second, then silence. Lifted: no silent gaps inside sound, no clicks, no stale repeated blocks.
      - Seen once, not reproduced: after warps Blighttown -> Blighttown -> Burg the game sat at 8-9 fps
        (frames ~115 ms) and ignored further warps; no hang dump, no cut jobs. The same sequence ran normally
        before and after.
      - Blighttown to 60 (2026-11-25). Measured standing at the Blighttown bonfire, 30 s, no frame dump (the test
        scripts' PS3RECOMP_METAL_FRAME_DUMP itself cost ~1-1.5 fps: a fence wait and 921,600 fwrite calls every
        120 frames; mac/play.sh never sets it). Same script, A/B: 52.3 fps / Edge 95.5 us/job before.
        - Edge job code (exact): 77.5 us/job, 55.0 fps.
          - LS accessors without the debug-probe gate in the Edge job (SPU_LS_NODIAG, spu_context.h; set by
            patch_lifted_regions.py). The gate was a reload and a branch per access, and its never-taken call made
            clang keep ~80 live vectors around a call (only v8-v15's low halves survive one): 84B8's static spill
            loads 5966 -> 3560.
          - Regions load ctx->ls once and evaluate the SPU_DIRECT guard once at entry (rg_fast); per edge only
            when it is false (interrupts enabled ...).
          - NEON shli/shlhi/rotmi/rotmhi (scalar loops: inside regions SROA split the operands into i64 pieces,
            ~10 general-register instructions each); constant shlqbyi/rotqbyi by whole words as EXT, by 0 as a move.
          - Lean RZ fa/fm/fma flush a zero result with an FADD of +0 (under RZ + FZ: -0 + +0 = +0) instead of
            compare + mask.
          Tests: test_spu_int_neon.c (the four shifts), test_spu_float_rz_exact.c (an FADD of -0 instead is caught),
          the constant shifts against their _ref forms.
        - Cores given back (59.6 fps):
          - FMOD's SPURS mixer (image 10, spu_0009, the 100%-busy "spu job" thread -- not the Edge dispatcher)
            polls two job counters alternately, GETLLAR each in turn; the single-line backoff never saw a repeat.
            spu_channels.c spu_llar_pollset: up to 4 lines polled in turn, unchanged, reads < 20 us apart = idle;
            after 200 us yield, after 2 ms sleep 50 us. Single-line loops (the Edge dispatcher) unchanged: the
            Asylum walk holds 60 (corridor 60.0, middle 60.0).
          - The audio mix pacer (cellAudio.c, a real-time thread) yielded through the last 1.5 ms of each 5.33 ms
            block and spun the last 0.2 ms: it sleeps to the deadline now. AUDIO_RATE: 187.5 blocks/s, 0
            underruns, worst gap 5.7 ms; the 200 s walk's recording 58.1% non-silent (57.5% before), 0 dropouts.
          - Pool-thread stack trim: madvise(MADV_FREE) of the whole ~240 MB below the kept part, every 250 ms per
            thread, took ~35 ms a call under the VM map lock. Now only [lowest used page, top) found with mincore
            (bisection), and nothing when the top trimmable page is untouched.
        - Also (59.8 fps, min 59.0): NEON PPU vector compares (vcmpequ*/vcmpgt*/vcmp*fp/vcmpbfp; 13 ops, 3M
          vectors, runtime/ppu/tests/test_ppu_vmx_cmp.c), and a fragment program the memo cannot hold no longer
          evicts a valid entry before finding out (it runs twice per draw).
        Standing tour (20 s each, as in the RPCS3 comparison; that run had the frame dump on): Blighttown
        55.4 -> 60.0, Burg 53.0 -> 55.8, Izalith 50.3 -> 54.6, Anor Londo 59.8 -> 60.0, Firelink 58.4 -> 60.0,
        Kiln 48.0 -> 56.9. Burg, Izalith and Kiln are still below 60.
        Not done (from the same analysis): constants patched in place defeating the fragment-program memo, parking
        pollers on a coherence-watch wake instead of a 50 us sleep, merging 84B8/86A8.
      - Burg / Izalith / Kiln (2026-11-25, second round). Izalith with `sample`: the RSX thread ~94% busy (sample
        itself slows the game; proportions only). PS3RECOMP_METAL_GPU_TIME=1 (new: GPU execution time of the
        frames' command buffers every 2 s): Izalith 12.9 ms a frame, the GPU ~70% busy -- not the limit; the
        whole CPU is (Edge, RSX, PPU threads, ~9.5 of 10 cores).
        - RSX vertex fetch "window" path (rsx_draw_engine.c dc_fetch_window, rsx_vertex_compact.c
          rsx_vertex_fetch_window): an indexed triangle list whose index range is compact decodes the range in order
          and rebases the indices instead of the ref list + remap. Bails on restart indices, wrap, non-plain
          attributes, <= 8 indices (vertex-cache must-draw counts), span > count * R/8 + 64
          (PS3RECOMP_ENG_WINDOW_RATIO=R, default 4), and any rebased index outside the window (the guest may rewrite
          the indices during the three reads). Checked with PS3RECOMP_ENG_WINDOW_CHECK=1 (runs both paths, compares
          the vertex at every index position, the indices, the must-draw answer): Izalith / Burg / Blighttown ~3.4M
          draws, 0 mismatches. Only ~1/3 of draws qualify (Edge keeps the original vertex numbering after culling,
          so most windows are sparse); R 4..32 all 55.3-55.6 fps vs 54.7 off. PS3RECOMP_ENG_WINDOW=0 turns it off.
        - Fragment-program memo: copy / constants on the heap, so programs up to ENG_FP_MAX_BYTES are memoised
          (87 of 374 shaders were over the old 4 KB, re-derived every draw).
        - ps3_indirect_call's five file-static thread-locals in one struct (each __thread is its own _tlv_get_addr
          on Mach-O): 7 -> 2 lookups per call.
        - Edge, round 2 (63.8 us/job from 67.3, all exact; tests extended, planted bugs caught, the conversions and
          estimates checked over all 2^32 inputs by the reviewer):
          - NEON frest/frsqest (were scalar _ref on arm64): ~1.2 us.
          - patch_lifted_regions.py loop spans: a self-loop whose block also has a barrier gets just the loop span
            in locals (93D8, 55D8, 6D98, 75C0): ~0.7 us. Fails closed on any other gpr use form, jumps into the span.
          - tools/patch_lifted_zp.py: branch-free zero-product forms (spu_fm_zp / spu_fnms_zp) at the 9 sites
            where Edge's fix-ups fired (CF8's eight fm of a 0 x rsqrt(0) splat, 4D68's masked fnms): ~0.3 us.
          - Native cflts/cfltu/csflt/cuflt in the RZ-only build (~0.1 us). Under an empty asm, as are the lean
            fa/fm/fma operands now: LLVM folds constant float ops in round-to-nearest, not the RZ + FZ they run in.
          Blighttown stays at the cap; Izalith and Kiln did not move (not Edge-bound).
        Standing tour after this round: Blighttown 59.7, Burg 58.0, Izalith 56.8, Anor Londo 60.0, Firelink 60.0,
        Kiln 57.5 (first round: 60.0 / 55.8 / 54.6 / 60.0 / 60.0 / 56.9). The 200 s walk: corridor and middle
        60.0, late 55.7 (57.1 in the first round; that short stretch varies run to run), 0 freezes; audio 58.1%
        non-silent, 0 dropouts.
      - Third round (2026-11-25), all measured A/B and dropped (Kiln: 6 Edge workers ~99% and the RSX thread ~96%
        busy; OneDrive held ~1 core throughout, run-to-run noise ~1 fps):
        - One shared region body for the 8xxx loop's two entries (84B8/86A8, dispatch on ctx->pc at the top; code
          ~360 -> ~154 KB): Blighttown 62.85 -> 63.4 us/job, Kiln 58.1 -> 56.2 fps. Each separate copy lays out
          and allocates for its own entry's path; the i-cache saving did not show.
        - HighGraphics' coherent stores: one word, the Edge command ring's write pointer at 0x01ADBB80 (func_00ED2050
          and others, one store per queued command; SPU_COH_STATS: ~890k notified writes/s on that line, mostly the
          dispatcher's own PUTLLC commits). ~8% of HighGraphics, mostly contention on the one lock-line lock. A
          futex-style lock word instead of the pthread mutex: Izalith -0.4, Kiln +0.65 -> dropped. Skipping the
          lock or the notify is not exact (a store between a holder's compare and copy).
          Lead, not done: Edge workers reuse their context but spu_context_init's memset drops its coherence
          registration every job -> a locked register (with malloc) and unregister per job (~0.6% of Edge).
        - Constant shufb controls: in the hot regions the controls come in from outside the region (constant-pool
          loads in the preamble); only ~76 sites (cold functions, ~0.2% of Edge) have lift-time constant controls.
          Would need the guarded form (compare at region entry, specialized body). Not built.
        - Parking the FMOD poll set on a coherence-watch wake (os_sync_wait_on_address, 1 ms timeout): no gain
          (Kiln 55.45 vs 55.7, Izalith 54.23 vs 54.27); a yielding thread already gives its core away.
        - Don't use PPU_WWATCH_MAX=0 on a hot address: the log grew to 21 GB.
      - Fourth round (2026-11-27): a design pass (five angles with prototypes, three judges) and three changes.
        A/B against the binary before them, alternated, Blighttown standing (bt.sh):
        - Fixed a regression from the position-independent FMOD plugins (22f440b): every Edge job ends by
          branching to the planted return at LS 0x3FF00; spu_indirect_branch asked spu_lsovl_lookup about it before
          its SPU_JOB_RETURN_LS check (which halts whatever is found), and the --pic overlays' base scan walks
          back from 0x3FF00 over each of 19 overlays (~10k compares, ~11% of each Edge worker). Not looked up there
          any more: Edge 73.8 -> 63.5 us/job.
        - Lifted PPU code at -O2 (all 64 units; mac/setup.sh passes DS_PPU_O2_UNITS) and -fno-stack-protector on
          arm64: ~9% less time in the hottest 120 HighGraphics/main functions, identical results in a harness
          (full ctx + 4 MB guest memory + callee trace, 8 seeds). A full build 5.5 -> 7.5 min.
        - Float-target readbacks (rsx_draw_engine.c eng_float_targets_begin / _collect): the last flip's deferred
          copies were collected -- waiting for that frame's command buffer -- BEFORE the new frame was handed to
          the backend, so only one frame was ever in flight; at 2x the GPU idled while the next frame was encoded
          and submitted. Collected right after present now (the stores still precede every RSX command after
          the flip). 2x Blighttown 49.1 -> 55.7 fps.
        Standing tour after it (no frame dump), 1x / 2x: Blighttown 60.0 / 56.4, Burg 56.0 / 53.9, Izalith
        57.7 / 53.0, Anor Londo 60.0 / 60.0, Firelink 60.0 / 59.7, Kiln 58.8 / 53.1 (2x before: 43-49 in the heavy
        areas). Burg at 1x read lower than the last tour (58.0); it has ranged 55.8-58.0 between runs.
        The 200 s walk: corridor and middle 60.0, late 56.8, audio 57.6% non-silent, 0 dropouts.
        Measured dead ends this round (don't redo): SPU registers as native vector locals in regions (+12% Edge
        time: clang keeps the union's lane accesses cheaper), a hybrid of the two, -O3 / -mcpu / misched for the
        Edge TU, grouped or deferred float range checks, QoS classes / a smaller Edge pool / batched jobs,
        DontCare load/store on depth and colour, the bloom chain at 1x, a fully pipelined RSX (same CPU total,
        the dispatcher drains every ~6 draws). Open leads: Edge LS in host word order (-5.5% Edge in a harness,
        ~130 raw LS sites in the runtime to convert), RSX staging-arena growth counters, a specialised
        fetch_many, pooled snapshot textures (~0.2-0.8 ms of kernel wiring per frame at 2x). Correctness bug
        found on the way (fixed in the next entry): VM_RAW_ST stores (stvx, byte-reversed and element stores)
        skipped the coherence check, so an SPU holding that line's reservation never lost it.
      - Raw PPU stores and SPU reservations (2026-11-28). The lifter's raw stores (stvx/stvxl, stwbrx, sthbrx,
        stdbrx, stvebx/stvehx/stvewx, stvlx/stvrx, dcbz) wrote vm_base directly; the vm_write* stores test the
        SPU reservation bitmap (vm_mm_st_ok) and go out of line on a reserved line. So a PPU stvx to a line an
        SPU had GETLLAR'd neither took the lock-line lock nor raised the lost-reservation event: an SPU waiting
        on that line would not wake, and its PUTLLC could succeed over the PPU's data. Now VM_RAW_ST,
        vm_raw_st16 and a new vm_raw_stn test the bitmap (both ends of the range, which can cross a line) and a
        reserved line goes to vm_raw_st_coh (ppu_loader.cpp): one copy under the lock, then
        spu_coh_notify_write_ppu for each reserved line touched. stvlx/stvrx are one contiguous copy each now,
        not byte loops. Dark Souls has 105k stvx sites and 1206 byte-reversed stores, no dcbz / stvlx / stvrx;
        only ppu_recomp.h changes in the lift. Cost: none measured (Blighttown 1x, alternated: 59.9 / 59.9 fps
        and 62.6 / 63.7 us/job with the fix, 60.0 / 59.9 and 62.9 / 63.4 without); the binary is 2.7 MB larger.
        Nothing visibly depended on it; it closes a rare hang / stale-data window.
      - Fifth round, part 1 (2026-11-28): the RSX walker. A PS3_FTRACE of Burg standing (17.9 ms median frame) has
        HighGraphics blocked mostly on the RSX frame fence (event_queue_receive via func_00C3BB58) and the walker in
        'drain' ~11.5 ms a frame, so the walker's CPU is on the frame's path there. Two exact changes:
        - rsx_vertex_fetch_many: the plain-frequency case per (type, component count), the forms
          rsx_vertex_fetch_window already used (constant-size reads, no frequency arithmetic per vertex; SNORM16 as
          NEON too). Old vs new over 20k random layouts (all types, sizes 0-4, strides, out-of-range refs, both
          PS3_S1_D3D modes): identical bytes. Edge-like draw 4.91 -> 2.66 us. In game within noise on its own
          (Burg 55.6/56.2 vs 56.2/56.0; Kiln 58.9 vs 56.7, one pair).
        - VS constant reuse: rsx_dispatch.const_gen counts writes to constants[] (the method path, the upload
          path, the seed); sink_end rebuilds the 8 KB vp_cb only when it or the viewport words changed, and the
          Metal backend binds its previous stage offset again (rebind_vs_constants; an arena epoch, bumped at
          every hand-off / reset, says when that offset is gone). PS3RECOMP_ENG_VPCB_CHECK=1 compares the kept
          block on every reuse: 4.3 M draws in Burg, 50.9% reused, 0 mismatches. Burg 55.6/55.9 -> 57.5/57.7
          (min 50 -> 56), Izalith 56.6/56.9 -> 57.2/57.8, alternated.
        - Dropped: stamp + value packed in one word for rsx_vertex_remap_build's dense path (exact, 2.73 vs 2.78 us).
        - PS3_FTRACE now has the SPURS jobs too (spurs_job.c: kind 4, who = 200 + worker): Edge workers are ~61%
          busy in Burg and Izalith, ~86% in Kiln.
      - Line endings in patches/darksouls-runtime.patch (2026-11-25, merging the Windows work into mac-bringup): the
        patch regenerated on Windows has CRLF lines in its runtime/ppu/tests/boot_main.cpp and
        runtime/syscalls/sys_event.c sections (those files are CRLF in a Windows checkout), so `git apply` of it on
        the Mac fails on those two files. With those sections' CRLF turned into LF it applies, and gives exactly the
        tree tools/regen_runtime_patch.sh produces from the Mac checkout. The committed patch is left as Windows
        made it. A fresh Mac setup that applies it needs the same normalisation (or the regen script should write
        LF for files whose toolkit blob is LF).
      Note when testing: several game instances left running share the CPU and the frame dump file (pkill the
      DarkSoulsRecomp_window processes too).
      Tried and dropped: keeping SPU registers in C locals in the lifted Edge code (a source pass: the hot code
      is not memory-bound, 0.13-0.14 ms/job, no gain); PS3_VBLANK_HZ=120; DSR_EDGE_QOS=1; SPU_LLAR_BACKOFF=0.
    - **Fixed: the 60 fps freeze (Edge job descriptor slots reused under running jobs).** ds_jq_spu_push copies
      each job's descriptor into the port's ring slot n % 43 and bounded only the number of jobs in flight
      (41). With the dispatcher at that bound (60 fps, or 3+ workers) job k starts when the newest push is about
      k+38, so slot k comes round again ~5 pushes later and was rewritten under the running job. The job then ran
      on another job's descriptor, read a zero return address off its own stack (lifted 0x8148 epilogue of the
      0x8060 call from 0x55D8: "drain-resume return_pc=0x05610 at lifted entry 0x00000 depth=2", "branched to LS
      0") or tripped heqi 0x1424, and ended WITHOUT writing its command-buffer hole. The RSX parked on that
      hole's self-JUMP; the frame fence (RSX label 0xFF, which HighGraphics sleep-polls in func_00C3BB58 before
      reusing a frame slot) stopped; the game froze. The walker's park grace then resynced past the hole and
      lost the Edge ring-label releases with it, which is why the stuck state looked like every worker polling
      its ring label (0x20000860 + 0x10 * SPU). Hang 2/5 runs at 2 workers / 60 fps, 3/3 at 3 workers; ~145k
      slot reuses were caught by the guard in one 200 s run. Fix (libspurs_jq frees an entry on completion
      too): a per-slot busy flag; a push waits for its slot's previous job to finish (DSR_JQ_SLOT_GUARD=0 =
      the old bound, for A/B). Since: no freeze, resync or cut-short job in 8 runs of 200 s at 3-5 workers.
      How it was found (all DSR_HANGDUMP=1, see below): the hang dump showed get parked on a hole, the job
      queue empty; the push history matched descriptor +0x74 (the hole EA) to the job, which had exit cut=1.
    - Edge throughput fixes from this pass (on by default):
      - spu_run_spurs_job reuses one job context per host thread (was calloc + memset + two 256 KB copies + free
        per job); the context's MFC engine is reset in place (spu_mfc_reset) instead of released: every release
        bumped the engine-cache generation, so at ~9k jobs/s all threads missed their cache and took the
        registry lock. Edge workers skip the s_job_ls copy. DSR_JOB_CTX_REUSE=0 = a fresh context per job.
      - The SPU task pool trims a thread's stack (madvise) at most every 250 ms instead of after every task: it
        takes the VM map lock and was the largest non-game cost (and stalled other threads' faults).
      - spu_workload_fingerprint_cached: a sampled check of the same image on the same thread, a full content
        hash every 64th time (was a full 44 KB hash per Edge job).
      - Edge workers kick the FIFO walker after each job, and a job polling one DMA source (a ring label) kicks
        it too; GETLLAR wait loops back off (yield after 4096 unchanged reads, 50 us sleeps after 8192;
        SPU_LLAR_BACKOFF=0 disables): the command dispatcher re-read its line ~25 M times/s.
    - Diagnostics added: DSR_HANGDUMP=1 (no flip for 2 s: job queue, each worker's descriptor and Edge ring cache
      at LS 0xA980, ring labels, the dispatcher's command line 0x01ADBB80, put/get/label 0xFF, the walker's last
      branches and words, a 16k-push history matching the parked hole to its job with exit pc / cut / hole word
      at push, at job end and now; with GCM_PARK_DBG=1 also every SPU PUT that touched the hole); "[spurs-job]
      ... reached LS 0 at depth N -- job cut short" for every early job end; SPU_LLAR_SPIN=<n>.
    - Fixed: internal resolution (LD_RES_SCALE / DES_RES_SCALE 1.5, 2, ...) blurred the whole frame (depth of
      field on everything, hazier, bloom off). The DOF chain first copies the scene depth down into the zeta at
      0x02280000 (1024x720 of a 1280x720 zeta) and then 0x02B40000 (512x360) with depth-only full-screen draws
      (colour mask 0) whose target A is the 2048x2048 surface at address 0 -- the shadow pass's, which the
      backend keeps at the game's size as a shadow-sized square. The viewport/scissor took A's scale (1x), so the
      copy filled a quarter of the 2x zeta and the rest stayed cleared to 1.0 (pass dump: pass022_z, depth range
      ..1 instead of ..0.999997), and the CoC passes read "far" almost everywhere. rsx_metal_backend.m
      eng_pass_rs: a draw whose pipeline writes no colour and whose zeta's scale differs from A's takes the
      zeta's scale; the pass then attaches a scratch colour texture of the zeta's size instead of A
      (eng_scratch_color, DontCare load/store). Never applies at 1x (s_eng_rs_all == 1).
    - Fixed: a ghost copy of the character beside it (looked like a water reflection). The scene is drawn
      with 2x horizontal AA into 0x016E0000 (2048x720, pitch 8192); the post-process chain then writes and
      reads the same address as a plain 1024x720 surface at pitch 8192 -- in memory the left 1024 columns.
      Writes already landed there, but sampling bound the whole 2048-wide host surface, squeezing composite
      and AA scene together (pass dump: passes 017/020). Textures at a target's address and pitch but smaller
      now sample a copy of just that rectangle (backend color_subrect_snapshot, one per surface per frame).
      RSX_ENGINE_PASS_DUMP now also starts on demand: `touch <dir>/go` (set _AFTER high).
      Confirmed in game by the user (2026-11-23). Unverified: the stray coloured streaks seen once in the
      bottom right of the same view.
    - Controllers (SDL, libs/input/cellPad.c): an Xbox Series X pad over Bluetooth reaches the game on port 0 with
      the window in another process (SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS, MFi off so Xbox pads read through
      IOKit); A/B/Menu/d-pad -> cross/circle/start/d-pad seen with PS3_PAD_LOG=1, stick and ladder climbing in
      game. Test hook PS3_PAD_SDL_VIRTUAL=<file>: an SDL virtual gamepad driven by "B <button> <ms>",
      "X <axis> <value> <ms>", "T <ms>" lines (it takes the next free port, after any real pad).
    - PAD_CMD_FILE `L`/`R` stick lines move the character (they did not in an older build).
    - Was the blocker: the first area load (m18_01, Undead Asylum) stalled. No more file reads; the main
      thread spins in Havok's spin-semaphore acquire (func_01268420, sem 0x01B4F780 = 0x12000000, event queue 5)
      under func_01264C50 (the job queue's wait for outstanding work). Only Havok's dynamics task image ever
      runs (spu_0007 = image 8; the collide/query images 6/7 never start). Early in the load image 8 releases the
      semaphore (PUTLLC 0x12010000 -> 0x12000001, 21 times); at the stall it is either gone or polling zeroed
      request lines at 0x606BB580..0x606BBB80 (stride 0x200). Those look like hkSpuUtil's SPU->PPU request
      slots: the "hkSpuUtil Helper" thread (tid 10, entry 0x01959DB8, arg 0x60606560) waits on event queue 3
      (created just before it, never connected to anything in our log) for a slot index, runs the request
      through a virtual call and marks the slot done. Havok init func_01257458 attaches queue 3 to SPURS with
      cellSpursAttachLv2EventQueue(dynamic) -- check that the attach really happens (printf is block-buffered
      in last_run_out.txt; log it on stderr) and how image 8 is supposed to post the request event.
    - Fixed on the way: SPU interrupt-mailbox codes 128/192 (sys_event_flag_set_bit[_impatient]) from SPURS
      code were dropped (lv2_register.c spu_deliver_user_event returned early for any code >= 128 without an lv2
      group). Image 8 uses 192. Receives on an invalid event queue id are logged now ([event] ... ESRCH).
    - PAD_CMD_FILE=<file> (cellPad.c): live input for driven runs; lines appended while the game runs are
      executed in order: `<mask> [polls]`, `L <x> <y> [polls]`, `R <x> <y> [polls]`, `W <polls>`.
    - Debug aids added (darksouls-runtime.patch): GCM_PARK_DBG=1 (history of SPU PUTs and atomic line writes,
      dumped with the walker's last 128 branches, the words before the jump into the park, every JUMP word from the
      park to put, and the job queue buffers, when a park is given up); size-0 MFC rejects no longer use up the
      reject log's cap (they are legal no-ops: split-transfer tails); the three job queue NIDs are registered
      (logging, return 0 -- same result as before).

## Fifth round, part 2 (2026-11-28): the join wake and the walker bundle

- **cellSpursJoinTask2 wakes on task exit** (libs/spurs/cellSpurs.c, runtime/spu/spu_workload.c): the joiner sleeps
  on an exit sequence (WaitOnAddress, 1 ms timeout kept) instead of usleep(1000), which slept ~1.5 ms on macOS.
  Main joined 2-3 short tasks a frame and oversept ~3.4 ms/frame while HighGraphics waited on main.
  SPURS_JOIN_POLL=1 = old poll. In-game A/B (40 s, alternating): Burg 57.3 -> 59.9, Izalith 57.7 -> 59.4, Kiln 59.8 -> 60.0.
- **RSX walker bundle** (exact; harness hashes identical): acting-method bitmap scan in the walker's run split
  (cellGcmSys.c), NEON dense remap path (2.72 -> 1.42 us per Edge-like draw), shared element list in
  rsx_vertex_fetch_many (2.78 -> 2.07 us). Izalith 59.25 -> 59.7, Kiln 59.65 -> 59.85, Burg at the cap.
- Not landed yet: precise guest usleep on macOS (kqueue NOTE_CRITICAL timer; nanosleep oversleeps ~25-30%),
  written but unmeasured; unverified rsx-fp-memo / rsx-texhash-lanes; edge-jobctx-fixed; hg-store-fastpath.
- Measured after the join wake and the walker bundle, no gain (dropped): precise guest usleep via a kqueue
  NOTE_CRITICAL timer (Izalith plain 59.8 vs precise 59.7, Kiln 59.8 vs 59.9); the rsx_dispatch kind table +
  constant-window run (Izalith 59.9 vs 59.75, Kiln 59.7 vs 60.0). With Burg, Izalith and Kiln all at the 60 cap,
  further 1x work cannot show in fps; judge it by walker/Edge busy ms in PS3_FTRACE, or target 2x (GPU-bound).

## 2x round (2026-11-28): GPU side

- New diagnostic PS3RECOMP_METAL_PASS_TIME=1 (rsx_metal_backend.m): stage-boundary timestamp counters on every
  render pass of the present command buffer, summed per pass position and printed every 2 s (12 costliest, size,
  draws, fragment / vertex ms). At 2x (2560x1440) the frame is ~15 ms of GPU in 35 passes; the main scene pass
  (the game's 2048x720 horizontal-AA target, 4096x1440 here, 500-800 draws) is 7.4-9.4 ms of it.
- Shadow lookups as one gather (rsx_fp_decompiler.c fp_shadow_helper): the linear shadow helper read its 2x2
  texels with four SampleLevels (and GetDimensions); now one GatherRed at (base + 1) / size. Bit-identical on the
  GPU to the old helper over 704M lookups (R32Float and Depth32Float, nearest / linear, clamp / repeat / border /
  mirror, all compare functions; scratchpad harness gather/g.m). 65 of 196 pipelines make four shadow lookups a
  pixel. Kiln 2x: GPU 14.97 -> 14.15 ms/frame, 54.6 -> 56.0 fps; Izalith 2x unchanged (55.1 / 55.0: it is bound by
  HighGraphics, ~15.5 ms running a frame at 1x and 2x alike). RSX_FP_SHADOW_GATHER=0 = the four SampleLevels.
- HighGraphics: leaner lifted store fast path (tools/ppu_lifter.py prelude, spu_coherency.c / spu_coh_bitmap.h,
  ppu_loader.cpp, spu_channels.c, host_stubs.c). Three parts: the raw stores test the reservation bitmap at its
  fixed address (g_spu_coh_bitmap, zero until the first reservation) instead of loading and NULL-testing
  g_spu_coh_bits after every store; lvx / stvx use the function's PPU_MM_SNAP guest base rather than reloading
  vm_base after each atomic access; vm_mm_st_ok tests one diagnostic word (g_st_diag, refreshed by the writers of
  g_barrier_sync_watch / g_null_sweep_hi) instead of two. Same results: 114 + 60 functions hashed identically
  under adversarial bitmap and diagnostic mutation (round-5 workflow), ~5% less lifted PPU time in that harness.
  The relift is deterministic: after patch_lifted_fps / _sjlj every unit differs from the old tree only in the
  5 prelude lines (header: 32). Binary 13 MB smaller. A/B alternated, 40 s: Izalith 1x 59.8 / 59.8 -> 60.0 / 60.0
  (min 54-56 -> 59-60), Izalith 2x 55.9 / 55.6 -> 56.7 / 57.2, Burg 2x 59.7 -> 59.8.

## 100 fps deep dive (2026-11-28): where the frame goes uncapped

Seven investigation angles (uncap, native guest routines, lifter codegen, walker, Edge, sync, frame model) with
adversarial verifiers; no agent ran the game. Verdict: 100 fps at 1x is not reachable with exact small changes.
- What caps the game today is its own vsync pacing, driven by the emulated vblank clock. The live wait is the C35
  display class: HighGraphics' sys_semaphore_wait at lr 0x00D08BA8 via func_00C35E88 -> func_00D08B7C, posted by
  the game's vblank handler func_00C35B7C (registered from func_00C35FD4). The interval setter is func_00C35EC8,
  and its mode 5 is the engine's own no-vsync mode (interval 0, SetFlipMode(3)). The similar C69 class
  (func_00C6A2F0 / func_00C69B50) is cold: 0 samples. Flip mode 2, the Metal in-flight limit, the host window's
  present and cellGcmSetWaitFlip (not imported) are not caps.
- Pure cap slack is small: walker idle with no Edge job running and HighGraphics in its vsync wait comes to only
  1.35 / 0.27 / 0.10 ms per frame (Burg / Izalith / Kiln). The frame is a serial chain: HighGraphics gets the frame
  from main, the walker starts on it (2.6-8 ms later), the walker runs it, HighGraphics waits on the fence, then
  flips. Models put the uncapped game at roughly 60-68 fps today. Reaching 100 needs, together: main -5 ms,
  HighGraphics -3.8, walker -5.9 plus present -1.5, Edge job time about -50% (Kiln is ~131 ms of work per frame on
  10 cores), plus the HighGraphics-to-walker hand-off latency.
- Uncapping is a behaviour change. ds_frame_dt feeds the main per-frame updates (func_001423A0), but a static
  scan finds 1/30 loaded in about 20 other functions, 1/60 in 5, 30.0f in about 45 and 60.0f in about 25. Havok's
  step source is unknown, and input windows are counted in frames. An opt-in DSR_UNCAPPED would force C35 mode 5,
  and has to be tested in game for physics, animation and input breakage.
- Larger rewrites that would move it: Edge as a native skin / transform / cull pipeline (bounded host-float
  kernels measured at most -11%); Metal present / encode on its own thread (needs readback, geometry serial and
  occlusion snapshot hand-off); GPU vertex pulling with per-layout pipelines (a generic decode prologue costs 2.5x
  the GPU vertex time); the Havok SPU tasks given the Edge region / RZ treatment; more native HighGraphics ports
  (its top 100 functions are only 51% of its time).
- Landed: the walker decodes vertices and writes rebuilt indices straight into the Metal stage arena
  (rsx_draw_engine.c draw_reserve / draw_reserved, rsx_metal_backend.m eng_draw_reserve). This drops the dc.verts
  decode plus eng_stage_copy, and the draw record is the one eng_draw makes. A store of a surface into guest memory
  while a decode is deferred (eng_surface_to_guest, eng_zdepth_to_guest) first decodes into dc.verts
  (dc_defer_materialize), so vertices are read from the same bytes as before. Exact: 0 mismatches over 685k draws
  in two harnesses, plus a code review of every guest write between fetch and draw. Walker drain per frame, 2 s
  PS3_FTRACE, 2 runs each: Izalith 12.7 / 12.7 -> 12.5 / 12.4 ms, Kiln 14.0 / 13.6 -> 13.6 / 13.7. No fps change
  shows at 2x (Izalith 55.8 / 57.3 vs 56.0 / 55.2, Kiln 54.8 / 55.8 vs 55.8 / 54.5; inside run spread).
- Measured, no gain (dropped): Edge job context reuse (edge-jobctx-fixed: Edge busy per worker 13.7 / 13.6 ->
  13.7 / 13.65 ms in Kiln). Native func_001B7D00, the 3-quadword vaddfp / compare / store routine, hooked by a
  patch_lifted_native.py: exact over 200k cases, no HighGraphics or fps change.
- Not exact (dropped): native memmove func_00112D1C as a host memcpy. It leaves r4-r12 at their inputs, and
  after func_0084680C the variadic func_00CB1008 spills r6 / r7 into the caller's parameter save area, so guest
  stack bytes differ. memcpy also loses the lifted copy's per-doubleword single-copy atomicity.
- New dead ends: register promotion of guest GPR/FPR/CR into C locals (about 1% for +26-32% text);
  preserve_all cold wrappers for out-of-line vm_* calls (+12% slower); an inline indirect-call fast path at every
  bctrl; a lock-free no-op PUTLLC with exchange-claiming notifiers; dispatcher dispq-wait (HighGraphics stores 2-3x
  dearer); parallel walker decode (the machine is throughput-bound); native 0xB60 normalise with only the exact
  float helpers (10-18% slower); PS3_VBLANK_HZ=120 again (tick quantisation, no gain).

## Uncapped test mode (2026-11-29): DSR_UNCAPPED=1

- tools/patch_lifted_fps.py adds a third site: the entry of func_00C35EC8, the C35 display object's vsync interval
  setter (r4 = mode), gets `if (ds_uncapped()) r4 = 5`. Mode 5 is the engine's own no-vsync mode: interval 0 at +0x14,
  so the present (func_00C35E88) never waits on the vblank semaphore, plus cellGcmSetFlipMode(3), which the runtime
  completes at once as it does mode 2. ds_uncapped() (cellSpursJq.c) is on with DSR_UNCAPPED=1 and DSR_60FPS. The log
  shows "[dsr] vsync interval setter: forced to mode 5" and SetFlipMode(mode=3). mac/play.sh then sets
  HOST_WINDOW_PACE_KS empty, so the window shows frames as they come instead of holding 55-65 fps ones to 2 refreshes.
- Not the console's behaviour, so it is opt-in and off by default. ds_frame_dt feeds the main per-frame updates, but
  other code still loads fixed 1/30 or 1/60 steps (see "100 fps deep dive"). Physics, animation, input windows and
  menus above 60 are unchecked: nobody has played it yet.
- Measured (2026-12-01, on AC power, 40 s, game frames, 1x, alternated, 2 rounds), uncapped vs capped:
  Burg 63.2 / 69.0 vs 60.0 / 58.8; Izalith 64.4 / 65.3 vs 60.0 / 60.0; Kiln 57.6 / 59.0 vs 59.8 / 59.7. So +5-6 fps
  where the serial HighGraphics-walker chain has slack (Burg, Izalith) and about -1 in Kiln, which is bound by walker
  and Edge throughput: without the vsync wait more threads compete for the cores. As the deep dive's model said.
  (An earlier batch on 2026-11-29 ran on a low battery and is not used.)

## v0.1.0 release check (2026-12-01)

- The release asset Unhollowed-v0.1.0-macOS.zip (downloaded from GitHub) unpacked into a fresh folder and installed
  with `DSR_ISO=<Redump .iso> mac/install.sh` (the .dkey beside the image found by itself): every step (deps, venv,
  game, firmware, decrypt, toolkit, lift, build) passed in 9 min 21 s on an M2 Pro that already had the command-line
  tools and the Homebrew packages. The installed copy boots and renders at a steady 60 fps for 90 s. Not covered:
  a Mac without the command-line tools or Homebrew (the app's prerequisite flow).

## Edge rewrite, step 1 (2026-12-01): whole-job record / replay

- runtime/spu/spu_edgecap.c (+ hooks in spu_dma.h mfc_do_transfer, spu_channels.c spu_mfc_atomic_line, spu_rdch,
  spu_rchcnt, spurs_job.c): `DSR_EDGE_CAP=<dir>[:<every>[:<max>]]` (with `DSR_EDGE_CAP_AFTER=<s>` to skip boot)
  records whole Edge jobs from real play -- the entry registers and local store, then every exchange in program
  order: each DMA element with its bytes, each atomic with its line, each channel read with its value.
  `DSR_EDGE_REPLAY=<dir>` (optionally `DSR_EDGE_REPLAY_REPS=<n>`) replays them at boot through the real runtime and
  the lifted entry, serving GETs / GETLLARs / channel reads from the recording and comparing every PUT / atomic
  store byte for byte, then exits: about 3 s for 400 jobs. This is the exactness check for a rewritten Edge job:
  everything the rest of the machine sees of a job matches, or it does not.
- 400 Kiln jobs (one every 1000, 102 MB, kept outside the repo): replay on the same binary 400 / 400 exact,
  44.2 us per job best of 5 on one thread (in game: 66 us mean, with 6 workers sharing the cores). With
  `DSR_EDGE_REPLAY_POISON=1` (one bit of each job's first recorded PUT flipped) 400 / 400 mismatch: the compare is
  live. The mfc_submit_lean fast path stands aside while a job is recorded or replayed, so every transfer passes
  the hook.
- Replay profile (400 Kiln jobs, DSR_PCPROF): skinning (84B8 / 86A8) 37% of the job's own time, normalise (CF8)
  18%, triangle cull (4D68) 15%, clip transform (4870) 15%, decompression (75C0, 6D98, 6BE0, ...) 16% -- as in game.

## Edge rewrite, phase 1 (2026-12-01): what the hot loops cost

- One iteration of skinning's tightest loop (SPU 0x8520, inside the 700-line region function 84B8) is 261 arm64
  instructions for 6 fma: ~30 are the lean float helpers' range checks (facgt / fadd / uminv / cmn / b.ne per op),
  ~40 stack spills and reloads (the function keeps ~90 u128 registers live, and shuffle controls are reloaded from
  the stack), ~36 LS address computations (add + and 0x3FFF0 per access), 18 rev32 (LS byte order), 9 tbl (shufb).
- tools/patch_lifted_outline.py (landed; mac/setup.sh and tools/lift_all.py run it after patch_lifted_zp.py): the
  three self-loops of 84B8 and 86A8 (0x851C/0x8520, 0x8758/0x8760, 0x8E84/0x8E88) moved verbatim into small functions
  of their own, registers in and out through a temporary array (passing pointers to the locals would make them
  address-taken in the big function). Exact by construction; replay 400 / 400. Replay A/B (best of 20, 4 rounds
  alternated): 17.29 -> 17.11 ms for the 400 jobs, about 1%. The outlined loop still spills ~20 times an
  iteration: the inlined exact fix-up (spu__rzl_fix) carries the pressure.
- Measured, worse (dropped): spu__rzl_fix's double-precision tier (spu__nv_fma_exact) out of line, noinline cold --
  17.1 -> 17.8 ms (+4.5%), although with SPU_RZL_TALLY that tier runs under 100 times a job on this data. The
  call's caller-saved registers cost more than the inlined block.
- So the per-op checks bound what "lean" changes can give: the deep dive's no-check ceiling was 11-21% per kernel,
  ~11% of Edge. Larger cuts need native kernels that drop the per-access masking, the per-op checks (one range
  check per iteration with a fall-back to the lifted iteration) and the spills together, or phase 2's fused
  pipeline.
- Replay A/B order bias: the second of two back-to-back replay runs is ~1% faster whatever the binary (the same
  binary run twice: 17.35 then 17.16 ms). Replay A/Bs now run ABBA. Re-measured that way, the outlining is still a
  gain: 17.43 -> 17.23 ms (about 1%).
- Measured, slower (dropped): a native fast path generated into each outlined loop -- the iteration run on shadow
  registers with unchecked float ops (each ANDing its range mask into one accumulator), LS stores deferred to the
  end of the iteration, and committed only when every lane of every op was in range, otherwise the verbatim lifted
  iteration run from a cold function. Exact (replay 400 / 400) and it never fell back on real data (0 fallbacks in
  6.1M iterations of 0x8520), but 5% slower (17.32 -> 18.20 ms ABBA): keeping each iteration's starting registers
  alive for the roll-back cost more than the per-op checks (the loop grew from 209 to 266 instructions, 45 of them
  stack accesses). Only 0x8520 and 0x8760 (in 86A8) of the six outlined loops run on this data; 0x8520 averages
  ~170 iterations a call.
- Landed: the first hand-written Edge kernel, tools/native/edge_hand_8520.inc (skinning loop 0x851C / 0x8520 in
  0x84B8), called from its outlined loop by tools/patch_lifted_outline.py (which checks the loop's register layout
  against the kernel's and refuses a different lift); DSR_EDGE_HAND=0 runs the outlined lifted loop instead.
  Exact by construction (every value is the same spu_* helper on the same inputs, checked float forms included);
  what changes is how the loop is held: address registers as plain integers beside their vectors (spu_ai moves
  every lane alike), lean iterations carrying only what the next one and the stores need, and the last iteration
  (known up front from the counter) run whole so every register leaves as the lifted loop leaves it. Replay
  400 / 400 exact; ABBA on the same binary, 6 pairs: 17.25 -> 17.01 ms for all 400 jobs (-1.4% of Edge, every pair
  agreeing). The loop iteration went from 209 instructions (21 stack accesses) to 184 (12).

## Memory (2026-12-19): a per-job leak on macOS, then the vertex cache, staging pool and texture cache

Issue #3 (beaten on an 8 GB MacBook at 30 fps) asked how much Unhollowed needs. Measured on an M2 Pro, 16 GB, with
tools/mem_tour.sh: a copy of the test save, then warps Blighttown, Burg, Izalith, Anor Londo, Kiln, 75 s each;
`footprint` every 2 s (phys_footprint, GPU memory included), `vmmap --summary` per area, guest fps from the host
window (PS3RECOMP_METAL_FPS=1). MEMDIAG=1 adds `heap` and `leaks` at Kiln.

- **The leak (most of it).** The game grew all tour long: 2.3 GB at Kiln at 30 fps, 3.7 GB at 60, still rising
  ~6 MB/s. `heap` at Kiln: 15.9 M live 128-byte blocks (2 GB) that `leaks` called unreferenced; MallocStackLogging
  put them all in WakeAllConditionVariable from spu_ch_wake. spurs_job.c resets its reused per-thread job context
  with spu_context_init (a memset) for every job; on POSIX, win32_compat.h's CONDITION_VARIABLE / SRWLOCK in
  spu_context::ch_wait_cv / ch_wait_lock are pointers to objects made on first use, so the memset orphaned them and
  the next wake made another: one condvar per SPURS job. Windows has no such leak (the slots hold the objects
  themselves, idle at zero). Fix: spu_context_reinit (spu_context.h) keeps the two slots; the reused job context uses
  it, a nested job's malloc'd context keeps the plain init.
- **Converted-vertex cache off** (Metal, RSX_ENGINE_VCACHE=1 for on). 4.6k hits against 249k misses per 300 frames
  at Kiln (1.8%, the 1.7% Windows found, 1abdadf), and its 256 MB shared buffer was in the footprint from the title
  screen on. Now the buffer is made only when the cache is on. 60 fps tour, same binary: on 1497 MB at Kiln, off
  1270; fps the same (59.5 / 59.4 at Kiln), mean p95 frame time 22.9 -> 17.6 ms.
- **Staging pool keeps 3 arenas, not 8.** At 60 fps it held 7 arenas of 32-128 MB, 256-368 MB
  (RSX_ENGINE_STAGE_STATS=1). Keep 3: ~250 MB less, fps and p95 the same (two runs, 17.8 and 22.5 ms against 17.5 and
  19.9 for 8: run-to-run noise); keep 4 no better than 3. RSX_ENGINE_STAGE_KEEP=n tries others. An arena smaller than
  a fresh one is now dropped at release (it could never be acquired again); that alone changed nothing here.
- **Texture cache byte budget** (RSX_ENGINE_TEXTURE_BUDGET_MB, 0 = none). The count cap (1024) let it keep 851
  textures, 263 MB of guest bytes, at Kiln, of which 57 MB had been bound in the last 600 frames
  (RSX_ENGINE_TEXTURE_STATS=1). On a machine with 8 GB or less it now keeps 128 MB, evicting the least recently used
  texture not bound in this frame or the last; more than 8 GB: no budget (unchanged). Forced on here: Kiln 1270 ->
  1178 MB, fps the same.
- Not changed: the rest of the GPU memory is render targets and live textures (~390-430 MB of MTLTextures at Kiln,
  allocatedSize), MALLOC_LARGE ~350 MB from the title on (the guest's memory and the runtime's tables).

Peak footprint per area (MB) and mean fps, before (main at b68c80d) -> after; the "8 GB" column is after with the
texture budget an 8 GB Mac gets:

| area | 30 fps before | 30 fps after | 60 fps before | 60 fps after | 60 fps after, 8 GB budget |
|---|---|---|---|---|---|
| Blighttown | 1303 (29.4) | 888 (29.2) | 2021 (59.8) | 982 (59.6) | 979 (59.5) |
| Burg | 1554 (29.4) | 986 (29.2) | 2466 (58.8) | 1049 (58.7) | 1007 (59.0) |
| Izalith | 1848 (29.4) | 1083 (29.4) | 2947 (59.1) | 1196 (59.8) | 1118 (58.6) |
| Anor Londo | 1942 (29.5) | 1023 (29.1) | 3119 (59.7) | 1138 (59.0) | 1010 (59.6) |
| Kiln | 2281 (29.6) | 1140 (30.0) | 3688 (*) | 1270 (59.4) | 1178 (59.5) |

(*) The 60 fps "before" run took `heap` / `leaks` at Kiln, which stalls the game: its Kiln fps is not comparable (60
in the samples before the stall). Mean p95 frame time over the tour: 30 fps 43.4 -> 44.8 ms, 60 fps 17.6 ms after.
Footprint no longer climbs with play time: the after runs end each area within ~100 MB of where they peak.
