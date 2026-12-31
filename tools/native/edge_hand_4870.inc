/* edge_hand_4870.inc -- Edge Geometry cull / classify loop, SPU 0x4870 (function 0x4870, a self-loop), hand-written fast iterations.
 * Wired into the lifted spu_func_00004870 by tools/patch_lifted_hand4870.py (DSR_EDGE_HAND=0 runs the lifted loop instead).
 * x86 only (AVX2 + FMA + SSE4.1); other builds keep the lifted loop.
 *
 * What the loop computes (one iteration, software pipelined across the back edge): four quadwords are loaded at
 * (r32/r34/r39/r33 + r5) (r5 = the loop counter, -64 * n .. 0), 12 shufb's with loop-invariant controls and a selb build the
 * vertex, 3 groups of fma's (the matrix rows) transform it, frest + fi + fnms + fma give the reciprocal of the previous w, 3 fm's
 * divide, 3 xor + 3 fma's give the screen position that the NEXT iteration compares (7 fcgt) against the bounds, the compare
 * masks are packed by shufb and gathered with 4 gbh into the four result words stored at (r65/r37/r36/r35 + r22), r22 += r31 and
 * r31 is permuted by r69.
 *
 * HAND-OFF DESIGN (different from edge_hand_75C0.inc: nothing of the lifted body is copied here).  The kernel is called at the top of
 * the lifted loop, runs m >= 0 whole iterations ("fast iterations") from the carried registers and leaves the lifted body to run
 * the next iteration, then the back edge returns to the kernel.  So the lifted statements themselves run the LAST iteration (the
 * exit state of every register is exactly theirs), any iteration the fast path declines, and the whole loop when the kernel is
 * off.  A fast iteration is only committed when it is provably the same as the lifted iteration:
 *  - the registers an iteration reads before it writes (the loop-carried set, computed by liveness over the 78 statements) are
 *    r5 r6 r7 r11 r12 r13 r22 r23 r24 r28 r29 r31 r46; r5/r24 are the counter (word 0 decides the exit; all lanes advance by 64 per
 *    iteration = spu_ai), the other eleven are vectors carried in registers; everything else the body writes is dead at the back edge
 *    and is not computed or written back (the lifted iteration that follows overwrites it before reading it);
 *  - the invariants (everything the body reads but never writes) are prepared once per function call: raw vectors, shufb controls
 *    as k = (c & 0x8F) ^ 3 in host byte order (no byte swap), and for two-operand shufb's the pair k1 = k | 0x80 where bit 4 of c is set, k2 = k | 0x80 where it is clear, the fcgt keys of the invariant operands, address words;
 *  - exactness of each statement: spu_shufb with no control byte >= 0xC0 (checked in the prep) is pshufb(a, k1) | pshufb(b, k2): byte h
 *    reads a[sel] when bit 4 is clear and b[sel] when it is set (the other pshufb yields 0 by its bit-7 rule), bit 7 set gives 0 from
 *    both: the library's own formula without its special-selector OR; spu_fcgt is the library's key compare with the
 *    invariant keys hoisted; fi / frest / gbh are the library functions; a / and / xor / selb / ai are the one-instruction forms;
 *    the 20 fm / fma / fnms ops are the library's lean forms with the checks merged: s = fma(x, y, z), r = s + 0, and one running
 *    max of |s| (bits) for the whole iteration: if every lane of every op is below FLT_MAX (0x7F7FFFFF) the library returns exactly
 *    r for each (spu_x86_rz.h: it only branches to the fix-up when |s| >= that limit), otherwise the iteration is not committed
 *    (nothing stored, the carried state untouched) and the lifted iteration runs it with the library calls;
 *  - the four LS stores come after the check, in the lifted order, after the four loads like in the lifted body; addresses are
 *    the helpers' own (a + b) & SPU_LS_MASK & ~0xF (wrapping handled, no guard needed);
 *  - the counter: r19 = r24 + 64 is the exit test, so with r24 word 0 = 0 mod 64 and n = (-r24w0) / 64 iterations left (2^26 if 0),
 *    the first n - 1 may be fast, the last one is the lifted one; a counter that is not a multiple of 64 is not handled at all;
 *  - MXCSR must be RZ + FTZ + DAZ (the Edge job's state; the lean fm / fma depend on it too), otherwise the kernel is off.
 * Register file passed as t[]: indexed by register number (u128 t[81]). */
