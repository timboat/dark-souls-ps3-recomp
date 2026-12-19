#!/usr/bin/env python3
"""Hitch recorder hook in the lifted Dark Souls code (BLUS30782 v1.00); the logic is project/ds_perf.cpp.

func_001423A0 / func_001423AC (the same code lifted twice) run once per game step and reads the step's frame time into f31 (0x001423E8, the site
tools/patch_lifted_fps.py rewrites). Right after it this calls ds_perf_step(f31): the perf log's step line,
F8 marks and the late-step stack sampler (docs/WINDOWS.md "Hitch recorder"). Run after patch_lifted_fps.py.
Idempotent.

    python tools/patch_lifted_perf.py port/recompiled
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_perf */"
FPS_LINE = "        if (ds_fps_unlock()) ctx->fpr[31] = ds_frame_dt(); else /* patch_lifted_fps */\n"
AFTER = "        ctx->fpr[1] = ctx->fpr[31];\n"
CALL = "        ds_perf_step(ctx->fpr[31]); " + MARK + "\n"
DECL = 'extern "C" void ds_perf_step(double dt);\n'


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "port/recompiled")
    sites = done = 0
    for f in sorted(root.glob("ppu_recomp_*.cpp")):
        text = f.read_text()
        if FPS_LINE not in text:
            continue
        # The site is lifted twice: func_001423A0 and func_001423AC (an entry 12 bytes in, the one the game
        # calls). Hook every copy.
        out, pos, changed = [], 0, 0
        while True:
            i = text.find(FPS_LINE, pos)
            if i < 0:
                break
            sites += 1
            j = text.find(AFTER, i)
            if j < 0 or j - i > 400:
                print(f"patch_lifted_perf: {f.name}: the frame-time site changed shape -- not patched")
                return 1
            j += len(AFTER)
            out.append(text[pos:j])
            if text.startswith(CALL, j):
                done += 1
            else:
                out.append(CALL); changed += 1
            pos = j
        out.append(text[pos:])
        if changed:
            text = "".join(out)
            if DECL not in text:
                first = re.search(r"^void ", text, re.M)
                text = text[:first.start()] + DECL + text[first.start():]
            f.write_text(text)
            print(f"patch_lifted_perf: {f.name}: step hook at {changed} site(s)")
    if not sites:
        print("patch_lifted_perf: the frame-time site (patch_lifted_fps) was not found -- run patch_lifted_fps.py first")
        return 1
    if done == sites:
        print(f"patch_lifted_perf: already hooked ({sites} sites)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
