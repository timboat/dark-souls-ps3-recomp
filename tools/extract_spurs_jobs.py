#!/usr/bin/env python3
"""Copy the SPURS job binaries Dark Souls keeps inside its EBOOT into a miss directory.

SPURS jobs are raw code+data blobs, not ELFs, so extract_spu_images.py does not
see them; the runtime normally meets one as a dispatch MISS (SPU_DUMP_MISS dumps
it). The ones listed here live in the EBOOT at fixed addresses, so setup takes
them straight from EBOOT.elf, named the way SPU_DUMP_MISS names them
(spujob_<FNV-1a-64>_<size>.bin) for tools/lift_spurs_jobs.py.

    python tools/extract_spurs_jobs.py port/EBOOT.elf port/spu_miss
"""
import struct
import sys
from pathlib import Path

# (EBOOT vaddr, size, expected fingerprint, what)
JOBS = [
    (0x01675500, 44064, 0xF78892CDA94E44F0, "Edge Geometry job (EdgeGeometry_JobQueue)"),
]


def fnv1a64(b: bytes) -> int:
    h = 1469598103934665603
    for x in b:
        h = ((h ^ x) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


def main() -> int:
    elf_path, out_dir = Path(sys.argv[1]), Path(sys.argv[2])
    elf = elf_path.read_bytes()
    phoff = struct.unpack(">Q", elf[0x20:0x28])[0]
    phes, phnum = struct.unpack(">HH", elf[0x36:0x3A])
    segs = []
    for i in range(phnum):
        t, _fl, off, va, _pa, fsz = struct.unpack(">IIQQQQ", elf[phoff + i * phes: phoff + i * phes + 40])
        if t == 1:
            segs.append((va, off, fsz))
    out_dir.mkdir(parents=True, exist_ok=True)
    for va, size, fp, what in JOBS:
        seg = next((s for s in segs if s[0] <= va and va + size <= s[0] + s[2]), None)
        if not seg:
            print(f"extract_spurs_jobs: {what}: 0x{va:08X} not in the image", file=sys.stderr)
            return 1
        raw = elf[seg[1] + va - seg[0]: seg[1] + va - seg[0] + size]
        got = fnv1a64(raw)
        if got != fp:
            print(f"extract_spurs_jobs: {what}: fingerprint {got:016X}, expected {fp:016X}", file=sys.stderr)
            return 1
        (out_dir / f"spujob_{fp:016X}_{size}.bin").write_bytes(raw)
        print(f"  {what}: {size} bytes, fp {fp:016X}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
