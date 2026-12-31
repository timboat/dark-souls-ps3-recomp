/* edge_hand_68E8.inc -- Edge Geometry bit-field extract loop, SPU 0x68E8 (function 0x68E8, a self-loop), hand-written.
 * Wired into the lifted spu_func_000068E8 by tools/patch_lifted_hand68e8.py (DSR_EDGE_HAND=0 runs the lifted loop instead).
 * x86 only (AVX2); other builds keep the lifted loop.
 *
 * The loop is integer only: per iteration it extracts a 128-bit window from a packed bit stream, shifts four copies by loop-invariant
 * bit and byte counts, spreads them with variable shifts and invariant-control shuffles, and stores four quadwords.
 * The kernel runs every iteration but the last one, advances the three loop-carried registers (the two bit positions and the output
 * pointer), and leaves the last iteration to the lifted loop, so every live-out register is produced by the lifted statements.
 * Calls with fewer than E68_MIN iterations are left to the lifted loop whole (the setup would not pay).
 *
 * Exact by construction:
 *  - only lane 0 of the carried registers is used by an iteration (address, bit count, byte count, loop test); their other lanes are
 *    plain per-lane sums, rebuilt as "entry + n * delta" in wrapping 32-bit lanes.  All temporaries are written before they are read.
 *  - quadword bit shifts: in the host lane layout (lane k = SPU word k, word 0 most significant) a 128-bit shift by s = 0..7 is
 *    or(sll_epi32(a, s), byte-shifted srl_epi32(a, 32 - s)): x86 variable shifts give 0 for counts >= 32, so s = 0 needs no case.
 *  - quadword byte shifts: pshufb with a row of a constant table (host byte order, index ^ 3, 0x80 = zero).
 *  - word shifts: vpsllvd with the count & 0x3F (counts >= 32 give 0).
 *  - shuffles with loop-invariant controls, in host byte order: byte h is blendv(pshufb(a, k), pshufb(b, k), bit 4) with
 *    k = (c & 0x8F) ^ 3; the 110xxxxx / 111xxxxx selectors are or'ed in from a per-control constant.  Any control is handled.
 *  - LS addresses are masked as the helpers do; memory accesses keep their order (two loads, then four stores).
 * No MXCSR check (no float).  t[n] = register n. */