#if !defined(__FMA__) || !defined(__AVX2__) || !defined(__SSE4_1__)
#error "the fast forms use the same FMA3 / AVX2 lean float path as spu_x86_rz.h: build with -msse4.1 -mavx2 -mfma"
#endif
#ifndef SPU_LS_NODIAG
#error "edge_hand_4870.inc needs the Edge job unit's SPU_LS_NODIAG (its raw LS accesses omit the diagnostic gate)"
#endif
#define E4870_MIN_ITERS 16   /* below this many iterations the once-per-call prep is not paid back (measured, bench in the notes) */
#define E4870_MAX_FAILS 4    /* float-check declines per call before the lifted loop is left alone */
#define H4870_M (SPU_LS_MASK & ~0xFu)
#define H4870_SIGN _mm_set1_epi32((int)0x80000000u)
#define H4870_ABS _mm_set1_epi32(0x7FFFFFFF)

#ifdef E4870_STATS
static long e4870_stat_fail;
#endif
typedef struct e4870_inv {
    __m128i v[81];       /* raw invariant vectors (those read as float / integer operands) */
    __m128i k[81];       /* shufb controls: (c & 0x8F) ^ 3 */
    __m128i k1[81];      /* shufb controls for operand a: k | (bit 4 of c ? 0x80 : 0)  (bytes taken from b read 0) */
    __m128i k2[81];      /* shufb controls for operand b: k | (bit 4 of c ? 0 : 0x80) */
    __m128i key[81];     /* fcgt keys of the invariant operands */
    uint32_t w[81];      /* word 0 of the address registers */
    int fails;           /* fast iterations declined by the float check in this call (the hook stops asking after E4870_MAX_FAILS) */
} e4870_inv;

static inline __attribute__((always_inline)) __m128i h4870_x(u128 a) { return _mm_loadu_si128((const __m128i*)a._u32); }
static inline __attribute__((always_inline)) u128 h4870_u(__m128i v) { u128 r; _mm_storeu_si128((__m128i*)r._u32, v); return r; }
static inline __attribute__((always_inline)) __m128 h4870_f(__m128i v) { return _mm_castsi128_ps(v); }
/* spu_fcgt's key (sse2 form of spu_helpers.h: spu__sse_key): sign-magnitude -> two's complement, denormals -> 0 */
static inline __attribute__((always_inline)) __m128i h4870_key(__m128i x)
{
    const __m128i neg = _mm_srai_epi32(x, 31);
    const __m128i m = _mm_and_si128(x, _mm_set1_epi32(0x7FFFFFFF));
    const __m128i den = _mm_cmpeq_epi32(_mm_and_si128(x, _mm_set1_epi32(0x7F800000)), _mm_setzero_si128());
    return _mm_sub_epi32(_mm_xor_si128(_mm_andnot_si128(den, m), neg), neg);
}
static inline __attribute__((always_inline)) __m128i h4870_ld(const uint8_t* ls, uint32_t a)
{
    return spu__ls_swap(_mm_loadu_si128((const __m128i*)(ls + (a & H4870_M))));
}
static inline __attribute__((always_inline)) void h4870_st(uint8_t* ls, uint32_t a, __m128i v)
{
    _mm_storeu_si128((__m128i*)(ls + (a & H4870_M)), spu__ls_swap(v));
}

