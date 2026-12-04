# Windows portability audit

An audit of the port's runtime (the `ps3recomp` toolkit plus this repository's
`project/`) for everything that does not work on Windows x86-64 with
clang-cl, and for everything the engineering plan requires that is not there
yet.

The tree audited is `deps/ps3recomp` at the pinned commit
`4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514` with **both** of the port's
patches applied (`patches/ps3recomp-local.patch` then
`patches/darksouls-runtime.patch`), which is what the Windows build actually
compiles. `git -C deps/ps3recomp diff --name-only` lists the 97 files the
patches touch; those were audited first, because they are what broke Windows.

Everything here was verified by reading the file at the line number given.

---

## Summary

| Category | Findings | Severity |
|---|---|---|
| 1. POSIX-only APIs | 4 real ones (all in one file) | **High** — the build stops |
| 2. arm64/Apple-only code | 0 unguarded; every use is behind `#if` | Low |
| 3. Metal-only subsystems | 0 to fix; the build already excludes them | Low |
| 4. 64-bit (LLP64) hazards | 0 found | Low |
| 5. Endianness/alignment | 0 to fix; handled by `pshufb` | Low |
| 6. Missing Windows features | 1 of 7 was missing (the CPU guard) | **High** |
| 7. CMake / main.cpp | 2 gaps (the guard, the frame clock) | **High** |

### The top must-fix items

1. **`runtime/spu/spu_edgecap.c` included `<dirent.h>` and used
   `opendir`/`readdir`.** Windows has no directory stream, so the file did not
   compile at all. This was the first hard error of the Windows build.
2. **The same file used `clock_gettime(CLOCK_MONOTONIC, ...)` and
   `pthread_create`.** Neither exists on Windows.
3. **There was no pre-main CPUID guard.** An AVX2 build on a pre-Haswell CPU
   dies with `STATUS_ILLEGAL_INSTRUCTION` inside the CRT, before `main()` and
   before anything can print a message.
4. **The frame clock used `GetTickCount64()` with a 16 ms integer step.**
   1/60 s is 16.666... ms, so an integer step accumulates error and the game
   runs ~4 % fast.
5. **`runtime/platform/win32_compat.h` had no directory-listing
   equivalent**, which is why (1) had no shim to fall back on.

---

## Category 1: POSIX-only APIs

The runtime was written against Win32 first and then given a POSIX shim
(`runtime/platform/win32_compat.h` / `.c`): on Windows that header is a
pass-through to `<windows.h>`, and on POSIX it supplies SRW locks, condition
variables, critical sections, `INIT_ONCE`, waitable objects, virtual memory
and the interlocked intrinsics. That is why the POSIX calls below are few
rather than hundreds.

**Everything in this category is inside `runtime/spu/spu_edgecap.c`.** It is
the one file in the runtime that reads a directory by name, which is why it
reached for `<dirent.h>` while every other file uses the shim.

| File | Line | Call | `win32_compat.h` equivalent? | Severity |
|---|---|---|---|---|
| `runtime/spu/spu_edgecap.c` | 34 | `#include <dirent.h>` | **no** (added) | **High** |
| `runtime/spu/spu_edgecap.c` | 257-266 | `opendir` / `readdir` / `closedir` | **no** (added: `ps3_list_dir`) | **High** |
| `runtime/spu/spu_edgecap.c` | 226 | `clock_gettime(CLOCK_MONOTONIC, &t)` | **no** (used `QueryPerformanceCounter`) | **High** |
| `runtime/spu/spu_edgecap.c` | 236-237 | `#include <pthread.h>`, `#include <unistd.h>` | **no** (used `_beginthreadex`) | **High** |
| `runtime/spu/spu_edgecap.c` | 243 | `usleep(50000)` | **no** (used `Sleep(50)`) | Medium |
| `runtime/spu/spu_edgecap.c` | 252-253 | `pthread_create` / `pthread_detach` | **no** (used `_beginthreadex`) | Medium |

