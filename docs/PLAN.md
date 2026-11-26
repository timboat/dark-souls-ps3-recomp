# Unhollowed (Dark Souls native port) — scoping (2026-11-22)

| | |
|---|---|
| Disc | BLUS-30782 v01.00 (Redump disc 29809, track CRC32 `928348b2`, 5,237,571,584 bytes). PARAM.SFO: PS3_SYSTEM_VER 03.70 |
| Encryption | Redump encrypted image. Plain regions `(0–2047) (2426304–2557407)`; everything else AES-128-CBC with the disc key, IV = sector number. Key is local only (`*.dkey`, never committed). |
| Large file | `dvdbnd.bdt` (3,290,457,369 B) is ISO9660 **multi-extent**; `tools/iso_extract.py` now joins extents. Checked: all 5,575 BHD5 entries start with a valid magic (DCX 4529, FEV1 251, FSB4 248, BDF3, BHF3). |
| EBOOT | SELF key_rev 0x16, no SPRX. `tools/decrypt_self.py` + `self_keys.txt` (from `tools/fetch_keys.py`) decrypt it; ELF sha256 `4dced0c3…`, 26,779,656 bytes. |

## PPU
- Loader: 129,728 OPD descriptors, **46,787 unique functions** (Demon's Souls: 73,295 with the same loader).
- Lift (`--code-end 0x15704dc --chunks 64 --jobs 8`, 70 s, 607 MB): **81,594 functions** (13,908 tail-entry
  wrappers, 1,079 jump tables). **0 unhandled instructions**; the 33,773 TODOs are all inline `.word` data.
- Executable range `0x10200–0x15704dc` (section names stripped; flags 0x6).

## Imports
442 imports across 25 libraries, 337 shared with Demon's Souls. New or missing in the runtime:
- **SPURS Taskset2 / Task2** (CreateTaskset2, CreateTask2, JoinTask2, TryJoinTask2, DestroyTaskset2,
  _TasksetAttribute2Initialize, TaskAttributeSetExitCodeContainer) — added in `patches/darksouls-runtime.patch`.
- **cellSpursJq** (job queue): `_cellSpursCreateJobQueue`, Join/Shutdown, SetSubmitWithEntryLock + 2 unnamed NIDs.
  The runtime's JQ is a stub that completes jobs without running them. Biggest known risk; check the first run.
- cellFsSdataOpen / SdataOpenByFd: **already in the runtime** (`runtime/ppu/sdata_decrypt.h`) — the `.sdat` scripts.
- Small: cellGamePatchCheck, _cellGcmFunc15, cellMic, AvconfExt, 2 cellSaveData NIDs, sceNp/sceNp2 (online, stub).

## SPU (30 embedded ELFs, 1.17 MB, all lifted in 76 s)
| # | What |
|---|---|
| 0 | Edge zlib |
| 1 | Dantelion2 GCM ring command buffer (SPU builds RSX commands) |
| 2 | SpursTaskDmaCopy |
| 3–4 | Havok animation (TtAnimationJobs, sample/combine) |
| 5–8 | Havok physics + collision (LtPhysics, integrate/solve, MOPP AABB/ray/closest-point queries, KD build) |
| 9–29 | FMOD Ex on SPU: MP3 decoder, mixer (NeuralTHX), ADPCM/raw codecs, 17 DSP effects |

Runtime-discovered SPURS job-chain binaries (no ELF header) come from the first runs: `SPU_DUMP_MISS` →
`tools/lift_spurs_jobs.py`, as Demon's Souls and Spider-Man do.

## Engine
FromSoftware FRPG / Dantelion2, Havok 2010.2, FMOD Ex (FEV1/FSB4 banks), Lua 5.0.2 (`*.luabnd`) + ESD state
machines, movies `.pam` via cellSail (Demon's Souls path). Game logic is 30 fps on PS3.

## Plan
1. Boot to the title menu (milestone for 2026-11-22). Runs happen on the MacBook (macOS) or a guarded run;
   **never an unguarded run on the 7950X3D + 4090 PC** (power cuts, see the DS notes on fix 203/207).
2. Fill the job-queue gap if the log shows JQ jobs that matter.
3. In-game, then frame pacing / 60 fps (Dark Souls' known physics issues above 30 fps), then the launcher.
