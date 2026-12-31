/* edge_hand_4D68.inc -- Edge Geometry vertex-stream decompression loop, SPU 0x4D68 (function 0x4D68, a self-loop), hand-written.
 * Wired into the lifted spu_func_00004D68 by tools/patch_lifted_hand4d68.py (DSR_EDGE_HAND=0 runs the lifted loop instead).
 * x86 only (AVX2 + FMA + SSE4.1); other builds keep the lifted loop.
 *
 * What the kernel does: it runs the FAST iterations of the loop (every iteration but the last one) and hands the loop-carried
 * registers back; the lifted loop then executes the last iteration itself, so every live-out register (all 71 the function writes
 * back) is produced by the lifted statements and only the 30 loop-carried registers have to be exact at the hand-over.
 * The loop continues while (r31 - 1) != 0 in lane 0, so with r31.w0 = m >= 2 the kernel runs m - 1 iterations.
 *
 * One iteration (software pipelined decompress), per the lifted statements:
 *   - stream loads r82 / r91 / r16 (bases r59 / r61 / r60 + pointers), r6 = [r8], next stream quadwords r30 / r54 (bases r62 / r63);
 *   - r47 = shufb(r54, r30, r44), r48 = shufb(r30, r30, r44) (r44 ^= r68 each iteration), 12 table lookups [r36 + rotl(word, 4 | 20)];
 *   - 29 shufb (22 with loop-invariant controls r33 r38 r43 r45 r49 r50 r53), 4 fs, fm + fms, 6 fma + 6 cflts(x,173), fcgt, fnms_zp;
 *   - three quadword stores at [r8], [r78.w0 + 0x10], [r78.w1 + 0x20];  r15 / r46 / r16 / r14 compute the next output pointer.
 * Exact by construction (each an identity, tested in logs/edge_opt/r2-4d68):
 *  1. byte data lives in RAW (memory = SPU byte) order: LS loads need no swap, the shufb results the stores use are stored as they
 *     are, and invariant-control shufbs are one or two pshufb (+ or) with controls precomputed once per call in the order of the
 *     wanted output domain (raw or word-value), specials (0x80..0xFF selectors) folded in as constants.  Variable controls use the
 *     library's swap-free formula in raw order.
 *  2. word arithmetic lives in the usual word-value order (u128 _u32[i] = SPU word i).
 *  3. float groups (fm+fms, 4 fs) run the lean forms with one range check per group and, if any lane fails it, the library's own
 *     spu_* calls on the same inputs (pure functions of registers).  The 6 fma + cflts(x,173) pair is cvttps2dq(fmadd(..)): exact
 *     when no lane gives 0x80000000 (then every |s| < 2^31, in range, and the conversion truncates), else the library calls.
 *  4. the fnms_zp site: zero-exponent r70 (checked once) makes it the zero-product form of its addend; otherwise the lean form with
 *     the library fix-up call.
 *  5. algebra on dead temporaries (transitivity of the six cflts equalities).
 * Needs MXCSR RZ + FTZ + DAZ (checked per call; else the lifted loop runs), r31.w0 >= 2. */
#if !defined(__FMA__) || !defined(__AVX2__) || !defined(__SSE4_1__)
#error "build with -msse4.1 -mavx2 -mfma"
#endif
#ifndef SPU_LS_NODIAG
#error "edge_hand_4D68.inc needs SPU_LS_NODIAG"
#endif

#ifdef E4_STATS
static long e4_cnt[16];
#define E4_CNT(k) (e4_cnt[k]++)
#else
#define E4_CNT(k) ((void)0)
#endif
#define E4_M(a) ((a) & 0x3FFF0u)
static inline __attribute__((always_inline)) __m128i e4_x(u128 a) { return _mm_loadu_si128((const __m128i*)a._u32); }
static inline __attribute__((always_inline)) u128 e4_u(__m128i v) { u128 r; _mm_storeu_si128((__m128i*)r._u32, v); return r; }
static inline __attribute__((always_inline)) __m128i e4_ld(const uint8_t* ls, uint32_t a) { return _mm_loadu_si128((const __m128i*)(ls + E4_M(a))); }
static inline __attribute__((always_inline)) void e4_st(uint8_t* ls, uint32_t a, __m128i v) { _mm_storeu_si128((__m128i*)(ls + E4_M(a)), v); }
static inline __attribute__((always_inline)) __m128i e4_sw(__m128i v)
{ return _mm_shuffle_epi8(v, _mm_setr_epi8(3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12)); }
static inline __attribute__((always_inline)) __m128i e4_opq(__m128i v) { __asm__("" : "+x"(v)); return v; }
static inline __attribute__((always_inline)) uint32_t e4_l0(__m128i v) { return (uint32_t)_mm_cvtsi128_si32(v); }

