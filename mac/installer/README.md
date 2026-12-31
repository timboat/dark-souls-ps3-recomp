# Unhollowed.app

The one-window installer and launcher for the macOS build. It is one file of plain AppKit (`Unhollowed.m`), and building it needs only Apple's command-line tools:

```sh
mac/installer/build.sh            # -> Unhollowed.app in the checkout's folder
mac/installer/build.sh <folder>   # -> <folder>/Unhollowed.app
```

The app holds nothing from the game. Its icon is drawn by its own code, and the app is ad-hoc signed.

## Opening it the first time (Gatekeeper)

The app is not notarized, so macOS refuses the first open of a downloaded copy ("Apple could not verify..."). An app you built yourself with `build.sh` opens without this.

- **macOS 15 (Sequoia) and later:** double-click Unhollowed.app and click **Done** in the warning. Then open **System Settings > Privacy & Security**, scroll down to "Unhollowed was blocked...", click **Open Anyway** and confirm with your password. Right-click > Open no longer skips the check on macOS 15.
- **macOS 14 (Sonoma) and earlier:** right-click (or Control-click) Unhollowed.app, choose **Open**, then click **Open** in the warning. If there is no Open button, use **System Settings > Privacy & Security > Open Anyway** as on macOS 15.

You only do this once.

**Move the app before opening it.** macOS runs a downloaded app that has not been moved from a temporary read-only copy (App Translocation). The app asks macOS where the original is and uses the checkout around it. If macOS cannot say, the window asks you to move the app instead. In Finder, drag Unhollowed.app into the Unhollowed folder it came with (or into Applications), then open it again. Simplest: unpack the download where you want the game to live (not in Downloads), and drag the app out of its folder and back in once before the first open.

## What it does

- **Not installed:** you drop or choose your disc image: a Redump `.iso`, the `.zip` it comes in, or an already decrypted `.iso`. The app reads the image to tell which it is (with `tools/iso_extract.py <image> status` once the checkout's `.venv` exists, else with the same check in the app). For an encrypted image it needs the disc key. It finds the `.dkey` next to the image by itself; otherwise you paste the 32 hex digits or choose the key file. A decrypted image needs no key. A `.zip` cannot be read without unpacking, so Install is allowed without a key. If `setup.sh` then stops with "need the disc key" (or "the disc key does not decrypt this image"), the app goes back to this screen and asks for the key. A dumped game folder (`PS3_GAME/`) is not supported yet, because `setup.sh` installs only from an image. The app says so when you drop a folder. The window checks Apple's command-line tools, Homebrew, the Homebrew packages (`cmake ninja sdl2 glslang spirv-cross ffmpeg python@3.12 git`) and the free disk space (about 15 GB, plus the size of the `.iso` when you give a `.zip`).
- **Install** goes through whatever is still missing, in this order, and asks you each time:
  - It runs `xcode-select --install` and waits for the tools.
  - It opens Terminal with Homebrew's official installer and waits for `brew`. Homebrew asks for your password there, and needs an administrator account.
  - After 20 minutes of waiting for either one, the window asks whether the installer window opened, and offers **Retry** (opens it again) next to **Stop**.
  - It runs `brew install` for the missing packages.
  - It runs `mac/install.sh` (or `mac/setup.sh` when there is no `install.sh`), passing `DSR_ISO` and `DSR_KEY`.
- The script's output is shown as a progress bar from its `==> <step>` lines (and ninja's `[n/m]` lines while it compiles), with the full log under "Show details". The log is also saved to `~/Library/Logs/Unhollowed/install.log`, with the previous run's log kept beside it as `install_prev.log`. If the install fails, the window shows the error in plain words with Copy log, Show log and Try again. Stopping the install, or quitting the app while it runs, loses nothing: the next run continues where this one stopped.
- **Where it installs:**
  - the checkout the app sits in, or the one next to it. A checkout is a folder with all of `mac/setup.sh`, `mac/play.sh`, `mac/install.sh`, `tools/iso_extract.py` and `tools/install_firmware.py`. Other ports with only `mac/setup.sh` and `mac/play.sh` are not taken for it.
  - otherwise, a clone of `https://github.com/timboat/dark-souls-ps3-recomp` (branch `main`) in `~/Library/Application Support/Unhollowed/src`.

  On that clone, Reinstall / Update runs `git pull --ff-only` first.
