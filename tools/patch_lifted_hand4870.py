#!/usr/bin/env python3
"""Wire tools/native/edge_hand_4870.inc into the lifted Edge job (BLUS30782 v1.00): the cull / classify loop of spu_func_00004870
(a self-loop of 78 statements, ~12% of the job; 4 quadword loads, 12 shufb, 20 fm/fma/fnms, 7 fcgt, fi, frest, 4 gbh, 4 stores).

HAND-OFF hook (the lifted loop is NOT replaced): at the loop label, before the lifted body, the kernel runs m >= 0 whole fast
iterations from the loop-carried registers (r5 r6 r7 r11 r12 r13 r22 r23 r24 r28 r29 r31 r46; everything else the body writes is dead
at the back edge), then the lifted body runs the next iteration (always the last one, or one the fast path declined), and its
back edge returns to the hook. So every register at exit is the lifted body's own. The invariants are prepared once per call.
DSR_EDGE_HAND=0 (or DSR_EDGE_HAND_4870=0) runs the lifted loop alone (A/B). x86 only: the include, the call and the state are inside
#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__), so the Mac (arm64) and other builds keep the lifted loop untouched.

Skips (with a warning) unless the lifted loop is statement for statement the one the kernel was written for (a sha256 fingerprint of
its 78 stripped statements: no game code is kept in the repository). Idempotent. Run after the other patchers (it does not depend
on them: it only touches spu_func_00004870's loop label):

    python tools/patch_lifted_hand4870.py port/spu/job_F78892CDA94E44F0/spu_recomp.c
"""
import hashlib
import sys
from pathlib import Path

MARK = "/* patch_lifted_hand4870 */"
FN = "void job_F78892CDA94E44F0_spu_func_00004870(spu_context* ctx) {"
LABEL = "rg_00004870_loc_00004870:"
BACK = "if (r19._u32[0] != 0) goto rg_00004870_loc_00004870;"
NSTMT = 78
BODY_SHA = "bb5f809c0dfff02353a49d6e1f0bbf895f741a20060b07632c4d636bad309b44"   # sha256 of the 78 stripped statements, joined by \n
CARRIED = [5, 6, 7, 11, 12, 13, 22, 23, 24, 28, 29, 31, 46]
INVARIANT = [25, 26, 27, 30, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80]
GUARD = "#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)"


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_hand4870: already applied")
        return 0
    inc = (Path(__file__).resolve().parent / "native" / "edge_hand_4870.inc").read_text()
    i = text.find("\n" + FN + "\n")
    if i < 0:
        print("WARNING patch_lifted_hand4870: spu_func_00004870 not found -- a different lift?")
        return 0   # an optimisation only: the lifted loop stays
    i += 1
    lines = text[i:].split("\n")
    jl = next((k for k in range(0, 40) if lines[k].strip() == LABEL), None)
    el = next((k for k in range((jl or 0), (jl or 0) + 120) if lines[k].strip() == BACK), None)
    if jl is None or el is None:
        print("WARNING patch_lifted_hand4870: the loop of spu_func_00004870 has a different shape -- not patched")
        return 0
    body = [l.strip() for l in lines[jl + 1:el]]
    if len(body) != NSTMT or hashlib.sha256("\n".join(body).encode()).hexdigest() != BODY_SHA:
        print("WARNING patch_lifted_hand4870: the lifted loop is not the one the kernel was written for (%d statements) -- not patched" % len(body))
        return 0
    decl = next((k for k in range(0, jl) if lines[k].strip() == "rg_00004870: ;"), None)
    if decl is None:
        print("WARNING patch_lifted_hand4870: the region entry label is missing -- not patched")
        return 0
    ins = " ".join(f"t_[{r}] = r{r};" for r in INVARIANT)
    cin = " ".join(f"c_[{r}] = r{r};" for r in CARRIED)
    cout = " ".join(f"r{r} = c_[{r}];" for r in CARRIED)
    state = (GUARD + "\n"
             "        e4870_inv E4870_; int e4870_st = 0; (void)E4870_; (void)e4870_st;   " + MARK + "\n"
             "#endif")
    hook = (GUARD + "\n"
            "        if (__builtin_expect(g_edge_hand_4870, 1)) {\n"
            f"            if (__builtin_expect(e4870_st == 0, 0)) {{ u128 t_[81]; {ins} e4870_st = (e4870_worth(r24) && e4870_prep(&E4870_, t_)) ? 1 : 2; }}\n"
            f"            if (e4870_st == 1) {{ u128 c_[81]; {cin} if (e4870_run(rg_ls, &E4870_, c_)) {{ {cout} }} if (E4870_.fails >= E4870_MAX_FAILS) e4870_st = 2; }}\n"
            "        }\n"
            "#endif")
    lines[decl] = state + "\n" + lines[decl]
    lines[jl] = lines[jl] + "\n" + hook
    pre = (GUARD + "\n"
           "#include <stdlib.h>\n"
           "static int g_edge_hand_4870 = 1;   /* DSR_EDGE_HAND=0 / DSR_EDGE_HAND_4870=0: the lifted loop alone (A/B) */\n"
           "__attribute__((constructor)) static void edge_hand_4870_init(void) {\n"
           "    const char* e = getenv(\"DSR_EDGE_HAND\"); if (e && e[0] == '0') g_edge_hand_4870 = 0;\n"
           "    e = getenv(\"DSR_EDGE_HAND_4870\"); if (e && e[0] == '0') g_edge_hand_4870 = 0; }\n"
           "/* tools/native/edge_hand_4870.inc */\n" + inc + "\n#endif\n")
    src.write_text(text[:i] + pre + "\n".join(lines))
    print("patch_lifted_hand4870: spu_func_00004870: hand-off kernel hooked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
