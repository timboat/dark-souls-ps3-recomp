# Unhollowed
### Dark Souls (PS3) native port for macOS and Windows

**Unhollowed** (Dark Souls PS3 Recomp) is a static recompilation of the PS3 disc release of **Dark Souls** (BLUS-30782, v1.00) to native arm64 code with
[ps3recomp](https://github.com/sp00nznet/ps3recomp), sharing the runtime work done for
[demons-souls-recomp](https://github.com/timboat/demons-souls-recomp).

**macOS and Windows.** The macOS release is a native build for Apple silicon Macs (Metal), where it matters most:
RPCS3 has to go through MoltenVK there and falls to 30-48 fps in the heavy areas (table below). **Windows** has a
working build too (Direct3D 12): it builds from your disc with one double-click (`SETUP.bat`, below).
**Linux is coming soon**, and an Android build after that.

**Game version:** the US disc release (BLUS-30782), v1.00, only. Support for the game's updates, and for the
other regions' disc releases, is planned. The Artorias of the Abyss DLC
doesn't work yet, but is planned to be added.

Status: early release (0.1). Every area tested runs, from the Undead Asylum to the Kiln of the First Flame, at 60 fps on an
M2 Pro (docs/MACOS.md). Nobody has beaten the game on it yet; this will be updated once a full playthrough
confirms it can be completed.

## Why a native port? Frame rates against RPCS3

The same MacBook Pro (M2 Pro, 10 cores), the same disc, standing at the same spot in each area, 20 s averages.
RPCS3 is v0.0.43 (macOS arm64, Vulkan through MoltenVK) with its own "Unlock FPS" patch for this game, tested
twice: with its default settings, and with the settings the RPCS3 wiki recommends for Dark Souls (Write Color
Buffers, Accurate RSX reservation access, Asynchronous Texture Streaming; ZCULL "Approximate", because the
wiki's "Relaxed" hangs RPCS3 on a Mac). Both run at the game's 1280x720 with a 60 fps target.

| Area | Unhollowed | RPCS3, wiki settings | RPCS3, defaults |
|---|---|---|---|
| Blighttown | **59.7** | 47.8 | 35.2 |
| Undead Burg | **58.0** | 39.8 | 28.8 |
| Demon Ruins / Lost Izalith | **56.8** | 40.6 | 27.2 |
| Anor Londo | **60.0** | 60.0 | 47.4 |
| Firelink Shrine | **60.0** | 50.5 | 34.8 |
| Kiln of the First Flame | **57.5** | 36.8 | 28.1 |

The table is from 2026-11-24; later rounds hold the Burg, Izalith and Kiln views at the 60 fps cap (40 s
averages 59.9 / 60.0 / 60.0, docs/NOTES.md "Fifth round" onward). Up to 1.6x RPCS3's best on the heaviest views, and it can render above the console's resolution (1.5x to 3x)
with the game's own post-processing intact. An emulator translates the PS3's PPU and six SPUs while the game
runs; here they were turned into native arm64 code ahead of time (the SPU geometry jobs that are the bulk of
the work run as NEON code), and the GPU commands go straight to Metal. How it got there: docs/NOTES.md
("Blighttown to 60", "Against RPCS3").

## Install on a Mac (Apple silicon): one click

1. Download **`Unhollowed-v<version>-macOS.zip`** from the
   [latest release](https://github.com/timboat/dark-souls-ps3-recomp/releases/latest) (no game files: the launcher,
   tools and build scripts). Unzip it where you want the game to live (not in Downloads; it needs about 15 GB).
2. Double-click **Unhollowed.app** in that folder. The first time, macOS blocks it because it is not notarized:
   on macOS 15, open **System Settings > Privacy & Security** and click **Open Anyway**; on macOS 14 and earlier,
   right-click the app and choose **Open**.
3. Drop your **Dark Souls (USA)** disc image on the window (the Redump `.iso`, or the `.zip` it came in). Keep its
   `.dkey` file next to it, or paste the disc key. Click **Install**.
4. The app installs what is missing (Apple's command-line tools, Homebrew and its packages; it asks first), then
   builds the game from your disc. The first install takes about 20 to 40 minutes. Then click **PLAY**.

Everything else (the PS3 firmware's audio codecs, the decryption keys, the toolkit) comes from your disc or is
downloaded during the install. The terminal way is the same thing: `DSR_ISO=<your .iso> mac/install.sh`, then
`mac/play.sh`. Details: [mac/installer/README.md](mac/installer/README.md) and [docs/MACOS.md](docs/MACOS.md).

## Windows (early): build it from your disc

1. Install the build tools once: **Visual Studio 2022** (the free Community edition or the Build Tools) with
   *Desktop development with C++* and *C++ CMake tools*, **LLVM** (`winget install LLVM.LLVM`), **Git**
   (`winget install Git.Git`) and **Python 3.12** (`winget install Python.Python.3.12`).
2. Download this repository (Code > Download ZIP, or `git clone`) to a folder with about 20 GB free.
3. Double-click **`SETUP.bat`** and choose your **Dark Souls (USA)** disc image (the Redump `.iso`, with its
   `.dkey` next to it if the image is encrypted). It extracts the game, takes the audio codecs from the disc's
   own firmware update, decrypts the EBOOT, fetches and patches the toolkit, lifts the game's code and builds it.
   The first run takes a while (mostly the compile); running it again continues where it stopped.
4. **`UnhollowedLauncher.exe`** then appears next to it: resolution (1x to 4x), 60 or 30 fps, fullscreen,
   movies, **Controls...** (rebind every keyboard and mouse key; the button prompts in the game follow your keys,
   and show Xbox buttons when you play with an Xbox controller), **Picture...** (anti-aliasing: FXAA or SMAA,
   sharpening, vibrance, contrast, colour grades, vignette, film grain, texture filtering), and PLAY. Saves go to `saves\`; `PLAY.bat` starts the game without the launcher.

Windows plays through the Undead Asylum to Firelink Shrine on the developer's PCs (D3D12, 60 fps, character
shadows, fog gates); it has had far less play than the Mac build. Keyboard and mouse use the same keys as below
(Alt+Enter or F11 for fullscreen, F1 releases the mouse; in menus pointing at an item selects it, the left / right mouse buttons confirm / go
back and the wheel scrolls), and XInput controllers work. Details: [docs/WINDOWS.md](docs/WINDOWS.md).

Hitches or slowdowns on Windows: every run records its frame timing to `perf\`. Press **F8** right after a
hitch, then `python tools\perf_report.py` lists each hitch and what caused it.

## Reporting a problem

Right after the problem happens, make a report and attach the zip to a
[GitHub issue](https://github.com/timboat/dark-souls-ps3-recomp/issues/new):

- **Windows:** double-click **`REPORT.bat`**.
- **macOS:** **Report a problem** in Unhollowed.app, or double-click **`mac/report.command`**.

It writes `logs/report_<date>.zip`: the logs of your last two runs, crash dumps and crash reports, the two newest
hitch recordings with their summary (Windows), and your version and hardware. No saves, game files or keys go in,
and your user name, computer name and home folder are removed. A crash dump holds a little of the game's memory.

## Controls

Any controller macOS sees (Xbox, DualShock 4, DualSense, wired or Bluetooth) works; the buttons map to their PS3
namesakes. Keyboard and mouse work alongside it, and the launcher's **Controls...** window rebinds every key:

| Action | Key | Action | Key |
|---|---|---|---|
| Move | W A S D | Camera | mouse (click the window to capture it, Cmd or Esc releases it) or I J K L |
| Attack (R1) | left click | Block (L1) | right click |
| Strong attack (R2) | Shift | Parry (L2) | Control |
| Roll / dash / back | Space | Interact / confirm | E |
| Two-hand | F | Use item | R |
| Lock on (R3) | Tab or middle click | Switch items / spells | arrow keys or the wheel |
| START / SELECT | Return / Backspace | Fullscreen | Cmd+F |

## Bring your own disc

This repository contains **no game data, keys, EBOOT, lifted code or assets**, and never will. Everything is
produced locally from your own dump of the disc (Redump ISO, track CRC32 `928348b2`) and its disc key.
See [docs/NOTES.md](docs/NOTES.md) for the build recipe and [docs/PLAN.md](docs/PLAN.md) for the scoping.

## License

MIT ([LICENSE](LICENSE)) for this repository's own files. ps3recomp is MIT-licensed by its authors. Dark Souls
belongs to FromSoftware and Bandai Namco; none of its files are here, and you need your own copy of the game.
