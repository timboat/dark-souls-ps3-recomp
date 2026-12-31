#!/usr/bin/env python3
"""Wire tools/native/edge_hand_68E8.inc into the lifted Edge job (BLUS30782 v1.00): the bit-field extract loop of spu_func_000068E8.

The lifted loop is left exactly as it is (the fallback, and DSR_EDGE_HAND=0).  The hook sits just before the loop's label (the back
edge jumps to the label, so the hook runs once per call): the kernel runs every iteration but the last one and updates the three
loop-carried registers; the lifted loop then runs the last iteration and leaves.  The kernel is x86 only: the include, the switch and
the call are inside `#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)`, as for the other hand kernels.

Skips (with a warning) unless the lifted loop is statement for statement the one the kernel was written for (a fingerprint: no game
code is kept in the repository).  Idempotent.  Run after patch_lifted_regions.py:

    python tools/patch_lifted_hand68e8.py port/spu/job_F78892CDA94E44F0/spu_recomp.c
"""
import hashlib
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_hand68e8 */"
FN = "void job_F78892CDA94E44F0_spu_func_000068E8(spu_context* ctx) {"
LAB = "rg_000068E8_loc_000068E8"
BACK_RE = r"if \(r\d+\._u32\[0\] != 0\) goto %s;" % LAB
IN = list(range(16, 42))
OUT_REGS = [16, 20, 22]
NSTMT = 64      # lines between the label and the back edge (63 statements + 1 nop comment)
BODY_SHA = "5a0f10db5e75aaa8f7a11cc77492f510aed1eed9475debc1f793b09fe34e0ab8"   # sha256 of the stripped body lines joined by \n
GUARD = "#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)"


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_hand68e8: already applied")
        return 0
    inc = (Path(__file__).resolve().parent / "native" / "edge_hand_68E8.inc").read_text()
    i = text.find("\n" + FN + "\n")
    if i < 0:
        print("WARNING patch_lifted_hand68e8: spu_func_000068E8 not found -- a different lift?")
        return 0   # an optimisation only: the lifted loop stays
    i += 1
    lines = text[i:].split("\n")
    jl = next((k for k, l in enumerate(lines[:80]) if l.strip() == LAB + ":"), None)
    el = next((k for k in range(jl or 0, (jl or 0) + 200) if re.fullmatch(BACK_RE, lines[k].strip())), None)
    if jl is None or el is None:
        print("WARNING patch_lifted_hand68e8: the loop of spu_func_000068E8 has a different shape -- not patched")
        return 0
    body = [l.strip() for l in lines[jl + 1:el]]
    if len(body) != NSTMT or hashlib.sha256("\n".join(body).encode()).hexdigest() != BODY_SHA:
        print("WARNING patch_lifted_hand68e8: the lifted loop is not the one the kernel was written for (%d lines) -- not patched" % len(body))
        return 0   # an optimisation only: the lifted loop stays
    ins = " ".join(f"t_[{r}] = r{r};" for r in IN)
    outs = " ".join(f"r{r} = t_[{r}];" for r in OUT_REGS)
    call = (GUARD + "\n"
            f"        if (__builtin_expect(g_edge_hand_68e8, 1)) {{ u128 t_[80]; {ins} if (edge_hand_68E8(rg_ls, t_)) {{ {outs} }} }} {MARK}\n"
            "#endif")
    lines[jl] = call + "\n" + lines[jl]
    pre = (GUARD + "\n"
           "#include <stdlib.h>\n"
           "static int g_edge_hand_68e8 = 1;   /* DSR_EDGE_HAND=0: the lifted loop instead (A/B) */\n"
           "__attribute__((constructor)) static void edge_hand_68e8_init(void) {\n"
           "    const char* e = getenv(\"DSR_EDGE_HAND\"); if (e && e[0] == '0') g_edge_hand_68e8 = 0; }\n"
           "/* tools/native/edge_hand_68E8.inc */\n" + inc + "\n#endif\n")
    src.write_text(text[:i] + pre + "\n".join(lines))
    print("patch_lifted_hand68e8: spu_func_000068E8: hand kernel hooked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
