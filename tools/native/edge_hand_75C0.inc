/* edge_hand_75C0.inc -- Edge Geometry attribute decompression loop, SPU 0x75C0 (function 0x75C0, a self-loop), hand-written.
 * Wired into the lifted spu_func_000075C0 by tools/patch_lifted_hand75c0.py (DSR_EDGE_HAND=0 runs the lifted loop instead).
 * x86 only (AVX2 + FMA + SSE4.1); other builds keep the lifted loop. Verified bit-exact: 4 M random trials per ISA against the
 * lifted statements, the patched function end to end, and 400 captured real jobs (DSR_EDGE_REPLAY, docs/WINDOWS.md).
 *
 * What the loop computes: per iteration three quadwords (48 bytes) are loaded from the source stream r14 (+0, +0x10, +0x20),
 * eight shufb's with eight loop-invariant control words (r17..r24) cut them into eight vectors of four unsigned words,
 * each word is converted to float (spu_cuflt(x, 155): integer / 2^0, truncated) and dequantised, r_out = f * r12 + r13
 * (spu_fma, r12 = scale, r13 = bias), and the eight results are stored to the destination stream r16 (+0x20, +0x30, +0,
 * +0x10, +0x40, +0x50, +0x60, +0x70).  r14 += 48, r16 += 128 per iteration, r15 counts down (the back edge tests
 * r15 - 1 != 0).
 *
 * Exact by construction, as edge_hand_8520.inc:
 *  - the address registers r14 / r16 and the counter r15 are plain integers inside the loop (spu_ai adds the same
 *    immediate to every lane, so lane 0 and the integer advance together); their vectors are rebuilt once, for the last
 *    iteration, as "entry vector + n * delta" in wrapping 32-bit lanes (= n applications of spu_ai);
 *  - every iteration before the last computes only what the next iteration and the stores need: all of r45..r75 are
 *    written before they are read in each iteration, so they are dead at the back edge; the last iteration (the one
 *    where r15 - 1 reaches 0, known up front) runs the lifted statements whole and leaves every register as the lifted
 *    loop leaves it (the function then stores r14..r16, r45..r75 to ctx->gpr).
 *  - LS loads all precede LS stores in an iteration, as in the lifted body; the stores keep its order.  Nothing between
 *    the loads and the stores touches memory, so computing all eight results (and testing them) before the first store
 *    cannot change what any access sees.
 * Four exact refinements of the helpers' own formulas (each an identity, tested in logs/edge_opt/hand-loops):
 *  1. no-wrap addressing: spu_ls_read128_b / write128_b address (lsa & SPU_LS_MASK & ~0xF).  With m = a & 0x3FFF0 and every
 *     offset a multiple of 16, (a + off) & 0x3FFF0 == m + off whenever m + off <= 0x3FFF0, so the eight stores and three
 *     loads use base + displacement (no lea / and).  A pair of guards sends the (rare) wrapping case to the same body
 *     with the masked form.  (The unit defines SPU_LS_NODIAG, so the helpers have no diagnostic gate to keep.)
 *  2. spu_cuflt(x, 155): the library result is the unsigned integer truncated to 24 bits of significand (the exact AVX2
 *     helper does it through doubles, ~25 instructions).  With MXCSR at round-toward-zero (which the Edge job always
 *     runs under, the lean fm/fma depend on it too) vcvtudq2ps (AVX-512) or float(hi16)*65536 + float(lo16) (fma, one
 *     rounding of the exact sum) gives the same bits for ALL 2^32 inputs (cuflt_test.c checks them all, AVX2 and
 *     AVX-512 forms).  Entry reads MXCSR once: if RC/FTZ/DAZ are not RZ+FZ+DAZ the loop runs the library calls instead.
 *  3. the eight lean fma's checks are merged: each op's lean result is s = fma(x, y, z), ok = |s| < 0x7F7FFFFF as bits,
 *     r = s + 0.  When ok holds in every lane of every op (max of the |s| bit patterns < the limit) the helper returns
 *     exactly r for each; otherwise nothing is used and every result is recomputed by spu_fma itself (fix-up included).
 *  4. shufb with loop-invariant controls, in host byte order: spu_shufb is swap(select(swap(a), swap(b), swap(c))) and the
 *     LS loads are swap(memory), so byte h of the result is f(c_host[h]) over the raw memory bytes: no swap at all.  When no
 *     control byte is >= 0xC0 (checked once at entry on all eight controls) f is "bit 7 set: 0, else (bit 4 ? b : a)[sel & 15]",
 *     i.e. pshufb(raw a, c & 0x8F) (pshufb's own bit-7 zeroing is the ISA's 10x -> 0x00) and, for the two shufb's with a != b,
 *     a blend of two pshufb's on bit 4 of c.  Otherwise the general path (the library spu_shufb) runs.
 *
 * Register array t[] layout: r12..r24 (inputs: scale, bias, r14, r15, r16, controls r17..r24), then r45..r75 (outputs). */