/* once per function call: 1 = the fast iterations may be used (MXCSR RZ+FTZ+DAZ, no shufb control byte >= 0xC0) */
/* 1 when the call has enough iterations left to pay for e4870_prep (r24 = the counter register: word 0 counts up by 64 to 0) */
static inline int e4870_worth(u128 r24)
{
    const uint32_t w = r24._u32[0];
    return (w & 63u) == 0 && (((0u - w) >> 6) >= E4870_MIN_ITERS || w == 0);
}
static int e4870_prep(e4870_inv* E, const u128* t)
{
    E->fails = 0;
    if ((_mm_getcsr() & 0xE040u) != 0xE040u) return 0;
    const __m128i m0 = _mm_set1_epi8((char)0xC0), m8f = _mm_set1_epi8((char)0x8F), m03 = _mm_set1_epi8(3), m80 = _mm_set1_epi8((char)0x80);
    __m128i c; int bad = 0;
    c = h4870_x(t[25]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[25] = kk; E->k1[25] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[25] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[26]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[26] = kk; E->k1[26] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[26] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[27]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[27] = kk; E->k1[27] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[27] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[30]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[30] = kk; E->k1[30] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[30] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[38]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[38] = kk; E->k1[38] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[38] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[41]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[41] = kk; E->k1[41] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[41] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[68]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[68] = kk; E->k1[68] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[68] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[69]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[69] = kk; E->k1[69] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[69] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[74]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[74] = kk; E->k1[74] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[74] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[77]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[77] = kk; E->k1[77] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[77] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[79]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[79] = kk; E->k1[79] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[79] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    c = h4870_x(t[80]); bad |= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(c, m0), m0)); { const __m128i kk = _mm_xor_si128(_mm_and_si128(c, m8f), m03), gg = _mm_slli_epi16(c, 3); E->k[80] = kk; E->k1[80] = _mm_or_si128(kk, _mm_and_si128(gg, m80)); E->k2[80] = _mm_or_si128(kk, _mm_andnot_si128(gg, m80)); }
    if (bad) return 0;
    E->v[35] = h4870_x(t[35]);
    E->v[36] = h4870_x(t[36]);
    E->v[37] = h4870_x(t[37]);
    E->v[40] = h4870_x(t[40]);
    E->v[42] = h4870_x(t[42]);
    E->v[43] = h4870_x(t[43]);
    E->v[44] = h4870_x(t[44]);
    E->v[45] = h4870_x(t[45]);
    E->v[47] = h4870_x(t[47]);
    E->v[48] = h4870_x(t[48]);
    E->v[49] = h4870_x(t[49]);
    E->v[50] = h4870_x(t[50]);
    E->v[51] = h4870_x(t[51]);
    E->v[52] = h4870_x(t[52]);
    E->v[53] = h4870_x(t[53]);
    E->v[54] = h4870_x(t[54]);
    E->v[55] = h4870_x(t[55]);
    E->v[56] = h4870_x(t[56]);
    E->v[57] = h4870_x(t[57]);
    E->v[58] = h4870_x(t[58]);
    E->v[65] = h4870_x(t[65]);
    E->v[66] = h4870_x(t[66]);
    E->v[67] = h4870_x(t[67]);
    E->v[71] = h4870_x(t[71]);
    E->v[72] = h4870_x(t[72]);
    E->v[73] = h4870_x(t[73]);
    E->v[75] = h4870_x(t[75]);
    E->v[76] = h4870_x(t[76]);
    E->v[78] = h4870_x(t[78]);
    E->key[59] = h4870_key(h4870_x(t[59]));
    E->key[60] = h4870_key(h4870_x(t[60]));
    E->key[61] = h4870_key(h4870_x(t[61]));
    E->key[62] = h4870_key(h4870_x(t[62]));
    E->key[63] = h4870_key(h4870_x(t[63]));
    E->key[64] = h4870_key(h4870_x(t[64]));
    E->key[70] = h4870_key(h4870_x(t[70]));
    E->w[32] = t[32]._u32[0];
    E->w[33] = t[33]._u32[0];
    E->w[34] = t[34]._u32[0];
    E->w[35] = t[35]._u32[0];
    E->w[36] = t[36]._u32[0];
    E->w[37] = t[37]._u32[0];
    E->w[39] = t[39]._u32[0];
    E->w[65] = t[65]._u32[0];
    return 1;
}