- **Your files are never deleted.** The app replaces its own clone folder only when an earlier clone did not finish, meaning the folder holds none of `game/`, `hdd0/`, `port/` or `gamedata/`. That replacement is a rename followed by a delete in the background. If that folder is missing some of its files but holds your game files or saves, the install stops and says what to do. A folder named with `UNHOLLOWED_ROOT` is never cloned into or deleted.
- **Free disk space** is the "Avail" figure `df` shows (purgeable space not counted), the same figure `mac/install.sh` checks.
- **Installed:** the window becomes the launcher, laid out like the Demon's Souls port's. At the top is a banner drawn from your own `game/PS3_GAME/PIC1.PNG` and `ICON0.PNG` (nothing from the game ships with the app). Below it are the play options, which PLAY passes to `mac/play.sh`:

  | Option | Choices | Environment |
  | --- | --- | --- |
  | Frame rate | 60 fps, 30 fps | `DSR_60FPS=1` / `0` |
  | Window | 1280 x 720, 1600 x 900, 1920 x 1080, 2560 x 1440 | `DSR_SIZE=<w>x<h>`, `PS3_WINDOW_MODE=windowed` |
  | | Fullscreen | `PS3_WINDOW_MODE=fullscreen` (Cmd+F in the game switches it) |
  | Resolution (internal) | 1x 1280 x 720, 1.5x 1920 x 1080, 2x 2560 x 1440, 3x 3840 x 2160 | `DSR_RES_SCALE=1` / `1.5` / `2` / `3` (play.sh exports it as `LD_RES_SCALE`) |
  | Play movies | on, off | off: `DSR_MOVIES=0`; on leaves play.sh's default (on when FFmpeg is found) |
  | Detailed log (slower) | on, off | `PS3_VERBOSE=1` / `0` |
  | Input | controller + keyboard and mouse, controller only, keyboard and mouse only | `PS3_INPUT_MODE=both` / `controller` / `keyboard` |
  | Name | the name a new character gets (letters, digits, spaces, up to 16) | `DSR_NAME` (`OSK_TEXT` is cleared so the name counts) |
  | Extra settings | `NAME=value` pairs separated by spaces | set as given, last, so they win |

  Every one of these is set or cleared on each Play, so a variable left over in your session does not change what the window shows.

  The buttons under PLAY:
  - **Check for updates.** In a git checkout with no edited files, the app runs `git fetch` for the branch's upstream and shows the new commits. If you agree, it runs `git pull --ff-only` and then `mac/install.sh` in the install view, with its progress bar. With edited files, local commits or no upstream, it tells you what to do instead and changes nothing.
  - **Report a problem.** Makes `logs/report_<date>.zip` and shows it in Finder, to attach to a GitHub issue. It runs `tools/make_report.py` (as `mac/report.command` does): the logs of the last two runs, the launcher's and the install's logs (big ones keep their start and end), macOS crash reports, and `system.txt` (version, patch hash, Mac, GPU, display, free disk, settings). No saves, game files or keys; your user name, the Mac's name and your home folder are replaced everywhere. Before the install has made its Python environment, the app makes a smaller zip itself (first and last 400 lines of each log, this Mac, the settings).
  - **Controls...** Opens the key rebinding window. Every action has two slots: click a slot, then press a key or mouse button for it. Right-click a slot to clear it, and Reset to defaults to go back to `mac/input.toml`'s keys. The keys are saved in settings.plist. Before every Play they are written to `cache/launcher_input.toml` (the format of `mac/input.toml`, with its `[mouse]` section copied as it is), which the game reads through `PS3_INPUT_MAP`.
  - **Folders.** Opens the game folder, the saves (`gamedata/dev_hdd0/home/00000001/savedata`), `hdd0/`, the logs folder, the last game log or the install log.

  The status line shows the Mac's chip, whether the game is ready, and the version (the branch and commit in a git checkout). **Reinstall / Update...** sits next to it and in the File menu.

  The app writes play.sh's output to `logs/launcher_play.txt`. The game's own log is `logs/last_run_err.txt`. If the game stops with an error, the app offers to make a report.

The app keeps its settings in `~/Library/Application Support/Unhollowed/settings.plist`: the options, the last disc image and its key.

## For tests

| Command or variable | What it does |
| --- | --- |
| `Unhollowed.app/Contents/MacOS/Unhollowed --status` | Prints the sources, the install state and the prerequisites it finds. |
| `... --snapshot <png> [--state notinstalled\|installing\|failed\|installed\|waiting] [--image <iso>]` | Draws the window into a PNG file and quits. `waiting` is the Homebrew wait after 20 minutes. |
| `... --snapshot-controls <png>` | Draws the Controls window into a PNG file and quits. |
| `... --print-play-env` | Prints the command PLAY would run and every variable it sets or clears, and what would block Play. It writes `cache/launcher_input.toml` as Play does, and starts nothing. |
| `... --report-only` | Makes the Report a problem zip and prints its path. |
| `... --check-updates [--no-fetch]` | Prints what Check for updates finds: the upstream, commits behind and ahead, and what it would offer. |
| `... --disc-status <image>` | Prints what the app reads from an image: `decrypted`, `encrypted`, `not-ps3` or `unknown` (a `.zip`). |
| `... --install --exit-after [--snapshot-end <png>]` | Clicks Install, then quits when the run ends: exit code 0 means installed. |
| `UNHOLLOWED_STEPS="deps venv"` | Passes steps to the script. |
| `UNHOLLOWED_TRACE=1` | Prints the progress on stdout. |
| `UNHOLLOWED_ROOT=<checkout>` | Uses that checkout. |
| `UNHOLLOWED_SETTINGS`, `UNHOLLOWED_LOG` | Move the settings file and the install log. |
| `UNHOLLOWED_REPO`, `UNHOLLOWED_BRANCH` | Set what is cloned when there is no checkout. |
| `UNHOLLOWED_SUPPORT=<dir>` | Use `<dir>` instead of `~/Library/Application Support/Unhollowed`; the managed clone goes to `<dir>/src`. |
| `UNHOLLOWED_APP_PATH=<path>` | Pretends the app is at `<path>`. Tests the checkout search; a path containing `/AppTranslocation/` tests the "move the app" message. |
