# Unhollowed
### Dark Souls native port

**Unhollowed** is a static recompilation of the PS3 disc release of **Dark Souls** (BLUS-30782, v1.00) to native code with
[ps3recomp](https://github.com/sp00nznet/ps3recomp), sharing the runtime work done for
[demons-souls-recomp](https://github.com/timboat/demons-souls-recomp). Targets: **macOS (Apple Silicon, Metal)**,
Windows and Linux / Steam Deck from one tree.

Status: private while the macOS, Linux and Windows versions are finished. macOS plays into the Undead Asylum
(docs/MACOS.md); Windows boots to the title screen and menus.

## Bring your own disc

This repository contains **no game data, keys, EBOOT, lifted code or assets**, and never will. Everything is
produced locally from your own dump of the disc (Redump ISO, track CRC32 `928348b2`) and its disc key.
See [docs/NOTES.md](docs/NOTES.md) for the build recipe and [docs/PLAN.md](docs/PLAN.md) for the scoping.
