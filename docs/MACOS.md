# Dark Souls on macOS (Apple silicon)

Native arm64 build drawn by ps3recomp's Metal backend, built on the Mac from your own disc. Status:
**playable into the Undead Asylum** on an M2 Pro (character creation, opening movie, first area, HUD,
movement and menus). 30 fps (the game's cap) in the Asylum; early: choppy audio, the first boot to the title takes
~40 s and the first area load a few minutes. Character name: `DSR_NAME=<name>` (default "Chosen"; the
on-screen keyboard is answered automatically).

Experimental 60 fps: `DSR_60FPS=1 mac/play.sh` (the RPCS3 unlock patch, in the lifted code). 60 fps in light
views, but busy ones (the cell corridor) run ~27 fps because Edge geometry on two worker threads is the limit,
and the game can freeze when it first enters gameplay (about 2 runs in 5). Keep the default 30 fps to play;
docs/NOTES.md has the details.

## What you need

- An Apple silicon Mac, about 15 GB free (game files ~5 GB, the lift + build ~2 GB, your disc image).
- Apple's command-line tools: `xcode-select --install`
- Homebrew packages: `brew install cmake ninja sdl2 glslang spirv-cross ffmpeg python@3.12`
- Your Dark Souls disc image (Redump `.iso`, BLUS-30782 v1.00, CRC32 `928348b2`) and its disc key: a `.dkey`
  file next to the image, or `DSR_KEY=<32 hex digits>`.

## Optional files from the Windows PC (your own copies, never committed)

- `dev_flash/sys/external/flashMP3.pic` (and `flashATRAC.pic`): PS3 firmware codecs FMOD loads. Put them at
  `dev_flash/sys/external/` in the repo folder. Without them the game runs but its MP3 music codec is missing.
- `port/spu_lsovl_db/`: the FMOD DSP plugins already identified on Windows (see NOTES "Choppy audio"). Copy
  the folder over before `mac/setup.sh` and the lift step builds them in; without it the Mac collects its own
  with `DSR_DIAG=1` (below).

## Build

```sh
git clone https://github.com/timboat/dark-souls-recomp.git && cd dark-souls-recomp
chmod +x mac/*.sh
DSR_ISO="/path/to/Dark Souls (USA) (En,Fr,Es).iso" mac/setup.sh
```

Steps: deps, venv, game, decrypt, toolkit, lift, build. Run it again after an error and it continues; run a
single step with `mac/setup.sh build` etc. The first build compiles ~80k recompiled functions: expect
20-40 minutes on an M2 Pro.

## Play

```sh
mac/play.sh
```

Logs: `logs/last_run_err.txt`. Useful settings: `DSR_SIZE=1920x1080`, `DSR_SECONDS=90` (test run),
`PAD_SCRIPT="48:0x8,52:0x8"` (scripted START presses).

## Audio bring-up loop (choppy music)

```sh
DSR_DIAG=1 DSR_SECONDS=90 mac/play.sh      # dumps LS for runtime-loaded FMOD plugins, prints audio stats
mac/setup.sh lift build                    # lifts the new dumps at their LS address, rebuilds
```

`AUDIO_RATE` lines report the share of silent audio blocks every 5 s; `unlifted-code entries` is how often
FMOD's plugins still run in the SPU interpreter. Both should fall with each round.
