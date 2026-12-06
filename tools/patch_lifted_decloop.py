#!/usr/bin/env python3
"""Decrementer delay loops: one wait of the PS3's length instead of N emulated decrementer reads.

Edge Geometry, FMOD's mixer and four other SPU images back off with the loop

    loc_X:  ai    rA, rA, 1          ctx->gpr[A] = spu_ai(ctx->gpr[A], 1);
            rdch  rB, $ch8           ctx->gpr[B] = spu_rdch(ctx, SPU_RdDec);
            ceq   rC, rA, rD         ctx->gpr[C] = spu_ceq(ctx->gpr[A], ctx->gpr[D]);
            brz   rC, loc_X          if (ctx->gpr[C]._u32[0] == 0) goto loc_X;

(Edge: rA counts 0 -> 2400 between polls of a busy resource). The value read is only the clock: the loop is a
delay. On a PS3 it takes ~2.5 ns an iteration (~6 us for Edge's 2400); here every read is a channel dispatch,
QueryPerformanceCounter and two 64-bit divides, ~40 ns: ~100 us a backoff, so a waiting Edge worker saw its
resource free up to ~90 us late, and the loop was ~14% of the Edge workers' time at Firelink (2026-12-05).

The patched loop computes the iteration count k = (rD - rA) mod 2^32 (word 0, as brz tests it); for
1 <= k <= 2^20 it calls spu_dec_delay(ctx, k - 1) (the runtime waits k - 1 iterations' worth, DSR_DECLOOP_NS10
tenths of a ns each, default 25), then leaves the registers as the loop would: rA + k in every word (ai adds to
all four), rB = one real decrementer read (the last one), rC = ceq(rA, rD). Any other k runs the original loop.
DSR_DECLOOP=0 makes spu_dec_delay do the k - 1 reads itself (the old cost, for A/B).

Run on every lifted SPU source after the overlays are lifted (tools/lift_all.py does). Idempotent.

    python tools/patch_lifted_decloop.py port/spu
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_decloop */"
LOOP = re.compile(
    r"^(?P<label>loc_[0-9A-F]+):\n"
    r"(?P<ind>[ \t]+)ctx->gpr\[(?P<a>\d+)\] = spu_ai\(ctx->gpr\[(?P=a)\], 1\);\n"
    r"[ \t]+ctx->gpr\[(?P<b>\d+)\] = spu_rdch\(ctx, SPU_RdDec\);\n"
    r"[ \t]+ctx->gpr\[(?P<c>\d+)\] = spu_ceq\(ctx->gpr\[(?P=a)\], ctx->gpr\[(?P<d>\d+)\]\);\n"
    r"[ \t]+if \(ctx->gpr\[(?P=c)\]\._u32\[0\] == 0\) goto (?P=label);\n",
    re.M)


def patch(m: re.Match) -> str:
    L, i = m.group("label"), m.group("ind")
    a, b, c, d = (m.group(k) for k in "abcd")
    # the registers must be distinct for the closed form to equal the loop
    if len({a, b, c, d}) != 4:
        return m.group(0)
    return (
        f"{L}:\n"
        f"{i}{{ {MARK} const uint32_t dl_k = ctx->gpr[{d}]._u32[0] - ctx->gpr[{a}]._u32[0];\n"
        f"{i}  if (dl_k != 0u && dl_k <= 0x100000u) {{\n"
        f"{i}    extern void spu_dec_delay(spu_context*, uint32_t);\n"
        f"{i}    spu_dec_delay(ctx, dl_k - 1u);\n"
        f"{i}    for (int dl_w = 0; dl_w < 4; dl_w++) ctx->gpr[{a}]._u32[dl_w] += dl_k;\n"
        f"{i}    ctx->gpr[{b}] = spu_rdch(ctx, SPU_RdDec);\n"
        f"{i}    ctx->gpr[{c}] = spu_ceq(ctx->gpr[{a}], ctx->gpr[{d}]);\n"
        f"{i}    goto {L}_decloop_done;\n"
        f"{i}  }} }}\n"
        f"{L}_decloop_body:\n"
        f"{i}ctx->gpr[{a}] = spu_ai(ctx->gpr[{a}], 1);\n"
        f"{i}ctx->gpr[{b}] = spu_rdch(ctx, SPU_RdDec);\n"
        f"{i}ctx->gpr[{c}] = spu_ceq(ctx->gpr[{a}], ctx->gpr[{d}]);\n"
        f"{i}if (ctx->gpr[{c}]._u32[0] == 0) goto {L}_decloop_body;\n"
        f"{L}_decloop_done:;\n")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    root = Path(sys.argv[1])
    files = [root] if root.is_file() else sorted(root.glob("*/spu_recomp.c"))
    total = 0
    for f in files:
        raw = f.read_bytes()
        if MARK.encode() in raw or b"SPU_RdDec" not in raw:
            continue
        crlf = b"\r\n" in raw
        text = raw.decode("utf-8", errors="surrogateescape").replace("\r\n", "\n")
        new, n = LOOP.subn(patch, text)
        n = new.count(MARK)
        if not n:
            continue
        if crlf:
            new = new.replace("\n", "\r\n")
        f.write_bytes(new.encode("utf-8", errors="surrogateescape"))
        print(f"patch_lifted_decloop: {f}: {n} loop(s)")
        total += n
    print(f"patch_lifted_decloop: {total} loop(s) patched")
    return 0


if __name__ == "__main__":
    sys.exit(main())