#if !defined(__FMA__) || !defined(__AVX2__) || !defined(__SSE4_1__)
#error "the fast forms use the same FMA3 / AVX2 lean float path as spu_x86_rz.h: build with -msse4.1 -mavx2 -mfma"
#endif
#ifndef SPU_LS_NODIAG
#error "edge_hand_75C0.inc needs the Edge job unit's SPU_LS_NODIAG (its raw LS accesses omit the diagnostic gate)"
#endif
#define E75_T(n) t[(n) < 45 ? (n) - 12 : (n) - 32]
#define E75_N 44
#define E75_M(a) ((a) & (SPU_LS_MASK & ~0xFu))

/* LS accesses at an already masked, non-wrapping address: the bodies of spu_ls_read128_b / write128_b (SPU_LS_X86). */
static inline __attribute__((always_inline)) u128 e75_rd(const uint8_t* ls, uint32_t m)
{
    u128 v;
    _mm_storeu_si128((__m128i*)v._u8, spu__ls_swap(_mm_loadu_si128((const __m128i*)(ls + m))));
    return v;
}
static inline __attribute__((always_inline)) void e75_wr(uint8_t* ls, uint32_t m, u128 val)
{
    _mm_storeu_si128((__m128i*)(ls + m), spu__ls_swap(_mm_loadu_si128((const __m128i*)val._u8)));
}
/* spu_cuflt(x, 155) under MXCSR RZ (exhaustively equal to the library, cuflt_test.c). The empty asm keeps LLVM from folding
 * a compile-time constant in the default (round to nearest) environment. */
static inline __attribute__((always_inline)) __m128i e75_cu155(__m128i v)
{
    __asm__("" : "+x"(v));
#if defined(__AVX512VL__) && defined(__AVX512F__)
    return _mm_castps_si128(_mm_cvtepu32_ps(v));
#else
    const __m128i hi = _mm_srli_epi32(v, 16), lo = _mm_and_si128(v, _mm_set1_epi32(0xFFFF));
    return _mm_castps_si128(_mm_fmadd_ps(_mm_cvtepi32_ps(hi), _mm_set1_ps(65536.0f), _mm_cvtepi32_ps(lo)));
#endif
}
static inline __attribute__((always_inline)) u128 e75_u(__m128i v) { u128 r; _mm_storeu_si128((__m128i*)r._u32, v); return r; }
static inline __attribute__((always_inline)) __m128i e75_x(u128 a) { return _mm_loadu_si128((const __m128i*)a._u32); }
static inline __attribute__((always_inline)) u128 e75_add_lanes(u128 a, uint32_t d)
{
    u128 r; for (int i = 0; i < 4; i++) r._u32[i] = a._u32[i] + d; return r;
}

/* the fma group of the lean iteration: o = spu_fma(f, r12, r13) for eight cuflt results f (as __m128i); see refinement 3 */
static inline __attribute__((always_inline)) void e75_fma8(u128 r12, u128 r13, const __m128i f[8], u128 o[8])
{
    __m128i y = e75_x(r12); __asm__("" : "+x"(y));
    const __m128i z = e75_x(r13);
    __m128 s[8]; __m128i mx = _mm_setzero_si128();
    const __m128i am = _mm_set1_epi32(0x7FFFFFFF);
    for (int i = 0; i < 8; i++) {
        s[i] = _mm_fmadd_ps(_mm_castsi128_ps(f[i]), _mm_castsi128_ps(y), _mm_castsi128_ps(z));
        mx = _mm_max_epu32(mx, _mm_and_si128(_mm_castps_si128(s[i]), am));
    }
    if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmplt_epi32(mx, _mm_set1_epi32(0x7F7FFFFF)))) == 0xF, 1)) {
        const __m128 zero = _mm_setzero_ps();
        for (int i = 0; i < 8; i++) o[i] = e75_u(_mm_castps_si128(_mm_add_ps(s[i], zero)));
    } else {                                          /* some lane out of the fast range: the library's own spu_fma, per op */
        for (int i = 0; i < 8; i++) o[i] = spu_fma(e75_u(f[i]), r12, r13);
    }
}

