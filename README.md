# Unhollowed
### Dark Souls native port

**Unhollowed** is a static recompilation of the PS3 disc release of **Dark Souls** (BLUS-30782, v1.00) to native code with
[ps3recomp](https://github.com/sp00nznet/ps3recomp), sharing the runtime work done for
[demons-souls-recomp](https://github.com/timboat/demons-souls-recomp). Targets: **macOS (Apple Silicon, Metal)**,
Windows and Linux / Steam Deck from one tree.

Status: private while the macOS, Linux and Windows versions are finished. macOS plays into the Undead Asylum
(docs/MACOS.md). Windows plays too (docs/WINDOWS.md): new game with a name box, character creation, the
opening movie, the Undead Asylum at 60 fps with clean audio, saves and CONTINUE.

## Playing on Windows

Build with `build.bat` (docs/WINDOWS.md), then run **`PLAY.bat`**. Saves go to `saves\` in this folder; a
crash leaves `logs\last_run_err.txt` and `logs\crash_<pid>.dmp`.

Controls: an XInput controller, or keyboard + mouse:

| Action | Key | Action | Key |
|---|---|---|---|
| Move | W A S D | Camera | mouse (click the window to capture, F1 releases) or I J K L |
| Attack (R1) | left click | Block (L1) | right click |
| Strong attack (R2) | Shift | Parry (L2) | Ctrl |
| Roll / dash / back | Space | Interact / confirm | E |
| Two-hand | F | Use item | R |
| Lock on (R3) | Tab or middle click | L3 | C |
| Switch items / spells | arrow keys | START / SELECT | Enter / Backspace |
| Fullscreen | Alt+Enter or F11 | | |

Settings go in the environment before `PLAY.bat` (`DSR_60FPS=0` for the original 30 fps, `DSR_NAME`,
`DSR_GPU_WARM=0`, `DSR_MOVIES=0`); the top of `PLAY.bat` lists them.

## Install on a Mac (Apple silicon): one click

1. Download this repository (Code > Download ZIP) and unzip it where you want the game to live (not in
   Downloads; it needs about 15 GB).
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

## Bring your own disc

This repository contains **no game data, keys, EBOOT, lifted code or assets**, and never will. Everything is
produced locally from your own dump of the disc (Redump ISO, track CRC32 `928348b2`) and its disc key.
See [docs/NOTES.md](docs/NOTES.md) for the build recipe and [docs/PLAN.md](docs/PLAN.md) for the scoping.
