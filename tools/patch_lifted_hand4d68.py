#!/usr/bin/env python3
"""Wire tools/native/edge_hand_4D68.inc into the lifted Edge job (BLUS30782 v1.00): the vertex-stream decompression loop of
spu_func_00004D68 (software-pipelined: 18 LS loads, 29 shufb, 6 fma + 6 cflts(x,173), 4 fs, 3 stores; ~16% of the job).

The kernel runs every iteration of the loop except the last one (r31.w0 - 1 of them), keeps the 30 loop-carried registers in
vector registers, and hands them back; the lifted loop is left exactly as it is and runs the last iteration itself, so every
live-out register is produced by the lifted statements.  The hook sits right before the entry label `rg_00004D68: ;` (the
loop's own back edge jumps to the label, past the hook) and does nothing when the kernel declines (it returns 0 and leaves the
registers alone: MXCSR not RZ+FZ+DAZ, trip count < 2; DSR_EDGE_HAND=0 disables it for A/B).
The kernel is x86 only: the include and the hook are inside `#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)`.

Skips (with a warning) unless the lifted loop is statement for statement the one the kernel was written for (a fingerprint of its
140 statements: no game code is kept in the repository).  Idempotent.  Run after the other patchers (patch_lifted_zp.py: the loop
must already carry its spu_fnms_zp site):

    python tools/patch_lifted_hand4d68.py port/spu/job_F78892CDA94E44F0/spu_recomp.c [path/to/edge_hand_4D68.inc]
"""
import hashlib
import sys
from pathlib import Path

MARK = "/* patch_lifted_hand4d68 */"
FN = "void job_F78892CDA94E44F0_spu_func_00004D68(spu_context* ctx) {"
IN = [6, 9, 10, 11, 13, 14, 15, 16, 17, 18, 23, 24, 26, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46,
      49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 84]
OUT = [6, 9, 10, 11, 13, 14, 15, 16, 17, 18, 23, 24, 26, 30, 31, 32, 37, 39, 40, 41, 42, 44, 46, 51, 52, 54, 55, 56, 57, 65]
BODY_N = 140
BODY_SHA = "14cc8b2438ce4b0a143175cb324e0014ddabac95df112b8c5f0dd2afb3893bdf"   # sha256 of the stripped statements (no branch-hint comments), joined by \n
TAIL_SHA = "568ac3fc1abc21dc2a2bb9a40d133accad77c585865a3af134435a90f3e5a075"   # the two statements after the loop's exit label, the same way
GUARD = "#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)"


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_hand4d68: already applied")
        return 0
    incp = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(__file__).resolve().parent / "native" / "edge_hand_4D68.inc"
    inc = incp.read_text()
    i = text.find("\n" + FN + "\n")
    if i < 0:
        print("WARNING patch_lifted_hand4d68: spu_func_00004D68 not found -- a different lift?")
        return 0   # an optimisation only: the lifted loop stays
    i += 1
    lines = text[i:].split("\n")
    jl = next((k for k, l in enumerate(lines[:40]) if l.strip() == "rg_00004D68: ;"), None)
    el = next((k for k in range(jl or 0, (jl or 0) + 400) if lines[k].strip().startswith("if (r86._u32[0] != 0) {")), None)
    if jl is None or el is None:
        print("WARNING patch_lifted_hand4d68: the loop of spu_func_00004D68 has a different shape -- not patched")
        return 0
    body = [l.strip() for l in lines[jl + 1:el] if l.strip() and not l.strip().startswith("/* branch hint")]
    k60 = next((k for k in range(el, el + 6) if lines[k].strip() == "rg_00004D60: ;"), None)
    tail_ok = k60 is not None and hashlib.sha256("\n".join([lines[k60 + 1].strip(), lines[k60 + 2].strip()]).encode()).hexdigest() == TAIL_SHA and lines[k60 + 3].strip().startswith("{ { ctx->pc = 0x4D68;")
    if len(body) != BODY_N or hashlib.sha256("\n".join(body).encode()).hexdigest() != BODY_SHA or not tail_ok:
        print("WARNING patch_lifted_hand4d68: the lifted loop is not the one the kernel was written for (%d statements) -- not patched" % len(body))
        return 0
    ins = " ".join(f"t_[{r}] = r{r};" for r in IN)
    outs = " ".join(f"r{r} = t_[{r}];" for r in OUT)
    call = (GUARD + "\n"
            f"        if (__builtin_expect(g_edge_hand_4d68, 1)) {{ u128 t_[92]; {ins} if (edge_hand_4D68(ctx, rg_ls, t_)) {{ {outs} }} }} {MARK}\n"
            "#endif")
    lines[jl] = call + "\n" + lines[jl]
    pre = (GUARD + "\n"
           "#include <stdlib.h>\n"
           "static int g_edge_hand_4d68 = 1;   /* DSR_EDGE_HAND=0: the lifted loop instead (A/B) */\n"
           "__attribute__((constructor)) static void edge_hand_4d68_init(void) {\n"
           "    const char* e = getenv(\"DSR_EDGE_HAND\"); if (e && e[0] == '0') g_edge_hand_4d68 = 0; }\n"
           "/* tools/native/edge_hand_4D68.inc */\n" + inc + "\n#endif\n")
    src.write_text(text[:i] + pre + "\n".join(lines))
    print("patch_lifted_hand4d68: spu_func_00004D68: hand kernel hooked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