/* runs m >= 0 fast iterations; t[] holds the carried registers (r5 r6 r7 r11 r12 r13 r22 r23 r24 r28 r29 r31 r46) in and out.
 * Returns m.  At least one iteration is always left for the lifted body. */
static int __attribute__((noinline)) e4870_run(uint8_t* const ls, e4870_inv* const E, u128* t)
{
    const uint32_t r24w = t[24]._u32[0];
    if (r24w & 63u) return 0;                                   /* the exit test would never fire: leave it to the lifted loop */
    uint32_t nrem = (0u - r24w) >> 6; if (nrem == 0) nrem = 1u << 26;
    if (nrem <= 1) return 0;
    const uint32_t m = nrem - 1;
    __m128i c6 = h4870_x(t[6]);
    __m128i c7 = h4870_x(t[7]);
    __m128i c11 = h4870_x(t[11]);
    __m128i c12 = h4870_x(t[12]);
    __m128i c13 = h4870_x(t[13]);
    __m128i c22 = h4870_x(t[22]);
    __m128i c23 = h4870_x(t[23]);
    __m128i c28 = h4870_x(t[28]);
    __m128i c29 = h4870_x(t[29]);
    __m128i c31 = h4870_x(t[31]);
    __m128i c46 = h4870_x(t[46]);
    const __m128 zero = _mm_setzero_ps();
    uint32_t b = t[5]._u32[0], nxt = r24w, done = 0;           /* b = r5 word 0: the load base of this iteration */
    do {
        __m128i mx = _mm_setzero_si128();
            const __m128i x10_1 = h4870_x(spu_fi(h4870_u(c23), h4870_u(c7)));
            const __m128i x21_1 = h4870_ld(ls, E->w[32] + b);
            const __m128i k_c12 = h4870_key(c12);
            const __m128i x9_1 = _mm_cmpgt_epi32(E->key[64], k_c12);
            const __m128i x20_1 = h4870_ld(ls, E->w[34] + b);
            const __m128i k_c6 = h4870_key(c6);
            const __m128i x15_1 = _mm_cmpgt_epi32(k_c6, E->key[59]);
            const __m128i x8_1 = h4870_ld(ls, E->w[39] + b);
            const __m128i x2_1 = _mm_cmpgt_epi32(k_c12, E->key[63]);
            const __m128i x17_1 = h4870_ld(ls, E->w[33] + b);
            const __m128i k_c11 = h4870_key(c11);
            const __m128i x12_1 = _mm_cmpgt_epi32(E->key[62], k_c11);
            const __m128i x18_1 = _mm_or_si128(_mm_shuffle_epi8(c11, E->k1[38]), _mm_shuffle_epi8(c6, E->k2[38]));
            const __m128i x5_1 = _mm_cmpgt_epi32(k_c11, E->key[60]);
            const __m128i x19_1 = _mm_or_si128(_mm_shuffle_epi8(c11, E->k1[41]), _mm_shuffle_epi8(c6, E->k2[41]));
            const __m128i x6_1 = _mm_cmpgt_epi32(E->key[61], k_c6);
            const __m128i x3_1 = _mm_or_si128(_mm_shuffle_epi8(x2_1, E->k1[26]), _mm_shuffle_epi8(x9_1, E->k2[26]));
            const __m128 s_x2_2 = _mm_fmadd_ps(h4870_f(_mm_xor_si128(x10_1, H4870_SIGN)), h4870_f(c23), h4870_f(E->v[78])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x2_2), H4870_ABS));
            const __m128i x2_2 = _mm_castps_si128(_mm_add_ps(s_x2_2, zero));
            const __m128i x14_1 = _mm_or_si128(_mm_shuffle_epi8(x5_1, E->k1[26]), _mm_shuffle_epi8(x12_1, E->k2[26]));
            const __m128i x22_1 = _mm_add_epi32(c22, c31);
            const __m128i x7_1 = _mm_or_si128(_mm_shuffle_epi8(x15_1, E->k1[26]), _mm_shuffle_epi8(x6_1, E->k2[26]));
            const __m128i x9_2 = _mm_and_si128(c23, E->v[71]);
            const __m128i x16_1 = _mm_or_si128(_mm_shuffle_epi8(x8_1, E->k1[38]), _mm_shuffle_epi8(x20_1, E->k2[38]));
            const __m128i x11_1 = _mm_or_si128(_mm_shuffle_epi8(x17_1, E->k1[77]), _mm_shuffle_epi8(x21_1, E->k2[77]));
            const __m128i x12_2 = _mm_or_si128(_mm_shuffle_epi8(x3_1, E->k1[68]), _mm_shuffle_epi8(c13, E->k2[68]));
            const __m128i x6_2 = _mm_or_si128(_mm_shuffle_epi8(x14_1, E->k1[38]), _mm_shuffle_epi8(x7_1, E->k2[38]));
            const __m128 s_x2_3 = _mm_fmadd_ps(h4870_f(x2_2), h4870_f(x10_1), h4870_f(x10_1)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x2_3), H4870_ABS));
            const __m128i x2_3 = _mm_castps_si128(_mm_add_ps(s_x2_3, zero));
            const __m128i x3_2 = _mm_or_si128(_mm_shuffle_epi8(x3_1, E->k1[74]), _mm_shuffle_epi8(c13, E->k2[74]));
            const __m128i x4_1 = _mm_or_si128(_mm_andnot_si128(E->v[52], x16_1), _mm_and_si128(E->v[52], x11_1));
            const __m128i x15_2 = _mm_or_si128(_mm_shuffle_epi8(x11_1, E->k1[80]), _mm_shuffle_epi8(x16_1, E->k2[80]));
            const __m128i x5_2 = _mm_or_si128(_mm_shuffle_epi8(x14_1, E->k1[41]), _mm_shuffle_epi8(x7_1, E->k2[41]));
            const __m128 s_x16_2 = _mm_fmadd_ps(h4870_f(x4_1), h4870_f(E->v[57]), h4870_f(E->v[58])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x16_2), H4870_ABS));
            const __m128i x16_2 = _mm_castps_si128(_mm_add_ps(s_x16_2, zero));
            const __m128i x11_2 = _mm_or_si128(_mm_shuffle_epi8(x6_2, E->k1[27]), _mm_shuffle_epi8(x12_2, E->k2[27]));
            const __m128 s_x13_1 = _mm_fmadd_ps(h4870_f(x4_1), h4870_f(E->v[50]), h4870_f(E->v[54])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x13_1), H4870_ABS));
            const __m128i x13_1 = _mm_castps_si128(_mm_add_ps(s_x13_1, zero));
            const __m128i x6_3 = _mm_or_si128(_mm_shuffle_epi8(x6_2, E->k1[25]), _mm_shuffle_epi8(x12_2, E->k2[25]));
            const __m128 s_x14_2 = _mm_fmadd_ps(h4870_f(x4_1), h4870_f(E->v[49]), h4870_f(E->v[53])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x14_2), H4870_ABS));
            const __m128i x14_2 = _mm_castps_si128(_mm_add_ps(s_x14_2, zero));
            const __m128i x17_2 = _mm_or_si128(_mm_shuffle_epi8(x17_1, E->k1[79]), _mm_shuffle_epi8(x21_1, E->k2[79]));
            const __m128 s_x10_2 = _mm_mul_ps(h4870_f(c46), h4870_f(x2_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x10_2), H4870_ABS));
            const __m128i x10_2 = _mm_castps_si128(_mm_add_ps(s_x10_2, zero));
            const __m128i x7_2 = _mm_or_si128(_mm_shuffle_epi8(x5_2, E->k1[25]), _mm_shuffle_epi8(x3_2, E->k2[25]));
            const __m128 s_x12_3 = _mm_mul_ps(h4870_f(c29), h4870_f(x2_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x12_3), H4870_ABS));
            const __m128i x12_3 = _mm_castps_si128(_mm_add_ps(s_x12_3, zero));
            const __m128i x21_2 = h4870_x(spu_gbh(h4870_u(x11_2)));
            const __m128 s_x2_4 = _mm_mul_ps(h4870_f(c28), h4870_f(x2_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x2_4), H4870_ABS));
            const __m128i x2_4 = _mm_castps_si128(_mm_add_ps(s_x2_4, zero));
            const __m128i x46_1 = h4870_x(spu_gbh(h4870_u(x6_3)));
            const __m128 s_x16_3 = _mm_fmadd_ps(h4870_f(x15_2), h4870_f(E->v[56]), h4870_f(x16_2)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x16_3), H4870_ABS));
            const __m128i x16_3 = _mm_castps_si128(_mm_add_ps(s_x16_3, zero));
            const __m128i x5_3 = _mm_or_si128(_mm_shuffle_epi8(x5_2, E->k1[27]), _mm_shuffle_epi8(x3_2, E->k2[27]));
            const __m128 s_x13_2 = _mm_fmadd_ps(h4870_f(x15_2), h4870_f(E->v[47]), h4870_f(x13_1)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x13_2), H4870_ABS));
            const __m128i x13_2 = _mm_castps_si128(_mm_add_ps(s_x13_2, zero));
            const __m128i x8_2 = _mm_or_si128(_mm_shuffle_epi8(x8_1, E->k1[79]), _mm_shuffle_epi8(x20_1, E->k2[79]));
            const __m128 s_x20_2 = _mm_fmadd_ps(h4870_f(x4_1), h4870_f(E->v[48]), h4870_f(E->v[51])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x20_2), H4870_ABS));
            const __m128i x20_2 = _mm_castps_si128(_mm_add_ps(s_x20_2, zero));
            const __m128i x3_3 = _mm_or_si128(_mm_shuffle_epi8(x18_1, E->k1[30]), _mm_shuffle_epi8(x21_2, E->k2[30]));
            const __m128 s_x14_3 = _mm_fmadd_ps(h4870_f(x15_2), h4870_f(E->v[45]), h4870_f(x14_2)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x14_3), H4870_ABS));
            const __m128i x14_3 = _mm_castps_si128(_mm_add_ps(s_x14_3, zero));
            const __m128i x28_1 = h4870_x(spu_gbh(h4870_u(x7_2)));
            const __m128i x10_3 = _mm_xor_si128(x9_2, x10_2);
            const __m128i x18_2 = _mm_or_si128(_mm_shuffle_epi8(x18_1, E->k1[25]), _mm_shuffle_epi8(x46_1, E->k2[25]));
            const __m128i x21_3 = _mm_or_si128(_mm_andnot_si128(E->v[52], x8_2), _mm_and_si128(E->v[52], x17_2));
            const __m128i x29_1 = h4870_x(spu_gbh(h4870_u(x5_3)));
            const __m128i x17_3 = _mm_xor_si128(x9_2, x12_3);
            const __m128i x31_1 = _mm_shuffle_epi8(c31, E->k[69]);
            const __m128i x4_2 = _mm_xor_si128(x9_2, x2_4);
            const __m128i x7_3 = _mm_or_si128(_mm_shuffle_epi8(x19_1, E->k1[25]), _mm_shuffle_epi8(x28_1, E->k2[25]));
            const __m128 s_x20_3 = _mm_fmadd_ps(h4870_f(x15_2), h4870_f(E->v[44]), h4870_f(x20_2)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x20_3), H4870_ABS));
            const __m128i x20_3 = _mm_castps_si128(_mm_add_ps(s_x20_3, zero));
            const __m128 s_x46_2 = _mm_fmadd_ps(h4870_f(x21_3), h4870_f(E->v[43]), h4870_f(x13_2)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x46_2), H4870_ABS));
            const __m128i x46_2 = _mm_castps_si128(_mm_add_ps(s_x46_2, zero));
            const __m128 s_x3_4 = _mm_fmadd_ps(h4870_f(x21_3), h4870_f(E->v[55]), h4870_f(x16_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x3_4), H4870_ABS));
            const __m128i x3_4 = _mm_castps_si128(_mm_add_ps(s_x3_4, zero));
            const __m128i x19_2 = _mm_or_si128(_mm_shuffle_epi8(x19_1, E->k1[30]), _mm_shuffle_epi8(x29_1, E->k2[30]));
            const __m128i k_c23 = h4870_key(c23);
            const __m128i x13_3 = _mm_cmpgt_epi32(k_c23, E->key[70]);
            const __m128 s_x11_3 = _mm_fmadd_ps(h4870_f(x10_3), h4870_f(E->v[76]), h4870_f(E->v[75])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x11_3), H4870_ABS));
            const __m128i x11_3 = _mm_castps_si128(_mm_add_ps(s_x11_3, zero));
            const __m128 s_x6_4 = _mm_fmadd_ps(h4870_f(x4_2), h4870_f(E->v[73]), h4870_f(E->v[72])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x6_4), H4870_ABS));
            const __m128i x6_4 = _mm_castps_si128(_mm_add_ps(s_x6_4, zero));
            const __m128 s_x12_4 = _mm_fmadd_ps(h4870_f(x17_3), h4870_f(E->v[67]), h4870_f(E->v[66])); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x12_4), H4870_ABS));
            const __m128i x12_4 = _mm_castps_si128(_mm_add_ps(s_x12_4, zero));
            const __m128i x7_4 = h4870_x(spu_frest(h4870_u(x3_4)));
            const __m128 s_x28_2 = _mm_fmadd_ps(h4870_f(x21_3), h4870_f(E->v[42]), h4870_f(x14_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x28_2), H4870_ABS));
            const __m128i x28_2 = _mm_castps_si128(_mm_add_ps(s_x28_2, zero));
            const __m128 s_x29_2 = _mm_fmadd_ps(h4870_f(x21_3), h4870_f(E->v[40]), h4870_f(x20_3)); mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s_x29_2), H4870_ABS));
            const __m128i x29_2 = _mm_castps_si128(_mm_add_ps(s_x29_2, zero));
        if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmpgt_epi32(_mm_set1_epi32(0x7F7FFFFF), mx))) != 0xF, 0)) {
#ifdef E4870_STATS
            e4870_stat_fail++;
#endif
            E->fails++;
            break;
        }
            h4870_st(ls, E->w[65] + _mm_cvtsi128_si32(x22_1), x18_2);
            h4870_st(ls, E->w[37] + _mm_cvtsi128_si32(x22_1), x3_3);
            h4870_st(ls, E->w[36] + _mm_cvtsi128_si32(x22_1), x7_3);
            h4870_st(ls, E->w[35] + _mm_cvtsi128_si32(x22_1), x19_2);
            c6 = x6_4;
            c7 = x7_4;
            c11 = x11_3;
            c12 = x12_4;
            c13 = x13_3;
            c22 = x22_1;
            c23 = x3_4;
            c28 = x28_2;
            c29 = x29_2;
            c31 = x31_1;
            c46 = x46_2;
        done++; nxt += 64u; b = nxt;
    } while (done < m);
    t[6] = h4870_u(c6);
    t[7] = h4870_u(c7);
    t[11] = h4870_u(c11);
    t[12] = h4870_u(c12);
    t[13] = h4870_u(c13);
    t[22] = h4870_u(c22);
    t[23] = h4870_u(c23);
    t[28] = h4870_u(c28);
    t[29] = h4870_u(c29);
    t[31] = h4870_u(c31);
    t[46] = h4870_u(c46);
    if (done) {
        const __m128i n24 = _mm_add_epi32(h4870_x(t[24]), _mm_set1_epi32((int)(64u * done)));
        t[24] = h4870_u(n24); t[5] = h4870_u(n24);
    }
    return (int)done;
}
