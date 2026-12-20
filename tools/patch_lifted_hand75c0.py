#!/usr/bin/env python3
"""Wire tools/native/edge_hand_75C0.inc into the lifted Edge job (BLUS30782 v1.00): the attribute dequantisation loop of
spu_func_000075C0 (3 quadwords in, 8 shufb, 8 cuflt(x,155), 8 fma(f, scale, bias), 8 quadwords out; ~9% of the job).

The lifted loop (label loc_000075C0 .. its back edge `if (r75._u32[0] != 0) goto loc_000075C0;`) is kept as it is (the fallback,
and DSR_EDGE_HAND=0) and gets, right after its label, a call of the hand kernel that runs the whole loop and jumps past it
(loc_000075C0_x). Registers go through a temporary array in the kernel's layout: r12..r24 in, r14 r15 r16 r45..r75 out.
The kernel is x86 only: the include, the switch and the call are inside `#if defined(__AVX2__) && defined(__FMA__) &&
defined(__SSE4_1__)`, so the Mac (arm64) and other builds keep the lifted loop untouched.

Skips (with a warning) unless the lifted loop is statement for statement the one the kernel was written for (a fingerprint of its 42 statements:
no game code is kept in the repository). Idempotent. Run after patch_lifted_outline.py:

    python tools/patch_lifted_hand75c0.py port/spu/job_F78892CDA94E44F0/spu_recomp.c
"""
import hashlib
import sys
from pathlib import Path

MARK = "/* patch_lifted_hand75c0 */"
FN = "void job_F78892CDA94E44F0_spu_func_000075C0(spu_context* ctx) {"
IN = list(range(12, 25))
OUT_REGS = [14, 15, 16] + list(range(45, 76))
BODY_SHA = "739f96cdea971aeca7d495b11d690a3f51a9dd0d021929ab6d5d1611acc4fb68"   # sha256 of the 42 stripped statements, joined by \n
GUARD = "#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)"


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_hand75c0: already applied")
        return 0
    inc = (Path(__file__).resolve().parent / "native" / "edge_hand_75C0.inc").read_text()
    i = text.find("\n" + FN + "\n")
    if i < 0:
        print("WARNING patch_lifted_hand75c0: spu_func_000075C0 not found -- a different lift?")
        return 0   # an optimisation only: the lifted loop stays
    i += 1
    lines = text[i:].split("\n")
    jl = next((k for k, l in enumerate(lines) if l.strip() == "loc_000075C0:"), None)
    el = next((k for k in range(jl or 0, (jl or 0) + 80) if lines[k].strip() == "if (r75._u32[0] != 0) goto loc_000075C0;"), None)
    if jl is None or el is None:
        print("WARNING patch_lifted_hand75c0: the loop of spu_func_000075C0 has a different shape -- not patched")
        return 0   # an optimisation only: the lifted loop stays
    body = [l.strip() for l in lines[jl + 1:el]]
    if len(body) != 42 or hashlib.sha256("\n".join(body).encode()).hexdigest() != BODY_SHA:
        print("WARNING patch_lifted_hand75c0: the lifted loop is not the one the kernel was written for (%d statements) -- not patched" % len(body))
        return 0   # an optimisation only: the lifted loop stays
    ins = " ".join(f"t_[{k}] = r{r};" for k, r in enumerate(IN))
    outs = " ".join(f"r{r} = t_[{(r - 12) if r < 45 else (r - 32)}];" for r in OUT_REGS)
    call = (GUARD + "\n"
            f"        if (__builtin_expect(g_edge_hand_75c0, 1)) {{ u128 t_[44]; {ins} edge_hand_75C0(ctx, rg_ls, t_); {outs} goto loc_000075C0_x; }} {MARK}\n"
            "#endif")
    lines[jl] = lines[jl] + "\n" + call
    lines[el] = lines[el] + "\nloc_000075C0_x: ;"
    pre = (GUARD + "\n"
           "#include <stdlib.h>\n"
           "static int g_edge_hand_75c0 = 1;   /* DSR_EDGE_HAND=0: the lifted loop instead (A/B) */\n"
           "__attribute__((constructor)) static void edge_hand_75c0_init(void) {\n"
           "    const char* e = getenv(\"DSR_EDGE_HAND\"); if (e && e[0] == '0') g_edge_hand_75c0 = 0; }\n"
           "/* tools/native/edge_hand_75C0.inc */\n" + inc + "\n#endif\n")
    src.write_text(text[:i] + pre + "\n".join(lines))
    print("patch_lifted_hand75c0: spu_func_000075C0: hand kernel hooked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