#if !defined(__AVX2__) || !defined(__SSE4_1__)
#error "edge_hand_68E8.inc needs -msse4.1 -mavx2"
#endif
#ifndef SPU_LS_NODIAG
#error "edge_hand_68E8.inc needs the Edge job unit's SPU_LS_NODIAG (its raw LS accesses omit the diagnostic gate)"
#endif
#ifndef E68_MIN
#define E68_MIN 5u
#endif
#define E68_M(a) ((a) & (SPU_LS_MASK & ~0xFu))
/* host-byte-order pshufb controls: quadword byte shift left by n (row n = 0..15) / right by n (row n = 0..31, >= 16: all zero) */
static const uint8_t e68_shl[16][16] __attribute__((aligned(16))) = {
    {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15},
    {7,0,1,2,11,4,5,6,15,8,9,10,128,12,13,14},
    {6,7,0,1,10,11,4,5,14,15,8,9,128,128,12,13},
    {5,6,7,0,9,10,11,4,13,14,15,8,128,128,128,12},
    {4,5,6,7,8,9,10,11,12,13,14,15,128,128,128,128},
    {11,4,5,6,15,8,9,10,128,12,13,14,128,128,128,128},
    {10,11,4,5,14,15,8,9,128,128,12,13,128,128,128,128},
    {9,10,11,4,13,14,15,8,128,128,128,12,128,128,128,128},
    {8,9,10,11,12,13,14,15,128,128,128,128,128,128,128,128},
    {15,8,9,10,128,12,13,14,128,128,128,128,128,128,128,128},
    {14,15,8,9,128,128,12,13,128,128,128,128,128,128,128,128},
    {13,14,15,8,128,128,128,12,128,128,128,128,128,128,128,128},
    {12,13,14,15,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,12,13,14,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,12,13,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,12,128,128,128,128,128,128,128,128,128,128,128,128}
};
static const uint8_t e68_shr[32][16] __attribute__((aligned(16))) = {
    {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15},
    {1,2,3,128,5,6,7,0,9,10,11,4,13,14,15,8},
    {2,3,128,128,6,7,0,1,10,11,4,5,14,15,8,9},
    {3,128,128,128,7,0,1,2,11,4,5,6,15,8,9,10},
    {128,128,128,128,0,1,2,3,4,5,6,7,8,9,10,11},
    {128,128,128,128,1,2,3,128,5,6,7,0,9,10,11,4},
    {128,128,128,128,2,3,128,128,6,7,0,1,10,11,4,5},
    {128,128,128,128,3,128,128,128,7,0,1,2,11,4,5,6},
    {128,128,128,128,128,128,128,128,0,1,2,3,4,5,6,7},
    {128,128,128,128,128,128,128,128,1,2,3,128,5,6,7,0},
    {128,128,128,128,128,128,128,128,2,3,128,128,6,7,0,1},
    {128,128,128,128,128,128,128,128,3,128,128,128,7,0,1,2},
    {128,128,128,128,128,128,128,128,128,128,128,128,0,1,2,3},
    {128,128,128,128,128,128,128,128,128,128,128,128,1,2,3,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,2,3,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,3,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128},
    {128,128,128,128,128,128,128,128,128,128,128,128,128,128,128,128}
};
static inline __attribute__((always_inline)) __m128i e68_rd(const uint8_t* ls, uint32_t a)
{ return spu__ls_swap(_mm_loadu_si128((const __m128i*)(ls + E68_M(a)))); }
static inline __attribute__((always_inline)) void e68_wr(uint8_t* ls, uint32_t a, __m128i v)
{ _mm_storeu_si128((__m128i*)(ls + E68_M(a)), spu__ls_swap(v)); }
/* spu_shlqbi(a, s), s = 0..7 given as the two shift counts (s, 32 - s) */
static inline __attribute__((always_inline)) __m128i e68_shlqbi(__m128i a, __m128i cs, __m128i c32s)
{ return _mm_or_si128(_mm_sll_epi32(a, cs), _mm_srli_si128(_mm_srl_epi32(a, c32s), 4)); }
/* spu_rotqmbi(a, b) with (0 - b) & 7 = s */
static inline __attribute__((always_inline)) __m128i e68_rotqmbi(__m128i a, __m128i cs, __m128i c32s)
{ return _mm_or_si128(_mm_srl_epi32(a, cs), _mm_slli_si128(_mm_sll_epi32(a, c32s), 4)); }
static inline __attribute__((always_inline)) __m128i e68_xl(u128 a) { return _mm_loadu_si128((const __m128i*)a._u32); }
static inline __attribute__((always_inline)) u128 e68_xs(__m128i v) { u128 r; _mm_storeu_si128((__m128i*)r._u32, v); return r; }
static inline __attribute__((always_inline)) u128 e68_add_lanes(u128 a, u128 d, uint32_t n)
{ u128 r; for (int i = 0; i < 4; i++) r._u32[i] = a._u32[i] + n * d._u32[i]; return r; }
static inline __attribute__((always_inline)) u128 e68_add_const(u128 a, uint32_t d)
{ u128 r; for (int i = 0; i < 4; i++) r._u32[i] = a._u32[i] + d; return r; }
static inline __attribute__((always_inline)) __m128i e68_shufb(__m128i a, __m128i b, __m128i k, __m128i g, __m128i sp, const int SP)
{
    const __m128i r = _mm_blendv_epi8(_mm_shuffle_epi8(a, k), _mm_shuffle_epi8(b, k), g);
    return SP ? _mm_or_si128(r, sp) : r;
}
/* the lean iterations; returns the number run (n) */
static inline __attribute__((always_inline)) uint32_t e68_lean(uint8_t* const ls, u128* t, const int SP,
    const __m128i k[8], const __m128i g[8], const __m128i sp[8])
{
    const uint32_t c23 = t[23]._u32[0], c24 = t[24]._u32[0], c25 = t[25]._u32[0];
    const __m128i m19 = e68_xl(t[19]);
    const __m128i v17 = _mm_and_si128(e68_xl(t[17]), _mm_set1_epi32(0x3F)), v18 = _mm_and_si128(e68_xl(t[18]), _mm_set1_epi32(0x3F)),
                  v21 = _mm_and_si128(e68_xl(t[21]), _mm_set1_epi32(0x3F));
    /* rotqmbi counts (0 - r) & 7 for r30, r33, r32, r31 -> r13, r42, r12, r14; rotqmby rows (0 - r) & 31 for r26, r29, r28, r27 */
    __m128i qc[4], qn[4], yb[4];
    const int bi[4] = { 30, 33, 32, 31 }, by[4] = { 26, 29, 28, 27 };
    for (int i = 0; i < 4; i++) {
        const uint32_t s = (0u - t[bi[i]]._u32[0]) & 7u;
        qc[i] = _mm_cvtsi32_si128((int)s); qn[i] = _mm_cvtsi32_si128((int)(32u - s));
        yb[i] = _mm_load_si128((const __m128i*)e68_shr[(0u - t[by[i]]._u32[0]) & 31u]);
    }
    uint32_t a16 = t[16]._u32[0], a22 = t[22]._u32[0], a20 = t[20]._u32[0], n = 0;
    for (;;) {
        const uint32_t nx = a16 + c23;
        if ((int32_t)c24 <= (int32_t)nx) break;                       /* r57 = cgt(r24, r16 + r23) is 0: this is the last iteration */
        const uint32_t u1 = a16 >> 3, u2 = a22 >> 3;
        const __m128i A = e68_rd(ls, c25 + u1), B = e68_rd(ls, c25 + u2);
        const uint32_t sb = a16 & 7u, sr = (0u - (a16 - 128u)) & 7u;
        const __m128i x47 = e68_shlqbi(A, _mm_cvtsi32_si128((int)sb), _mm_cvtsi32_si128((int)(32u - sb)));
        const __m128i x45 = _mm_shuffle_epi8(x47, _mm_load_si128((const __m128i*)e68_shl[u1 & 15u]));
        const __m128i x53 = e68_rotqmbi(B, _mm_cvtsi32_si128((int)sr), _mm_cvtsi32_si128((int)(32u - sr)));
        const uint32_t r54 = (((a16 & 127u) - 121u) >> 3);
        const __m128i x44 = _mm_shuffle_epi8(x53, _mm_load_si128((const __m128i*)e68_shr[(0u - r54) & 31u]));
        const __m128i x43 = _mm_or_si128(x44, x45);
        const __m128i r6 = _mm_shuffle_epi8(e68_rotqmbi(x43, qc[0], qn[0]), yb[0]);
        const __m128i r11 = _mm_shuffle_epi8(e68_rotqmbi(x43, qc[1], qn[1]), yb[1]);
        const __m128i r10 = _mm_shuffle_epi8(e68_rotqmbi(x43, qc[2], qn[2]), yb[2]);
        const __m128i r4 = _mm_shuffle_epi8(e68_rotqmbi(x43, qc[3], qn[3]), yb[3]);
        /* controls: k[0..7] = r35 r41 r39 r37 r40 r38 r36 r34 */
        const __m128i y0 = e68_shufb(r6,  _mm_sllv_epi32(r6, v17),  k[0], g[0], sp[0], SP);
        const __m128i y1 = e68_shufb(r11, _mm_sllv_epi32(r11, v17), k[1], g[1], sp[1], SP);
        const __m128i y2 = e68_shufb(r10, _mm_sllv_epi32(r10, v17), k[2], g[2], sp[2], SP);
        const __m128i y3 = e68_shufb(r4,  _mm_sllv_epi32(r4, v17),  k[3], g[3], sp[3], SP);
        const __m128i y4 = e68_shufb(_mm_sllv_epi32(r11, v21), _mm_sllv_epi32(r11, v18), k[4], g[4], sp[4], SP);
        const __m128i y5 = e68_shufb(_mm_sllv_epi32(r10, v21), _mm_sllv_epi32(r10, v18), k[5], g[5], sp[5], SP);
        const __m128i y6 = e68_shufb(_mm_sllv_epi32(r4, v21),  _mm_sllv_epi32(r4, v18),  k[6], g[6], sp[6], SP);
        const __m128i y7 = e68_shufb(_mm_sllv_epi32(r6, v21),  _mm_sllv_epi32(r6, v18),  k[7], g[7], sp[7], SP);
        e68_wr(ls, a20 + 0x0,  _mm_and_si128(_mm_or_si128(y1, y4), m19));
        e68_wr(ls, a20 + 0x10, _mm_and_si128(_mm_or_si128(y2, y5), m19));
        e68_wr(ls, a20 + 0x20, _mm_and_si128(_mm_or_si128(y3, y6), m19));
        e68_wr(ls, a20 + 0x30, _mm_and_si128(_mm_or_si128(y0, y7), m19));
        a16 = nx; a22 += c23; a20 += 64u; n++;
    }
    return n;
}
/* returns 0 (t untouched) when the lifted loop must run all of it, else runs all iterations but the last and updates t[16], t[20], t[22] */
static int __attribute__((noinline)) edge_hand_68E8(uint8_t* const ls, u128* t)
{
    /* the loop test of the first E68_MIN - 1 iterations: with one of them failing, the call is shorter than E68_MIN */
    for (uint32_t j = 1; j < E68_MIN; j++)
        if ((int32_t)t[24]._u32[0] <= (int32_t)(t[16]._u32[0] + j * t[23]._u32[0])) return 0;
    __m128i k[8], g[8], sp[8];
    const int ci[8] = { 35, 41, 39, 37, 40, 38, 36, 34 };
    int anysp = 0;
    const __m128i m8f = _mm_set1_epi8((char)0x8F), m3 = _mm_set1_epi8(3), me0 = _mm_set1_epi8((char)0xE0), mc0 = _mm_set1_epi8((char)0xC0);
    for (int i = 0; i < 8; i++) {
        const __m128i cv = e68_xl(t[ci[i]]);
        k[i] = _mm_xor_si128(_mm_and_si128(cv, m8f), m3);
        g[i] = _mm_slli_epi16(cv, 3);
        const __m128i hi = _mm_and_si128(cv, me0);
        sp[i] = _mm_or_si128(_mm_cmpeq_epi8(hi, mc0), _mm_and_si128(_mm_cmpeq_epi8(hi, me0), _mm_set1_epi8((char)0x80)));
        anysp |= _mm_movemask_epi8(_mm_cmpeq_epi8(sp[i], _mm_setzero_si128())) != 0xFFFF;
    }
    const uint32_t n = anysp ? e68_lean(ls, t, 1, k, g, sp) : e68_lean(ls, t, 0, k, g, sp);
    t[16] = e68_add_lanes(t[16], t[23], n); t[22] = e68_add_lanes(t[22], t[23], n); t[20] = e68_add_const(t[20], 64u * n);
    return 1;
}