/* a shufb with a loop-invariant control: ka / kb select from a / b (0x80 = this source does not supply the byte), ks = both for
 * shufb(a, a, c), sp the constant bytes of the special selectors.  din: operands in word-value order (else raw), dout likewise. */
typedef struct { __m128i ka, kb, ks, sp; } e4_sc;
static inline __attribute__((always_inline)) e4_sc e4_mk(u128 c, int din_v, int dout_v)
{
    /* cb = the control byte of each output lane (output in word-value order: the register's own lanes; in raw order: swapped) */
    __m128i cb = e4_x(c);
    if (!dout_v) cb = e4_sw(cb);
    const __m128i lut = _mm_setr_epi8(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, (char)0xFF, (char)0xFF, (char)0x80, (char)0x80);
    const __m128i hi = _mm_and_si128(_mm_srli_epi16(cb, 4), _mm_set1_epi8(0x0F));
    const __m128i m80 = _mm_set1_epi8((char)0x80);
    __m128i ks = _mm_or_si128(_mm_and_si128(cb, _mm_set1_epi8(0x0F)), _mm_and_si128(cb, m80));
    if (din_v) ks = _mm_xor_si128(ks, _mm_set1_epi8(3));
    ks = _mm_or_si128(ks, _mm_and_si128(cb, m80));
    const __m128i b4 = _mm_and_si128(_mm_slli_epi16(cb, 3), m80);          /* selector bit 4 -> bit 7: this lane takes b */
    e4_sc s;
    s.ks = ks; s.ka = _mm_or_si128(ks, b4); s.kb = _mm_or_si128(ks, _mm_xor_si128(b4, m80));
    s.sp = _mm_shuffle_epi8(lut, hi);
    return s;
}
static inline __attribute__((always_inline)) __m128i e4_sh2(__m128i a, __m128i b, const e4_sc* s)
{ return _mm_or_si128(_mm_or_si128(_mm_shuffle_epi8(a, s->ka), _mm_shuffle_epi8(b, s->kb)), s->sp); }
static inline __attribute__((always_inline)) __m128i e4_sh1(__m128i a, const e4_sc* s)
{ return _mm_or_si128(_mm_shuffle_epi8(a, s->ks), s->sp); }
/* shufb with a variable control, all operands and the result in raw order (the library's formula without the ^3) */
static inline __attribute__((always_inline)) __m128i e4_shv(__m128i a, __m128i b, __m128i c)
{
    const __m128i idx = _mm_and_si128(c, _mm_set1_epi8((char)0x8F));
    const __m128i lut = _mm_setr_epi8(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, (char)0xFF, (char)0xFF, (char)0x80, (char)0x80);
    const __m128i hi = _mm_and_si128(_mm_srli_epi16(c, 4), _mm_set1_epi8(0x0F));
    const __m128i r = _mm_blendv_epi8(_mm_shuffle_epi8(a, idx), _mm_shuffle_epi8(b, idx), _mm_slli_epi16(c, 3));
    return _mm_or_si128(r, _mm_shuffle_epi8(lut, hi));
}
static inline __attribute__((always_inline)) __m128i e4_shv1(__m128i a, __m128i c)
{
    const __m128i idx = _mm_and_si128(c, _mm_set1_epi8((char)0x8F));
    const __m128i lut = _mm_setr_epi8(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, (char)0xFF, (char)0xFF, (char)0x80, (char)0x80);
    const __m128i hi = _mm_and_si128(_mm_srli_epi16(c, 4), _mm_set1_epi8(0x0F));
    return _mm_or_si128(_mm_shuffle_epi8(a, idx), _mm_shuffle_epi8(lut, hi));
}
static inline __attribute__((always_inline)) __m128i e4_cntb(__m128i x)
{
    const __m128i lut = _mm_setr_epi8(0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4), m = _mm_set1_epi8(0x0F);
    return _mm_add_epi8(_mm_shuffle_epi8(lut, _mm_and_si128(x, m)), _mm_shuffle_epi8(lut, _mm_and_si128(_mm_srli_epi16(x, 4), m)));
}
static inline __attribute__((always_inline)) __m128i e4_rotl4(__m128i x) { return _mm_or_si128(_mm_slli_epi32(x, 4), _mm_srli_epi32(x, 28)); }
static inline __attribute__((always_inline)) __m128i e4_rotl16(__m128i x)
{ return _mm_shuffle_epi8(x, _mm_setr_epi8(2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13)); }
/* spu_fcgt */
static inline __attribute__((always_inline)) __m128i e4_key(__m128i x)
{
    const __m128i neg = _mm_srai_epi32(x, 31);
    const __m128i m = _mm_and_si128(x, _mm_set1_epi32(0x7FFFFFFF));
    const __m128i dn = _mm_cmpeq_epi32(_mm_and_si128(x, _mm_set1_epi32(0x7F800000)), _mm_setzero_si128());
    return _mm_sub_epi32(_mm_xor_si128(_mm_andnot_si128(dn, m), neg), neg);
}
/* |s| < FLT_MAX on the bits, all four lanes: the lean forms' own range test */
static inline __attribute__((always_inline)) int e4_inr1(__m128i s)
{
    return _mm_movemask_ps(_mm_castsi128_ps(_mm_cmplt_epi32(_mm_and_si128(s, _mm_set1_epi32(0x7FFFFFFF)), _mm_set1_epi32(0x7F7FFFFF)))) == 0xF;
}

