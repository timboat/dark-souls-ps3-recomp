# Unhollowed on macOS (Apple silicon)

Native arm64 build drawn by ps3recomp's Metal backend, built on the Mac from your own disc. Status:
**playable into the Undead Asylum** on an M2 Pro (character creation, opening movie, first area, HUD,
movement and menus). 30 fps (the game's cap) in the Asylum; audio is continuous once the FMOD plugins are lifted
and dev_flash is in place (below); the first boot to the title takes
~40 s and the first area load a few minutes. Character name: `DSR_NAME=<name>` (default "Chosen"; the
on-screen keyboard is answered automatically).

60 fps by default (the RPCS3 unlock patch, in the lifted code, with 6 Edge geometry threads): 60 in most areas on an M2 Pro (Asylum,
Depths, Darkroot, Sen's, Anor Londo standing, the Catacombs, Archives...), 50-55 in the heaviest views (Blighttown, the
Burg, Izalith, the Asylum courtyard); it keeps about 8 cores busy. `DSR_60FPS=0 mac/play.sh` runs the game's own 30 fps
cap, lighter on the CPU. docs/NOTES.md has the details.

Controllers: any pad SDL knows, wired or Bluetooth (pair it in System Settings first) -- Xbox, DualShock 4 and
DualSense included, checked with an Xbox Series X pad. It works while the game window is in the background, can be
plugged in or reconnected mid-game, and up to four are read (the game uses the first). Buttons map to their PS3
namesakes (A = cross, B = circle, X = square, Y = triangle, Menu = start, View = select, triggers = L2/R2);
a `[controller]` section in mac/input.toml remaps them. Keyboard and mouse keep working alongside.

## What you need

- An Apple silicon Mac, about 15 GB free (game files ~5 GB, the lift + build ~2 GB, your disc image).
- Apple's command-line tools: `xcode-select --install`
- Homebrew packages: `brew install cmake ninja sdl2 glslang spirv-cross ffmpeg python@3.12`
- Your Dark Souls disc image (Redump `.iso`, BLUS-30782 v1.00, CRC32 `928348b2`) and its disc key: a `.dkey`
  file next to the image, or `DSR_KEY=<32 hex digits>`.

## Optional files from the Windows PC (your own copies, never committed)

- `dev_flash/sys/external/flashMP3.pic` (and `flashATRAC.pic`): PS3 firmware codecs FMOD loads. Put them at
  `dev_flash/sys/external/` in the repo folder. Without them the game runs but its MP3 music codec is missing.
  On the Mac alone: the disc carries its firmware (`PS3_UPDATE/PS3UPDAT.PUP`, 3.70); install that PUP in RPCS3
  (`rpcs3 --installfw <PUP>`) and copy RPCS3's `dev_flash/` (~/Library/Application Support/rpcs3/dev_flash) here.
- FMOD's SPU plugins (and the dev_flash MP3/ATRAC codecs) are now lifted once from their ELFs,
  position-independent (`spu_lifter --pic`, 2026-11-25), so they run wherever FMOD loads them: no
  `port/spu_lsovl_db/` copy is needed. That folder only adds callback entries found in LS dumps (`DSR_DIAG=1`).

## Build

```sh
git clone https://github.com/timboat/unhollowed.git && cd unhollowed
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
