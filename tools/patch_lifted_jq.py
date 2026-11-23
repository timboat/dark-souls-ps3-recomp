#!/usr/bin/env python3
"""Point the dispatcher's lifted libspurs_jq SPU push/sync at the runtime's HLE.

SpursTaskCommandDispatcher (SPU image spu_0001_at_01670300) pushes every Edge
Geometry job through libspurs_jq's SPU-side port push (0x122B0) and then syncs the
port (0x12500). The job queue is firmware nothing here implements, so those calls
dropped every job (docs/NOTES.md, "Edge Geometry holes"). This rewrites the two
lifted bodies to call ds_jq_spu_push / ds_jq_spu_sync (libs/spurs/cellSpursJq.c in
patches/darksouls-runtime.patch), which run the job on the jm2 staging path.

    python tools/patch_lifted_jq.py port/spu        # after the SPU lift; idempotent
"""
import re
import sys
from pathlib import Path

IMAGE = "spu_0001_at_01670300"
HOOKS = {"000122B0": "ds_jq_spu_push", "00012500": "ds_jq_spu_sync"}
MARK = "/* patch_lifted_jq */"


def main() -> int:
    spu_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu")
    src = spu_dir / IMAGE / "spu_recomp.c"
    if not src.is_file():
        print(f"patch_lifted_jq: {src} not found", file=sys.stderr)
        return 1
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_jq: already applied")
        return 0
    for addr, hook in HOOKS.items():
        name = f"{IMAGE}_spu_func_{addr}"
        pat = re.compile(r"^void " + name + r"\(spu_context\* ctx\) \{\n.*?^\}\n", re.S | re.M)
        if not pat.search(text):
            print(f"patch_lifted_jq: {name} not found (different lift?)", file=sys.stderr)
            return 1
        body = f"void {name}(spu_context* ctx) {{ {MARK}\n        {hook}(ctx);\n}}\n"
        text = pat.sub(lambda _m, b=body: b, text, count=1)
    decl = "".join(f"extern void {h}(spu_context* ctx);\n" for h in HOOKS.values())
    first_fn = re.search(r"^void ", text, re.M)
    text = text[: first_fn.start()] + MARK + "\n" + decl + "\n" + text[first_fn.start():]
    src.write_text(text)
    print("patch_lifted_jq: dispatcher job queue push/sync -> runtime HLE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