/* One lean iteration.  MODE 0: the library calls (MXCSR is not RZ+FZ+DAZ); 1: RZ fast cuflt / fma, the library shufb;
 * 2: as 1 with the host-order pshufb shufb (refinement 4; k[] = c & 0x8F, g[] = c << 3 (bit 4 -> bit 7) per control).
 * NW: the addresses do not wrap (base + displacement).  Controls arrive in the lifted names r17..r24 (c[0..7] = r17..r24). */
static inline __attribute__((always_inline)) void e75_iter(spu_context* ctx, uint8_t* const ls, const int MODE, const int NW,
    uint32_t a14, uint32_t a16, u128 r12, u128 r13, const u128 c[8], const __m128i k[8], const __m128i g[8])
{
    const uint32_t s0 = E75_M(a14), d0 = E75_M(a16);
    u128 o[8];                                        /* fma results for r61, r60, r59, r58, r57, r56, r49, r48 */
    if (MODE == 2) {
        __m128i A1, A0, A2;                           /* raw memory bytes of r68, r70, r66, loaded in the lifted order */
        if (NW) { A1 = _mm_loadu_si128((const __m128i*)(ls + s0 + 0x10)); A0 = _mm_loadu_si128((const __m128i*)(ls + s0));
                  A2 = _mm_loadu_si128((const __m128i*)(ls + s0 + 0x20)); }
        else    { A1 = _mm_loadu_si128((const __m128i*)(ls + E75_M(a14 + 0x10))); A0 = _mm_loadu_si128((const __m128i*)(ls + E75_M(a14 + 0x0)));
                  A2 = _mm_loadu_si128((const __m128i*)(ls + E75_M(a14 + 0x20))); }
        /* r17..r24 = c[0..7]: r71 = shufb(q1,q1,r21) r69 = shufb(q0,q1,r22) r72 = shufb(q2,q2,r17) r67 = shufb(q1,q2,r19)
         *                     r65 = shufb(q0,q0,r24) r64 = shufb(q0,q0,r23) r63 = shufb(q1,q1,r20) r62 = shufb(q2,q2,r18) */
        const __m128i x71 = _mm_shuffle_epi8(A1, k[4]);
        const __m128i x69 = _mm_blendv_epi8(_mm_shuffle_epi8(A0, k[5]), _mm_shuffle_epi8(A1, k[5]), g[5]);
        const __m128i x72 = _mm_shuffle_epi8(A2, k[0]);
        const __m128i x67 = _mm_blendv_epi8(_mm_shuffle_epi8(A1, k[2]), _mm_shuffle_epi8(A2, k[2]), g[2]);
        const __m128i x65 = _mm_shuffle_epi8(A0, k[7]), x64 = _mm_shuffle_epi8(A0, k[6]);
        const __m128i x63 = _mm_shuffle_epi8(A1, k[3]), x62 = _mm_shuffle_epi8(A2, k[1]);
        const __m128i f[8] = { e75_cu155(x69), e75_cu155(x71), e75_cu155(x65), e75_cu155(x64),    /* r61 r60 r59 r58 */
                               e75_cu155(x63), e75_cu155(x67), e75_cu155(x62), e75_cu155(x72) };  /* r57 r56 r49 r48 */
        e75_fma8(r12, r13, f, o);
    } else {
        u128 q1, q0, q2;                              /* r68, r70, r66 */
        if (NW) { q1 = e75_rd(ls, s0 + 0x10); q0 = e75_rd(ls, s0 + 0x00); q2 = e75_rd(ls, s0 + 0x20); }
        else    { q1 = spu_ls_read128_b(ctx, ls, a14 + 0x10); q0 = spu_ls_read128_b(ctx, ls, a14 + 0x0); q2 = spu_ls_read128_b(ctx, ls, a14 + 0x20); }
        const u128 s71 = spu_shufb(q1, q1, c[4]), s69 = spu_shufb(q0, q1, c[5]), s72 = spu_shufb(q2, q2, c[0]), s67 = spu_shufb(q1, q2, c[2]);
        const u128 s65 = spu_shufb(q0, q0, c[7]), s64 = spu_shufb(q0, q0, c[6]), s63 = spu_shufb(q1, q1, c[3]), s62 = spu_shufb(q2, q2, c[1]);
        if (MODE == 1) {
            const __m128i f[8] = { e75_cu155(e75_x(s69)), e75_cu155(e75_x(s71)), e75_cu155(e75_x(s65)), e75_cu155(e75_x(s64)),
                                   e75_cu155(e75_x(s63)), e75_cu155(e75_x(s67)), e75_cu155(e75_x(s62)), e75_cu155(e75_x(s72)) };
            e75_fma8(r12, r13, f, o);
        } else {
            o[0] = spu_fma(spu_cuflt(s69, 155), r12, r13); o[1] = spu_fma(spu_cuflt(s71, 155), r12, r13);
            o[2] = spu_fma(spu_cuflt(s65, 155), r12, r13); o[3] = spu_fma(spu_cuflt(s64, 155), r12, r13);
            o[4] = spu_fma(spu_cuflt(s63, 155), r12, r13); o[5] = spu_fma(spu_cuflt(s67, 155), r12, r13);
            o[6] = spu_fma(spu_cuflt(s62, 155), r12, r13); o[7] = spu_fma(spu_cuflt(s72, 155), r12, r13);
        }
    }
    /* stores, in the lifted order: r45+0x20 <- r55 (o[0]), +0x30 <- r54, +0 <- r53, +0x10 <- r52, +0x40 <- r51, +0x50 <- r50, +0x60 <- r47, +0x70 <- r46 */
    if (NW) {
        e75_wr(ls, d0 + 0x20, o[0]); e75_wr(ls, d0 + 0x30, o[1]); e75_wr(ls, d0 + 0x00, o[2]); e75_wr(ls, d0 + 0x10, o[3]);
        e75_wr(ls, d0 + 0x40, o[4]); e75_wr(ls, d0 + 0x50, o[5]); e75_wr(ls, d0 + 0x60, o[6]); e75_wr(ls, d0 + 0x70, o[7]);
    } else {
        spu_ls_write128_b(ctx, ls, a16 + 0x20, o[0]); spu_ls_write128_b(ctx, ls, a16 + 0x30, o[1]);
        spu_ls_write128_b(ctx, ls, a16 + 0x0, o[2]);  spu_ls_write128_b(ctx, ls, a16 + 0x10, o[3]);
        spu_ls_write128_b(ctx, ls, a16 + 0x40, o[4]); spu_ls_write128_b(ctx, ls, a16 + 0x50, o[5]);
        spu_ls_write128_b(ctx, ls, a16 + 0x60, o[6]); spu_ls_write128_b(ctx, ls, a16 + 0x70, o[7]);
    }
}

