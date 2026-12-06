#!/usr/bin/env python3
"""Check tools/patch_lifted_decloop.py's closed form against the loop it replaces.

Builds one C program holding a sample loop twice -- as lifted, and as the tool rewrites it -- with reference SPU
semantics (ai adds to all four words, ceq per word) and a decrementer stub that counts reads and returns a new
value each time. spu_dec_delay is the DSR_DECLOOP=0 form (k reads). For random starting registers (all four
words), iteration counts 1..3000, k near 2^20 on both sides of the closed form's limit, and the loop's own
register numbering: the same registers after, the same number of reads and the same last value read.

    python tools/test_patch_lifted_decloop.py        (needs clang on PATH; on Windows run from a VS x64 prompt)
"""
import os, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import patch_lifted_decloop as P

LOOP = """loc_000006C0:
        ctx->gpr[4] = spu_ai(ctx->gpr[4], 1);
        ctx->gpr[3] = spu_rdch(ctx, SPU_RdDec);
        ctx->gpr[79] = spu_ceq(ctx->gpr[4], ctx->gpr[5]);
        if (ctx->gpr[79]._u32[0] == 0) goto loc_000006C0;
"""
patched, n = P.LOOP.subn(P.patch, LOOP)
assert n == 1 and P.MARK in patched, "the tool did not rewrite the sample loop"

C = r"""
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef struct { uint32_t _u32[4]; } u128;
typedef struct { u128 gpr[128]; } spu_context;
#define SPU_RdDec 8
static uint32_t g_dec = 0x12345678u; static uint64_t g_reads;
static u128 spu_rdch(spu_context* ctx, int ch) { (void)ctx; (void)ch; u128 r = {{0,0,0,0}}; r._u32[0] = g_dec -= 7u; g_reads++; return r; }
static u128 spu_ai(u128 a, int32_t imm) { for (int i = 0; i < 4; i++) a._u32[i] += (uint32_t)imm; return a; }
static u128 spu_ceq(u128 a, u128 b) { u128 r; for (int i = 0; i < 4; i++) r._u32[i] = a._u32[i] == b._u32[i] ? ~0u : 0u; return r; }
void spu_dec_delay(spu_context* ctx, uint32_t k) { for (uint32_t i = 0; i < k; i++) (void)spu_rdch(ctx, SPU_RdDec); }
static void orig(spu_context* ctx) {
@ORIG@
}
static void fast(spu_context* ctx) {
@FAST@
}
static uint64_t rng = 0x2545F4914F6CDD1Dull;
static uint32_t rnd(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (uint32_t)rng; }
int main(void) {
    int fails = 0, cases = 0;
    const uint32_t big[] = { 1u, 2u, 2400u, (1u << 20) - 1u, 1u << 20, (1u << 20) + 1u, (1u << 20) + 77u };
    for (int t = 0; t < 4000; t++) {
        spu_context a, b;
        for (int r = 0; r < 128; r++) for (int w = 0; w < 4; w++) a.gpr[r]._u32[w] = rnd();
        const uint32_t k = t < 7 ? big[t] : 1u + rnd() % 3000u;
        a.gpr[5]._u32[0] = a.gpr[4]._u32[0] + k;           /* brz tests word 0 */
        memcpy(&b, &a, sizeof a);
        g_dec = 0x12345678u; g_reads = 0; orig(&a); const uint64_t ra = g_reads; const uint32_t da = g_dec;
        g_dec = 0x12345678u; g_reads = 0; fast(&b); const uint64_t rb = g_reads; const uint32_t db = g_dec;
        cases++;
        if (memcmp(&a, &b, sizeof a) || ra != rb || da != db) {
            if (++fails <= 10) printf("FAIL k=%u: reads %llu vs %llu\n", k, (unsigned long long)ra, (unsigned long long)rb);
        }
    }
    printf("test_patch_lifted_decloop: %d cases, %d failure(s)\n", cases, fails);
    return fails != 0;
}
"""
src = C.replace("@ORIG@", LOOP).replace("@FAST@", patched)
d = tempfile.mkdtemp()
c, exe = os.path.join(d, "t.c"), os.path.join(d, "t.exe" if os.name == "nt" else "t")
open(c, "w").write(src)
subprocess.run(["clang", "-O2", "-Wno-unused-label", "-o", exe, c], check=True)
sys.exit(subprocess.run([exe]).returncode)