#define E4_N 92

/* returns 0 (t untouched) when the kernel does not apply; else runs r31.w0 - 1 iterations and updates the 30 loop-carried registers in t[] */
static int __attribute__((noinline)) edge_hand_4D68(spu_context* ctx, uint8_t* const ls, u128* t)
{
    (void)ctx;
    if ((_mm_getcsr() & 0xE040u) != 0xE040u) return 0;
    const uint32_t m0 = t[31]._u32[0];
    if (m0 < 2u) return 0;
    uint32_t nfast = m0 - 1u;
    E4_CNT(10); 
#ifdef E4_STATS
    e4_cnt[9] += nfast;
#endif

    /* ---- invariants ---- */
    const uint32_t A36 = t[36]._u32[0], B59 = t[59]._u32[0], B60 = t[60]._u32[0], B61 = t[61]._u32[0], B62 = t[62]._u32[0], B63 = t[63]._u32[0];
    const __m128i A36v = _mm_set1_epi32((int)A36);
    const e4_sc sc43 = e4_mk(t[43], 0, 0), sc53 = e4_mk(t[53], 0, 0), sc49 = e4_mk(t[49], 0, 0);
    const e4_sc sc33 = e4_mk(t[33], 0, 1), sc50 = e4_mk(t[50], 0, 1), sc38 = e4_mk(t[38], 0, 1), sc45 = e4_mk(t[45], 1, 1);
    const __m128i R84 = e4_sw(e4_x(t[84])), R67 = e4_sw(e4_x(t[67])), R68 = e4_sw(e4_x(t[68]));
    const __m128i V34 = e4_x(t[34]), V35 = e4_x(t[35]), V45 = e4_x(t[45]), V58 = e4_x(t[58]), V64 = e4_x(t[64]), V66 = e4_x(t[66]),
                  V69 = e4_x(t[69]), V70 = e4_x(t[70]), V71 = e4_x(t[71]);
    const __m128i K69 = e4_key(V69);
    const int y70zero = _mm_movemask_ps(_mm_castsi128_ps(_mm_cmpeq_epi32(_mm_and_si128(V70, _mm_set1_epi32(0x7F800000)), _mm_setzero_si128()))) == 0xF;
    const __m128i zero = _mm_setzero_si128(), absm = _mm_set1_epi32(0x7FFFFFFF), lim = _mm_set1_epi32(0x7F7FFFFF);
    const __m128i iota = _mm_setr_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15);
    const __m128i intmin = _mm_set1_epi32((int)0x80000000u);
    const u128 u34 = t[34], u35 = t[35], u70 = t[70];

    /* ---- carried state ---- */
    __m128i V6 = e4_x(t[6]), V32 = e4_x(t[32]), V37 = e4_x(t[37]), V15 = e4_x(t[15]), V46 = e4_x(t[46]), V31 = e4_x(t[31]),
            V51 = e4_x(t[51]), V52 = e4_x(t[52]), V11 = e4_x(t[11]), V13 = e4_x(t[13]), V17 = e4_x(t[17]), V18 = e4_x(t[18]),
            V23 = e4_x(t[23]), V24 = e4_x(t[24]), V26 = e4_x(t[26]), V39 = e4_x(t[39]), V41 = e4_x(t[41]), V42 = e4_x(t[42]),
            V55 = e4_x(t[55]), V56 = e4_x(t[56]), V57 = e4_x(t[57]);
    __m128i R30 = e4_sw(e4_x(t[30])), R54 = e4_sw(e4_x(t[54])), R44 = e4_sw(e4_x(t[44])), R65 = e4_sw(e4_x(t[65])), R40 = e4_sw(e4_x(t[40])),
            R10 = e4_sw(e4_x(t[10])), R9 = e4_sw(e4_x(t[9]));
    uint32_t sh = (0u - t[14]._u32[0]) & 0x1Fu, a16 = t[16]._u32[0];

    do {
        /* the loads and stores keep the lifted order: loads of r82 r6 r91 r16 r30 r54, three stores, then the 12 table loads */
        const __m128i v48 = _mm_or_si128(V32, V6);                                 /* r48.1 */
        const __m128i v88 = _mm_slli_epi32(v48, 4);                                /* r88.1 */
        const uint32_t a88 = e4_l0(v88);
        const __m128i R82 = e4_ld(ls, B59 + a16);                                  /* r82.1 */
        const __m128i v8 = _mm_add_epi32(V37, V15);                                /* r8.1 */
        const uint32_t a8 = e4_l0(v8);
        const __m128i R47 = e4_shv(R54, R30, R44);
        const __m128i R21 = _mm_shuffle_epi8(R84, _mm_sub_epi8(iota, _mm_set1_epi8((char)sh)));
        const __m128i R6a = e4_ld(ls, a8);                                         /* r6.1 */
        const __m128i v87 = _mm_cmpgt_epi32(v8, V64);
        const __m128i R48 = e4_shv1(R30, R44);
        const __m128i R90 = _mm_or_si128(_mm_andnot_si128(R21, R67), _mm_and_si128(R21, R82));
        const __m128i R91 = e4_ld(ls, B61 + a88);
        const __m128i v78 = _mm_blendv_epi8(v8, V58, v87);
        const __m128i R16 = e4_ld(ls, B60 + a88);
        const __m128i V51n = _mm_add_epi32(V51, _mm_set1_epi32(24));               /* r30.1 = r51.1 */
        const uint32_t a51 = e4_l0(V51n);
        const __m128i R30n = e4_ld(ls, B62 + a51), R54n = e4_ld(ls, B63 + a51);

        /* float group A: r17.1 = fm(r17, r11); r17.2 = fms(r18, r13, r17.1) */
        __m128i V17b;
        {
            const __m128 s1 = _mm_mul_ps(_mm_castsi128_ps(V17), _mm_castsi128_ps(e4_opq(V11)));
            const __m128i c = _mm_xor_si128(_mm_castps_si128(_mm_add_ps(s1, _mm_setzero_ps())), intmin);
            const __m128 s2 = _mm_fmadd_ps(_mm_castsi128_ps(V18), _mm_castsi128_ps(e4_opq(V13)), _mm_castsi128_ps(c));
            const __m128i mx = _mm_max_epu32(_mm_and_si128(_mm_castps_si128(s1), absm), _mm_and_si128(_mm_castps_si128(s2), absm));
            if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmplt_epi32(mx, lim))) == 0xF, 1)) {
                E4_CNT(0); V17b = _mm_castps_si128(_mm_add_ps(s2, _mm_setzero_ps()));
            } else {
                E4_CNT(1);
                const u128 f1 = spu_fm(e4_u(V17), e4_u(V11));
                V17b = e4_x(spu_fms(e4_u(V18), e4_u(V13), f1));
            }
        }
        /* six fma + cflts(.,173) */
        __m128i c79, c75, c72, c20, c29, c28;
        {
            const __m128 sc = _mm_castsi128_ps(e4_opq(V35)), bi = _mm_castsi128_ps(V34);
            const __m128i t79 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V39), sc, bi));
            const __m128i t75 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V41), sc, bi));
            const __m128i t72 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V26), sc, bi));
            const __m128i t20 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V42), sc, bi));
            const __m128i t29 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V24), sc, bi));
            const __m128i t28 = _mm_cvttps_epi32(_mm_fmadd_ps(_mm_castsi128_ps(V23), sc, bi));
            const __m128i mn = _mm_min_epi32(_mm_min_epi32(_mm_min_epi32(t79, t75), _mm_min_epi32(t72, t20)), _mm_min_epi32(t29, t28));
            if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmpeq_epi32(mn, intmin))) == 0, 1)) {
                E4_CNT(2); c79 = t79; c75 = t75; c72 = t72; c20 = t20; c29 = t29; c28 = t28;
            } else {
                E4_CNT(3);
                c79 = e4_x(spu_cflts(spu_fma(e4_u(V39), u35, u34), 173)); c75 = e4_x(spu_cflts(spu_fma(e4_u(V41), u35, u34), 173));
                c72 = e4_x(spu_cflts(spu_fma(e4_u(V26), u35, u34), 173)); c20 = e4_x(spu_cflts(spu_fma(e4_u(V42), u35, u34), 173));
                c29 = e4_x(spu_cflts(spu_fma(e4_u(V24), u35, u34), 173)); c28 = e4_x(spu_cflts(spu_fma(e4_u(V23), u35, u34), 173));
            }
        }
        /* the variable-control shuffles of the output stream */
        const __m128i R89 = e4_shv(R10, R9, R91);
        const __m128i R10b = e4_shv1(R9, R16);
        const __m128i R19 = e4_shv(R6a, R89, R90);
        const __m128i R22 = e4_shv(R89, R10b, R82);
        const __m128i R86 = e4_shv1(R10b, R82);
        e4_st(ls, a8, R19);
        e4_st(ls, e4_l0(v78) + 0x10u, R22);
        e4_st(ls, (uint32_t)_mm_extract_epi32(v78, 1) + 0x20u, R86);

        /* the 12 table lookups [r36 + ...] */
        const __m128i X47 = e4_sw(R47), X48 = e4_sw(R48);
        const __m128i U1 = e4_rotl4(X47), U2 = e4_rotl4(X48);
        const __m128i AU = _mm_add_epi32(U1, A36v), AH = _mm_add_epi32(e4_rotl16(U1), A36v);
        const __m128i BU = _mm_add_epi32(U2, A36v), BH = _mm_add_epi32(e4_rotl16(U2), A36v);
        const __m128i Ta = e4_ld(ls, e4_l0(BH)), Tb = e4_ld(ls, (uint32_t)_mm_extract_epi32(BU, 1));
        const __m128i Tc = e4_ld(ls, (uint32_t)_mm_extract_epi32(AH, 1)), Td = e4_ld(ls, (uint32_t)_mm_extract_epi32(AU, 2));
        const __m128i Te = e4_ld(ls, e4_l0(AH)), Tf = e4_ld(ls, (uint32_t)_mm_extract_epi32(AU, 1));
        const __m128i Tg = e4_ld(ls, (uint32_t)_mm_extract_epi32(AH, 3)), Th = e4_ld(ls, e4_l0(BU));
        const __m128i Ti = e4_ld(ls, e4_l0(AU)), Tj = e4_ld(ls, (uint32_t)_mm_extract_epi32(AH, 2));
        const __m128i Tk = e4_ld(ls, (uint32_t)_mm_extract_epi32(AU, 3)), Tl = e4_ld(ls, (uint32_t)_mm_extract_epi32(BH, 1));

        /* invariant-control shufb network */
        const __m128i S83 = e4_sh2(Ta, Tb, &sc43), S39 = e4_sh2(Tc, Td, &sc43), S42 = e4_sh2(Tc, Td, &sc53);
        const __m128i S86 = e4_sh2(Te, Tf, &sc43), S19 = e4_sh2(Te, Tf, &sc53);
        const __m128i S10 = e4_sh2(Tg, Th, &sc49), S23 = e4_sh2(Tk, Tl, &sc49), S22 = e4_sh2(Ti, Tj, &sc53);
        const __m128i S85 = e4_sh2(Ti, Tj, &sc43), S24 = e4_sh2(Tg, Th, &sc43), S7 = e4_sh2(Ta, Tb, &sc49), S26 = e4_sh2(Tk, Tl, &sc43);
        const __m128i N41 = e4_sh2(S39, S83, &sc33), N39 = e4_sh2(S39, S83, &sc50);
        const __m128i V80 = e4_sh2(S19, S10, &sc38), V82 = e4_sh2(S22, S23, &sc38), V78 = e4_sh2(S42, S7, &sc38);
        const __m128i N23 = e4_sh2(S86, S24, &sc33), N42 = e4_sh2(S85, S26, &sc33);
        const __m128i N24 = e4_sh2(S86, S24, &sc50), N26 = e4_sh2(S85, S26, &sc50);

        const __m128i v12 = e4_sh2(e4_cntb(v88), V45, &sc45);
        const __m128i v83 = _mm_sub_epi32(_mm_set1_epi32(4), v12);
        const __m128i V15n = _mm_mullo_epi32(_mm_and_si128(v83, _mm_set1_epi32(0xFFFF)), _mm_set1_epi32(6));
        const __m128i V46n = _mm_and_si128(_mm_add_epi32(V46, V15n), _mm_set1_epi32(15));

        /* float group D: four fs */
        __m128i V18n, V11n, V17n, V13n;
        {
            const __m128 a0 = _mm_castsi128_ps(N26), b0 = _mm_castsi128_ps(N24), a1 = _mm_castsi128_ps(N39), a2 = _mm_castsi128_ps(N42),
                         b2 = _mm_castsi128_ps(N23), a3 = _mm_castsi128_ps(N41);
            const __m128 s0 = _mm_sub_ps(a0, b0), s1 = _mm_sub_ps(a1, b0), s2 = _mm_sub_ps(a2, b2), s3 = _mm_sub_ps(a3, b2);
            const __m128i mx = _mm_max_epu32(_mm_max_epu32(_mm_and_si128(_mm_castps_si128(s0), absm), _mm_and_si128(_mm_castps_si128(s1), absm)),
                                             _mm_max_epu32(_mm_and_si128(_mm_castps_si128(s2), absm), _mm_and_si128(_mm_castps_si128(s3), absm)));
            if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmplt_epi32(mx, lim))) == 0xF, 1)) {
                E4_CNT(4); V18n = _mm_castps_si128(_mm_add_ps(s0, _mm_setzero_ps())); V11n = _mm_castps_si128(_mm_add_ps(s1, _mm_setzero_ps()));
                V17n = _mm_castps_si128(_mm_add_ps(s2, _mm_setzero_ps())); V13n = _mm_castps_si128(_mm_add_ps(s3, _mm_setzero_ps()));
            } else {
                E4_CNT(5); V18n = e4_x(spu_fs(e4_u(N26), e4_u(N24))); V11n = e4_x(spu_fs(e4_u(N39), e4_u(N24)));
                V17n = e4_x(spu_fs(e4_u(N42), e4_u(N23))); V13n = e4_x(spu_fs(e4_u(N41), e4_u(N23)));
            }
        }

        /* compare chain */
        const __m128i V41_1 = _mm_cmpgt_epi32(V55, zero);
        const __m128i V87 = _mm_and_si128(V56, V41_1);
        const __m128i V74 = _mm_xor_si128(V66, V17b);
        const __m128i k74 = e4_key(V74);
        const __m128i V5 = _mm_cmpgt_epi32(k74, K69);
        const __m128i V8c = _mm_and_si128(V87, V5);
        const __m128i V3 = _mm_xor_si128(_mm_cmpeq_epi32(V57, zero), _mm_set1_epi32(-1));       /* clgti(r57, 0) */
        __m128i V90;
        {
            const __m128i zc = _mm_cmpeq_epi32(_mm_and_si128(V3, _mm_set1_epi32(0x7F800000)), zero);
            const __m128i zi = _mm_andnot_si128(zc, V3);                          /* zi = c unless it is a zero */
            if (y70zero) { E4_CNT(6); V90 = zi; }                                                /* every product is a zero product */
            else {
                const __m128i zx = _mm_cmpeq_epi32(_mm_and_si128(V8c, _mm_set1_epi32(0x7F800000)), zero);
                const __m128i zy = _mm_cmpeq_epi32(_mm_and_si128(V70, _mm_set1_epi32(0x7F800000)), zero);
                const __m128i zp = _mm_or_si128(zx, zy);
                const __m128 s = _mm_fmadd_ps(_mm_castsi128_ps(_mm_xor_si128(V8c, intmin)), _mm_castsi128_ps(e4_opq(V70)), _mm_castsi128_ps(zi));
                const __m128i okl = _mm_or_si128(_mm_cmplt_epi32(_mm_and_si128(_mm_castps_si128(s), absm), lim), zp);
                if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(okl)) == 0xF, 1))
                    E4_CNT(7), V90 = _mm_blendv_epi8(_mm_castps_si128(_mm_add_ps(s, _mm_setzero_ps())), zi, zp);
                else E4_CNT(8), V90 = e4_x(spu_fnms_zp(e4_u(V8c), u70, e4_u(V3)));
            }
        }
        const __m128i e_a = _mm_cmpeq_epi32(c72, c79), e_b = _mm_cmpeq_epi32(c79, c29), e_c = _mm_cmpeq_epi32(c20, c75), e_d = _mm_cmpeq_epi32(c75, c28);
        const __m128i V91 = _mm_or_si128(_mm_and_si128(e_a, e_b), _mm_and_si128(e_c, e_d));
        const __m128i V88b = _mm_or_si128(_mm_and_si128(V91, V87), V90);
        const uint32_t gbv = (uint32_t)_mm_movemask_ps(_mm_castsi128_ps(_mm_slli_epi32(_mm_shuffle_epi32(V88b, 0x1B), 31)));
        const __m128i V31n = _mm_sub_epi32(V31, _mm_set1_epi32(1));
        const __m128i V6n = _mm_or_si128(_mm_and_si128(V71, _mm_cmpeq_epi32(V31n, _mm_set1_epi32(1))), _mm_cvtsi32_si128((int)gbv));
        const __m128i V85 = _mm_or_si128(V80, V82), V19 = _mm_and_si128(V80, V82);
        const __m128i V75 = _mm_or_si128(V78, V85), V73 = _mm_and_si128(V78, V19);

        /* carry */
        V52 = _mm_add_epi32(V52, v83);
        V57 = _mm_and_si128(V73, _mm_set1_epi32(252));
        V55 = _mm_and_si128(V73, _mm_set1_epi32(2));
        V56 = _mm_cmpeq_epi32(_mm_and_si128(V75, _mm_set1_epi32(4)), zero);
        V32 = _mm_srli_si128(V32, 4);
        V37 = v8; V15 = V15n; V46 = V46n; V31 = V31n; V51 = V51n; V6 = V6n;
        V17 = V17n; V11 = V11n; V18 = V18n; V13 = V13n;
        V23 = N23; V24 = N24; V26 = N26; V39 = N39; V41 = N41; V42 = N42;
        { const uint32_t o = e4_l0(V46n); sh = o & 0x1Fu; a16 = o << 4; }
        R10 = R65; R9 = R40; R65 = R47; R40 = R48;
        R30 = R30n; R54 = R54n; R44 = _mm_xor_si128(R44, R68);
    } while (--nfast);

    /* hand the loop-carried registers back, in word-value order */
    t[6] = e4_u(V6); t[9] = e4_u(e4_sw(R9)); t[10] = e4_u(e4_sw(R10)); t[11] = e4_u(V11); t[13] = e4_u(V13);
    t[14] = e4_u(_mm_sub_epi32(zero, V46)); t[15] = e4_u(V15); t[16] = e4_u(_mm_slli_epi32(V46, 4)); t[17] = e4_u(V17); t[18] = e4_u(V18);
    t[23] = e4_u(V23); t[24] = e4_u(V24); t[26] = e4_u(V26); t[30] = e4_u(e4_sw(R30)); t[31] = e4_u(V31); t[32] = e4_u(V32);
    t[37] = e4_u(V37); t[39] = e4_u(V39); t[41] = e4_u(V41); t[42] = e4_u(V42); t[44] = e4_u(e4_sw(R44)); t[46] = e4_u(V46);
    t[51] = e4_u(V51); t[52] = e4_u(V52); t[54] = e4_u(e4_sw(R54)); t[55] = e4_u(V55); t[56] = e4_u(V56); t[57] = e4_u(V57);
    t[65] = e4_u(e4_sw(R65)); t[40] = e4_u(e4_sw(R40));
    return 1;
}