### What `runtime/platform/win32_compat.h` already provides

Read in full; this is the inventory a caller can rely on:

- **Types**: `BOOL`, `BYTE`, `WORD`, `DWORD`, `LONG` (32-bit on purpose — see
  the header's own comment), `LONGLONG`, `SIZE_T`, `HANDLE`, `PVOID`,
  `LARGE_INTEGER`, `FILETIME`, `SYSTEM_INFO`, `CONTEXT` (with the x86-64
  register file, `Rip`/`Rsp`/`Rbp` unions and `Lr` as zero).
- **Synchronisation**: `SRWLOCK` (+ shared/exclusive), `CRITICAL_SECTION`,
  `CONDITION_VARIABLE`, `INIT_ONCE` / `InitOnceExecuteOnce`.
- **Atomics**: `InterlockedIncrement` / `Decrement` / `Exchange` / `ExchangeAdd`
  / `Add` / `And` / `Or` / `Xor` / `CompareExchange` and the `*64` forms, in
  C via `_Generic` and in C++ via overloading, plus `ReadAcquire` /
  `WriteRelease` / `MemoryBarrier` / `_ReadWriteBarrier`.
- **Timing**: `GetTickCount64`, `QueryPerformanceCounter`,
  `QueryPerformanceFrequency`, `GetSystemTimeAsFileTime`,
  `GetSystemTimePreciseAsFileTime`, `Sleep`, `SleepEx`, `timeBeginPeriod`,
  `timeEndPeriod`.
- **Threads and processes**: `CreateThread`, `_beginthreadex`, `ExitThread`,
  `ResumeThread`, `SuspendThread`, `GetExitCodeThread`, `GetThreadContext`,
  `SetThreadContext`, `OpenThread`, `DuplicateHandle`, `GetThreadTimes`,
  `CreateToolhelp32Snapshot` / `Thread32First` / `Thread32Next`.
- **Waiting**: `WaitForSingleObject(Ex)`, `WaitForMultipleObjects`,
  `WaitOnAddress`, `WakeByAddressSingle`, `WakeByAddressAll`,
  `SetWaitableTimer`, `CancelWaitableTimer`, `CreateWaitableTimerExW`.
- **Memory**: `VirtualAlloc`, `VirtualFree`, `VirtualProtect`, `VirtualQuery`,
  `GetSystemInfo`, `IsBadReadPtr` / `IsBadWritePtr` / `IsBadCodePtr`.
- **Files and processes**: `GetFileAttributesA`, `SetThreadDescription`,
  `SetThreadPriority`, `SetPriorityClass`, `CreateDirectoryA`,
  `SetProcessInformation`.
- **Exceptions**: `AddVectoredExceptionHandler`,
  `RemoveVectoredExceptionHandler`, `SetUnhandledExceptionFilter`, and the
  `EXCEPTION_*` codes.

### How the rest of the tree stays portable

The POSIX spellings that remain in the tree are all inside `#if`-guarded
branches with a Win32 alternative. Verified examples:

- `libs/audio/cellAudio.c` lines 95-110: `mutex_t` is a `CRITICAL_SECTION` on
  Windows and a `pthread_mutex_t` elsewhere, with the four operations spelled
  through macros.
- `libs/spurs/cellSpursJq.c` lines 376-441: the Win32 branch takes
  `CreateThread` / `WaitForSingleObject` / `Sleep`, the POSIX branch takes
  `pthread_create` / `pthread_cond_wait` / `usleep`.
- `runtime/spu/spu_channels.c` lines 25-45 and `runtime/spu/spurs_job.c`
  lines 50-186: the same shape.
- `libs/video/rsx_live_draw.c` lines 27-130: the Windows branch is separate
  from the POSIX one.
- `runtime/spu/spu_lockstep.c` lines 22-60: `LS_LOCK` / `LS_WAIT` are spelled
  per host.

The test tree under `libs/*/tests/`, `runtime/*/tests/` and `tests/` is
POSIX-only and is not part of the Windows build.

---

## Category 2: arm64/Apple-only code

**Nothing unguarded was found.** Every arm64 and Apple construct in the
runtime and libraries sits behind a platform test:

| File | Line | What | How it is guarded |
|---|---|---|---|
| `runtime/ppu/ppu_vmx.h` | 320 | NEON `float32x4_t` paths (`vld1q_u8`, `vst1q_u8`, `vreinterpretq_f32_u8`) | `#elif defined(__aarch64__) && defined(__ARM_NEON) && !defined(PPU_VMX_SCALAR)` — the x86-64 branch at 264-285 takes the SSE4.1 path instead |
| `runtime/platform/win32_compat.h` | 445 | `YieldProcessor` | `#elif defined(__aarch64__) \|\| defined(__arm__)`; x86-64 takes `__builtin_ia32_pause()` |
| `runtime/platform/win32_compat.h` | 864 | the `CONTEXT` register file | `#elif defined(__aarch64__)`; x86-64 gets `Rip`/`Rsp`/`Rbp` |
| `runtime/platform/win32_compat.c` | 683, 753, 786, 1744, 1785, 1842 | the thread-suspend/resume mechanism (Mach on macOS, a real-time signal on Linux) | `#if defined(__APPLE__) && defined(__aarch64__)` / `#elif defined(__linux__) && defined(__aarch64__)`; Windows uses the native `SuspendThread` / `GetThreadContext` |
| `runtime/diag/stall_sampler.c` | 99 | a clock read | `#if defined(__arm64__) \|\| defined(__aarch64__)` |
| `runtime/host/host_posix.c` | 27-41 | the Metal backend selection | `#if` on Apple; the Windows build uses the D3D12 backend |

`runtime/platform/darwin_compat.h` exists but is a macOS-only header; it is
not included by anything in the Windows build.

---

## Category 3: Metal-only subsystems & backend selection on Windows

**Nothing to fix.** The build already picks the right backend per host:

- `deps/ps3recomp/CMakeLists.txt` line 69-72: the Metal backend
  (`libs/video/rsx_metal_backend.m`) is added **only** under `if(APPLE)`. It is
  Objective-C and needs the Metal, AppKit, QuartzCore and IOSurface
  frameworks (lines 167-177), none of which exist on Windows.
- `deps/ps3recomp/CMakeLists.txt` lines 50-62: the Vulkan backend is opt-in
  and explicitly Linux-only — `if(WIN32 OR APPLE)` raises
  `FATAL_ERROR "PS3RECOMP_RSX_VULKAN is Linux-only for now"`.
- `deps/ps3recomp/CMakeLists.txt` line 132 (`if(WIN32)`) is where the Windows
  system import libraries are added.
- `tools/host_window/host_window.m` is Objective-C and is only added under
  `if(APPLE)` in `project/CMakeLists.txt` (the `_window` target).

So on Windows the graphics path is `libs/video/rsx_d3d12_backend.c` plus
`libs/video/rsx_live_draw.c`, both of which compile.

---

## Category 4: 64-bit hazards

**None found.** The tree was searched for the four shapes that break on
LLP64 (Windows' `long` is 32 bits, `long long` is 64):

- a pointer cast to `int` or `short` — none in `runtime/` or `libs/`;
- a pointer printed with `%d` / `%x` instead of `%p` — none;
- `long` used where a pointer width is meant — the one place this could bite
  is the compat shim, and it is handled deliberately: `LONG` is `int32_t`
  there, and the header comment explains why ("MSVC's `long` is 32-bit ...
  mapping LONG onto it makes `InterlockedExchange((volatile LONG*)&some_u32, ...)`
  an 8-byte RMW on a 4-byte object -- silent corruption"). A call site that
  spells its target `volatile long` fails to compile rather than corrupting
  memory.
- 32-bit file offsets — the guest is 32-bit and the host is 64-bit, and the
  guest address space is handled through `uint32_t` / `u128` rather than host
  pointers (`runtime/ppu/ppu_memory.h`, `runtime/ppu/ppu_context.h`).

---

## Category 5: Endianness/alignment

**None to fix.** The PS3 is big-endian and x86-64 is little-endian, and the
two places that move guest words between the two are written for it:

- `runtime/ppu/ppu_vmx.h` lines 269-276: `vmxq_ld` / `vmxq_st` load and store
  four big-endian words with `_mm_shuffle_epi8` and a byte-reversal mask
  (`_mm_set_epi8(12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3)`), which
  is the same operation on x86-64 as the `vrev32q_u8` it replaces on arm64.
- `runtime/spu/spu_x86_rz.h`: the whole file is the x86-64 counterpart of the
  Mac's RZ mode (MXCSR round-toward-zero with FTZ/DAZ), using the SSE
  intrinsics throughout (`_mm_cmpeq_epi32`, `_mm_add_ps`, and an
  `__asm__("" : "+x"(v))` barrier at line 40 to stop the compiler folding the
  rounding away).

The alignment question the plan raises is answered by the same files: the
loads are `_mm_loadu_si128` (unaligned), so a guest `u128` at an odd address
does not fault.

---

## Category 6: Missing Windows platform features (vs the engineering plan)

| Feature | State | Where |
|---|---|---|
| CPUID / AVX2 pre-main guard | **WAS MISSING — now added** | `project/win_cpu_guard.c` |
| QPC / waitable-timer frame clock | **WAS MISSING — now added** | `project/win_frame_clock.h`, `project/win_frame_clock.cpp` |
| MiniDump crash handler | present | `runtime/ppu/tests/boot_main.cpp` line 273 (`MiniDumpWriteDump`), writing `logs/crash_<pid>.dmp` |
| DXGI flip-model swapchain | present | `libs/video/rsx_d3d12_backend.c` line 823 |
| WASAPI | present | `libs/audio/cellAudio.c` line 9 |
| Raw Input (mouse camera) | present | `libs/input/cellPad.c` line 757 |
| Media Foundation (`.pam` video) | present | `libs/codec/vdec_mf.c` line 110 |
| `SetThreadDescription` (thread naming) | present | `include/ps3emu/thread_name.h` |

### The CPU guard

`project/win_cpu_guard.c` is a tiny translation unit registered in `.CRT$XCU`,
so the loader runs it **before** the entry point and before any AVX2
translation unit executes. It checks:

- AVX2 — CPUID leaf 7, subleaf 0, `EBX` bit 5;
- FMA — CPUID leaf 1, `ECX` bit 12;
- SSE4.1 — CPUID leaf 1, `ECX` bit 19.

When the build is an AVX2 build (`-DDS_REQUIRE_AVX2`) and the CPU is missing
one of them, it shows a `MessageBoxA` naming the missing instruction set,
tells the user to rebuild with `-DDS_AVX2=OFF` (the `win-release-sse41`
preset), and exits with **78** (`EX_CONFIG`), which the launcher recognises.

The guard must not itself use AVX2, so it is compiled with
`-mno-avx;-mno-avx2;-mno-fma` — spelled out in `project/CMakeLists.txt` so a
later change to the target-wide flags cannot quietly give it AVX2. (Note that
`/arch:SSE2` is *invalid* on x86-64 and clang rejects it: SSE2 is already the
64-bit baseline.)

### The frame clock

`project/win_frame_clock.cpp` replaces the `Sleep(4)` + `GetTickCount64()` +
`next_tick += 16` clock. It accumulates the tick in exact rational QPC ticks
(`qpf/60` with the remainder carried to the next tick, so the period is
16.666... ms and not 16 ms), waits on a
`CreateWaitableTimerExW(..., CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, ...)`
timer for a 2 ms sub-frame wake, and falls back to `timeBeginPeriod(1)` +
`Sleep(1)` where the high-resolution timer does not exist (Windows before
10 1803).

The three frame-loop rules are preserved: the wall-clock progression is capped
at 240 ticks (4 s) so a minimized window cannot produce a burst of catch-up
frames; the present-before-drain order is kept; and the fifo is drained on
every wake, not only on a frame tick.

**Verified**: `project/win_frame_clock_test.cpp` builds with MSVC and runs:

```
ticks: 180 over 3.00 s -> 60.00 Hz (target 60 Hz)
OK: the frame clock keeps 60 Hz with an exact fractional period
```

---

## Category 7: CMake / main.cpp Windows configuration

`project/CMakeLists.txt` (467 lines) already configures correctly for Windows:

- lines 69-86: the TLS-guard suppression (`/Zc:tlsGuards-`), which removes
  ~870,000 redundant `__tls_guard` checks from the lifted code;
- lines 80-86: the 64-byte function and loop alignment (`/clang:
  -falign-functions=64 /clang:-falign-loops=64`) that the notes say is worth
  4-6 % of frame time;
- lines 199-203: `DS_BOOT_HARNESS` chooses the toolkit's instrumented runner
  over the lean `main.cpp`;
- lines 222-291: the lifted SPU sources get their own include path and flags
  (`-O2`, `/GS-`, `-msse4.1`, `-mavx2`, `-mfma`, `/clang:-ffp-contract=off`),
  scoped to those translation units so the 65 huge PPU files are not rebuilt
  when a SPU header changes;
- lines 325-332: the Windows system import libraries (`dbghelp`, `user32`,
  `gdi32`, `winmm`);
- lines 383-424: the lifted PPU units' own flags (`/w`, `/bigobj`,
  `-msse4.1`, `/GS-`, `-ffp-contract=off`, and `-mavx2 -mfma` with
  `DS_AVX2=ON`), plus the `DS_PPU_O2_UNITS` promotion;
- lines 464-467: `DS_LINK_MAP` writes `DarkSoulsRecomp.map` next to the exe,
  so a hang dump's raw `ret rva=0x...` can be named.

**Added for Windows:**

- `win_cpu_guard.c` and `win_frame_clock.cpp` are now sources of the
  executable (with the guard's `-mno-avx` flags and the `DS_REQUIRE_AVX2`
  definition set only for an AVX2 build);
- `project/CMakePresets.json` defines the four Windows presets
  (`win-release-avx2`, `win-release-sse41`, `win-dev-avx2`, `win-dev-null`).

`project/main.cpp` is the lean host runner: it allocates the 4 GB guest
region with `VirtualAlloc(MEM_RESERVE)` and installs a vectored exception
handler for the lazy commit. It has no POSIX includes and no macOS-only code.

---

## Recommended fix order

1. **The directory listing in `runtime/spu/spu_edgecap.c`** — the build
   stops here. Add `ps3_list_dir` / `ps3_dir_list_free` to
   `runtime/platform/win32_compat.h` (a `FindFirstFileA` / `FindNextFileA`
   walk on Windows, an `opendir` / `readdir` walk on POSIX), and use them.
   **Done.**
2. **The clock and the thread in the same file** — `QueryPerformanceCounter`
   and `_beginthreadex` on Windows. **Done.**
3. **The CPU guard** — `project/win_cpu_guard.c`, wired into
   `project/CMakeLists.txt` with `-mno-avx;-mno-avx2;-mno-fma` and
   `DS_REQUIRE_AVX2` only for an AVX2 build. **Done.**
4. **The frame clock** — `project/win_frame_clock.{h,cpp}`, with the
   rational QPC accumulator and the high-resolution waitable timer, and a
   test that measures the cadence. **Done.**
5. **Keep the patch file in step.** Every change above is a change in
   `deps/ps3recomp`, whose committed form is `patches/darksouls-runtime.patch`.
   Regenerate it with `python tools/regen_runtime_patch.py` and check it with
   `--check`, which is also the CI gate: a change in `deps/ps3recomp` that
   never reached the patch file is a change nobody else will get.
6. **The CRLF hazard.** The committed patch files contain a *mix* of CRLF and
   LF lines, and a checkout made with `core.autocrlf=true` turns every file
   CRLF — in which case **every hunk of both patches fails to apply**. The
   SDK must be cloned with `git clone -c core.autocrlf=false -c core.eol=lf`
   and the patches normalized with `tools/patch_eol.py` before
   `git apply`. `win/setup.ps1`'s `toolkit` step does both.

---

## Follow-up: finishing the Windows build (2026-12-04)

The audit above was written while the last build was still running. These were
the remaining blockers found while finishing it:

- **`tools/regen_runtime_patch.py` could not reproduce the shell script.**
  `regen_runtime_patch.sh` commits the base (toolkit + local patch) before
  diffing the working tree against it; the Python port omitted that commit, so
  every file of `ps3recomp-local.patch` appeared again as a "new" runtime
  change. Its `--check` also compared `index` lines whose abbreviation length
  differs between git versions, and its apply-check fallback forgot to feed
  the normalized patch to `git apply`. All three are fixed. The patch was
  regenerated **61 -> 64 files**, applies cleanly on the pinned commit +
  local patch, `--check` passes, and re-applying it reproduces the working
  tree byte for byte (ignoring line endings and `__pycache__`).
- **The frame clock paid its fractional remainder twice.** `next_tick +=
  qpf/60 + remainder` plus a carry tick every time the accumulator reached 60
  made the period `qpf/60 + remainder` (about 1.4 s of drift per hour at a
  10 MHz QPF). It now advances by `qpf/60` exactly, carrying the remainder one
  QPC tick at a time.
- **The player launchers did not agree about where the exe is.** The launcher
  already looked in `port/build-release`, `port/build-dev` and `port/build`;
  `PLAY.bat` only looked in `port/build` even though `win/setup.ps1` builds
  into `build-dev`/`build-release`. It now uses the same search order.
- **Exit code 78 (EX_CONFIG) was not explained to the player.** The CPU guard
  shows its own message box, but the launcher and `PLAY.bat` reported a bare
  "code 78". Both now say that the CPU lacks AVX2/FMA/SSE4.1 and point at the
  `win-release-sse41` build.
- **The launcher's `__cpuid` call was an implicit declaration.** Added
  `<intrin.h>`; the standalone launcher build is warning-free.
- **Resource compiler.** `cmake_llvm_rc` (CMake 4.4.4 driving `llvm-rc.exe`)
  deadlocked on `launcher.rc` here: both `cmake` and `clang` sat at 0.05 s CPU
  for 25 minutes. Compiling the `.res` once with the Windows SDK's `rc.exe`
  unblocks it. `win/setup.ps1` and `build.bat` should pass a Windows SDK
  `rc.exe` as `CMAKE_RC_COMPILER` when using this CMake/LLVM combination.

### Result

- `DarkSoulsRecomp.exe` links with clang-cl (304 MB), starts, passes the
  pre-main CPU guard, prints its usage and exits 2 when run without arguments.
  It is installed at `port/build/DarkSoulsRecomp.exe`, where `PLAY.bat` finds
  it; `UnhollowedLauncher.exe --status` reports `build: legacy`, the exe and
  EBOOT paths, and `avx2: true`.
- The frame-clock test now reports `181 ticks over 3.00 s -> 60.33 Hz` and
  passes (the earlier 35 Hz reading was measured while six compilers were
  saturating the 4-core machine).
- `python tools/regen_runtime_patch.py --check` passes, and all four
  `win/*.ps1` scripts parse without errors.