static void __attribute__((noinline)) edge_hand_75C0(spu_context* ctx, uint8_t* const ls, u128* t)
{
#define T_(n) E75_T(n)
    const u128 r12 = T_(12), r13 = T_(13), r17 = T_(17), r18 = T_(18), r19 = T_(19), r20 = T_(20), r21 = T_(21), r22 = T_(22),
               r23 = T_(23), r24 = T_(24);
    const u128 e14 = T_(14), e15 = T_(15), e16 = T_(16);
    uint32_t a14 = e14._u32[0], a16 = e16._u32[0], cnt = e15._u32[0], n = 0;
    const u128 c[8] = { r17, r18, r19, r20, r21, r22, r23, r24 };
    __m128i k[8], g[8];
    int mode = (_mm_getcsr() & 0xE040u) == 0xE040u ? 1 : 0;      /* RC = toward zero, FTZ, DAZ: the fast cuflt / fma forms */
    if (mode == 1) {
        int zc = 1;                                              /* no control byte >= 0xC0 (the 110 / 111 selectors) */
        const __m128i m0 = _mm_set1_epi8((char)0xC0), m8f = _mm_set1_epi8((char)0x8F);
        for (int i = 0; i < 8; i++) {
            const __m128i cv = e75_x(c[i]);
            zc &= _mm_movemask_epi8(_mm_cmpeq_epi8(_mm_and_si128(cv, m0), m0)) == 0;
            k[i] = _mm_and_si128(cv, m8f);
            g[i] = _mm_slli_epi16(cv, 3);
        }
        if (zc) mode = 2;
    } else {
        for (int i = 0; i < 8; i++) { k[i] = _mm_setzero_si128(); g[i] = k[i]; }
    }
    for (;;) {
        if (__builtin_expect((uint32_t)(cnt - 1u) == 0, 0)) break;   /* r75 = spu_ai(r15, -1), then the back edge tests it */
        const int nw = E75_M(a14) <= 0x3FFD0u && E75_M(a16) <= 0x3FF80u;
        if (__builtin_expect(mode == 2, 1)) {
            if (__builtin_expect(nw, 1)) e75_iter(ctx, ls, 2, 1, a14, a16, r12, r13, c, k, g);
            else                         e75_iter(ctx, ls, 2, 0, a14, a16, r12, r13, c, k, g);
        } else if (mode == 1) {
            if (nw) e75_iter(ctx, ls, 1, 1, a14, a16, r12, r13, c, k, g);
            else    e75_iter(ctx, ls, 1, 0, a14, a16, r12, r13, c, k, g);
        } else {
            e75_iter(ctx, ls, 0, 0, a14, a16, r12, r13, c, k, g);
        }
        a14 += 48; a16 += 128; cnt -= 1u; n++;
    }
#define E75_CU(x) (mode ? e75_u(e75_cu155(e75_x(x))) : spu_cuflt((x), 155))
    /* ---- the last iteration, whole, as the lifted body runs it (statements copied from the lifted loop; the cuflt calls are
     * the library's, or, under RZ, the identical fast form) ---- */
    {
        u128 r14 = e75_add_lanes(e14, 48u * n), r15 = e75_add_lanes(e15, 0u - n), r16 = e75_add_lanes(e16, 128u * n);
        u128 r45, r46, r47, r48, r49, r50, r51, r52, r53, r54, r55, r56, r57, r58, r59, r60, r61, r62, r63, r64, r65, r66, r67,
             r68, r69, r70, r71, r72, r73, r74, r75;
        r45 = spu_ori(r16, 0);
        r68 = spu_ls_read128_b(ctx, ls, r14._u32[0] + 0x10);
        r75 = spu_ai(r15, -1);
        r70 = spu_ls_read128_b(ctx, ls, r14._u32[0] + 0x0);
        r74 = spu_ai(r14, 48);
        r66 = spu_ls_read128_b(ctx, ls, r14._u32[0] + 0x20);
        r73 = spu_ai(r16, 128);
        r15 = spu_shlqbyi(r75, 0);
        r14 = spu_ori(r74, 0);
        r16 = spu_ori(r73, 0);
        r71 = spu_shufb(r68, r68, r21);
        r69 = spu_shufb(r70, r68, r22);
        r72 = spu_shufb(r66, r66, r17);
        r67 = spu_shufb(r68, r66, r19);
        r60 = E75_CU(r71);
        r65 = spu_shufb(r70, r70, r24);
        r61 = E75_CU(r69);
        r64 = spu_shufb(r70, r70, r23);
        r48 = E75_CU(r72);
        r63 = spu_shufb(r68, r68, r20);
        r56 = E75_CU(r67);
        r62 = spu_shufb(r66, r66, r18);
        r59 = E75_CU(r65);
        r58 = E75_CU(r64);
        r57 = E75_CU(r63);
        r49 = E75_CU(r62);
        r55 = spu_fma(r61, r12, r13);
        r54 = spu_fma(r60, r12, r13);
        r53 = spu_fma(r59, r12, r13);
        r52 = spu_fma(r58, r12, r13);
        r51 = spu_fma(r57, r12, r13);
        r50 = spu_fma(r56, r12, r13);
        r47 = spu_fma(r49, r12, r13);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x20, r55);
        r46 = spu_fma(r48, r12, r13);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x30, r54);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x0, r53);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x10, r52);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x40, r51);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x50, r50);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x60, r47);
        spu_ls_write128_b(ctx, ls, r45._u32[0] + 0x70, r46);
        T_(14) = r14; T_(15) = r15; T_(16) = r16;
        T_(45) = r45; T_(46) = r46; T_(47) = r47; T_(48) = r48; T_(49) = r49; T_(50) = r50; T_(51) = r51; T_(52) = r52;
        T_(53) = r53; T_(54) = r54; T_(55) = r55; T_(56) = r56; T_(57) = r57; T_(58) = r58; T_(59) = r59; T_(60) = r60;
        T_(61) = r61; T_(62) = r62; T_(63) = r63; T_(64) = r64; T_(65) = r65; T_(66) = r66; T_(67) = r67; T_(68) = r68;
        T_(69) = r69; T_(70) = r70; T_(71) = r71; T_(72) = r72; T_(73) = r73; T_(74) = r74; T_(75) = r75;
    }
#undef E75_CU
#undef T_
}
