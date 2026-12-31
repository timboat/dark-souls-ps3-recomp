/* edge_hand_8520_v2.inc -- Edge Geometry skinning loop SPU 0x851C / 0x8520 (in function 0x84B8), hand-written, version 2.
 * tools/patch_lifted_outline.py includes it right after tools/native/edge_hand_8520.inc (version 1), whose function it renames to
 * edge_hand_8520_v1; this file provides edge_hand_8520, which the outlined loop calls unless DSR_EDGE_HAND=0.
 *
 * Version 2 runs every iteration but the last one in a fast form and then writes the machine state at that iteration boundary into t[]
 * and calls version 1, which runs the last iteration (and so produces every live-out register).  Version 1 also takes over from the
 * start of the call when an entry condition fails, and from any iteration boundary when a float result leaves the fast range.
 *
 * The techniques of edge_hand_75C0.inc, each an identity:
 *  1. Speculative whole-iteration float check: the six fma are the lean forms of the helper (ok iff |s| bits < 0x7F7FFFFF); an iteration
 *     commits (stores, new state) only if all six are in range.  Otherwise nothing was stored and version 1 runs from here.
 *  2. Host-order shuffles: spu_shufb is swap(select(swap a, swap b, swap c)) and LS loads are swap(memory), so with no control byte >= 0xC0
 *     each source contributes pshufb(source raw bytes, k) and the contributions are OR-ed.  The two-stage shuffle is composed at entry
 *     into one control per source; the four weight shuffles are pshufb + a loop-invariant OR.  Only the fma operands and results are swapped.
 *  3. The next offsets use two scalar byte loads instead of two quadword loads + shuffle (the control's word 0 is checked at entry).
 *  4. No-wrap addressing for the stores and the stream loads, after a one-time check that the whole loop stays inside the local store.
 *  5. The control-derived tables are cached per thread, keyed by the invariant registers.
 * Entry conditions (else version 1 runs the whole call): MXCSR RZ+FZ+DAZ, the counter even and 2 <= it <= 2^21, no control byte >= 0xC0,
 * the offset control of the form above, the no-wrap guard.  x86 only (AVX2 + FMA + SSE4.1 and SPU_LS_NODIAG); other builds call version 1. */

/* Version 2 needs AVX2 + FMA + SSE4.1 and the job unit's SPU_LS_NODIAG (its raw LS accesses omit the diagnostic gate).  tools/patch_lifted_outline.py
 * includes this file on every platform (arm64, DS_AVX2=OFF), so any other build gets version 1, which is portable. */
#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__) && defined(SPU_LS_NODIAG)
#ifdef E85_STATS
extern long g_e85_fast, g_e85_redo, g_e85_v1, g_e85_v2;
#define E85_STAT_FAST() (g_e85_fast++)
#define E85_STAT_REDO() (g_e85_redo++)
#define E85_STAT_V1() (g_e85_v1++)
#define E85_STAT_V2() (g_e85_v2++)
#else
#define E85_STAT_FAST() ((void)0)
#define E85_STAT_REDO() ((void)0)
#define E85_STAT_V1() ((void)0)
#define E85_STAT_V2() ((void)0)
#endif
#define E85_M(a) ((a) & (SPU_LS_MASK & ~0xFu))
typedef __m128i e85_v;
static inline __attribute__((always_inline)) e85_v e85_X(u128 a) { return _mm_loadu_si128((const __m128i*)a._u32); }
static inline __attribute__((always_inline)) u128 e85_U(e85_v v) { u128 r; _mm_storeu_si128((__m128i*)r._u32, v); return r; }
static inline __attribute__((always_inline)) e85_v e85_raw(const uint8_t* ls, uint32_t m) { return _mm_loadu_si128((const __m128i*)(ls + m)); }
static inline __attribute__((always_inline)) void e85_st_raw(uint8_t* ls, uint32_t m, e85_v v) { _mm_storeu_si128((__m128i*)(ls + m), v); }
/* the lean forms (spu__x8rz_fma body), MXCSR RZ+FZ+DAZ; *mx collects the |s| bit patterns of all ops */
static inline __attribute__((always_inline)) __m128 e85_fma_raw(e85_v a, e85_v b, e85_v c, e85_v* mx)
{
    __asm__("" : "+x"(b));
    const __m128 s = _mm_fmadd_ps(_mm_castsi128_ps(a), _mm_castsi128_ps(b), _mm_castsi128_ps(c));
    *mx = _mm_max_epu32(*mx, _mm_and_si128(_mm_castps_si128(s), _mm_set1_epi32(0x7FFFFFFF)));
    __asm__("" : "+x"(*mx));
    return s;
}
/* chain intermediate: s itself.  The helper returns s + 0, which differs from s only in the sign of an exact zero (-0 -> +0); a zero's sign can
 * change the next fma's result only when that fma's product is an exact zero too, and then only the sign of a zero result; the chain ends with
 * the normalising + 0 (e85_fma_last), which erases it.  Nonzero results and the range checks are unaffected. */
static inline __attribute__((always_inline)) e85_v e85_fma(e85_v a, e85_v b, e85_v c, e85_v* mx) { return _mm_castps_si128(e85_fma_raw(a, b, c, mx)); }
/* the last fma of a chain: the helper's s + 0 */
static inline __attribute__((always_inline)) e85_v e85_fma_last(e85_v a, e85_v b, e85_v c, e85_v* mx)
{ return _mm_castps_si128(_mm_add_ps(e85_fma_raw(a, b, c, mx), _mm_setzero_ps())); }

/* per-thread cache of what the invariant registers imply */
typedef struct {
    u128 k26, k66, k67, k80, k81, k82, k83, k87;     /* the key (k26: word 0 only is compared) */
    int have, valid;
    uint32_t i1, i3;                                 /* window byte positions (r26 word 0: zero, i1, zero, i3) */
    e85_v ka, kb, kc;                                /* composed controls of r39 / r38 for the raw quadwords (r45 r44) (r6 r7) (r43 r8) */
    e85_v ka82, b82, ka81, b81;                      /* r24 r22 / r25 r23 = pshufb(raw r17 / r16, ka) | b */
    e85_v m83, k87r;                                 /* raw-order r83, and r87 & ~r83 */
} e85_tab;
typedef struct {
    uint32_t o2, o5, m19, m20, m21, m35, m36;
    e85_v h17, h16, h24, h22, h25, h23;              /* host-order float operands */
} e85_st;

static inline uint32_t e85_sb(u128 u, int i) { return (u._u32[i >> 2] >> (24 - 8 * (i & 3))) & 0xFFu; }   /* SPU byte i */
static inline __attribute__((always_inline)) __m128i e85_diff(const u128* a, const u128* b) { return _mm_xor_si128(e85_X(*a), e85_X(*b)); }
static void __attribute__((noinline)) e85_build(e85_tab* tb)
{
    int ok = 1;
    for (int i = 0; i < 16; i++)
        if (e85_sb(tb->k66, i) >= 0xC0 || e85_sb(tb->k67, i) >= 0xC0 || e85_sb(tb->k81, i) >= 0xC0 || e85_sb(tb->k82, i) >= 0xC0) ok = 0;
    {   const uint32_t b0 = e85_sb(tb->k26, 0), b1 = e85_sb(tb->k26, 1), b2 = e85_sb(tb->k26, 2), b3 = e85_sb(tb->k26, 3);
        if (!(b0 >= 0x80 && b0 < 0xC0 && b2 >= 0x80 && b2 < 0xC0 && b1 < 0x80 && b3 < 0x80)) ok = 0;
        tb->i1 = b1 & 0x1F; tb->i3 = b3 & 0x1F; }
    tb->valid = ok;
    if (!ok) return;
    uint8_t ka[16], kb[16], kc[16], a82[16], B82[16], a81[16], B81[16];
    for (int h = 0; h < 16; h++) { ka[h] = kb[h] = kc[h] = a82[h] = a81[h] = 0x80; B82[h] = B81[h] = 0; }
    for (int i = 0; i < 16; i++) {                       /* output SPU byte i = host byte h = i ^ 3 */
        const int h = i ^ 3;
        uint32_t c = e85_sb(tb->k66, i);
        if (!(c & 0x80)) {
            const uint32_t x = c & 0x1F;
            if (x >= 16) kc[h] = (uint8_t)(x - 16);
            else {
                const uint32_t c2 = e85_sb(tb->k67, (int)x);
                if (!(c2 & 0x80)) { const uint32_t j = c2 & 0x1F; if (j < 16) ka[h] = (uint8_t)j; else kb[h] = (uint8_t)(j - 16); }
            }
        }
        for (int w = 0; w < 2; w++) {
            c = e85_sb(w ? tb->k81 : tb->k82, i);
            if (c & 0x80) continue;
            const uint32_t x = c & 0x1F;
            if (x < 16) (w ? a81 : a82)[h] = (uint8_t)x;
            else (w ? B81 : B82)[h] = (uint8_t)e85_sb(tb->k80, (int)(x - 16));
        }
    }
    tb->ka = _mm_loadu_si128((const __m128i*)ka); tb->kb = _mm_loadu_si128((const __m128i*)kb); tb->kc = _mm_loadu_si128((const __m128i*)kc);
    tb->ka82 = _mm_loadu_si128((const __m128i*)a82); tb->b82 = _mm_loadu_si128((const __m128i*)B82);
    tb->ka81 = _mm_loadu_si128((const __m128i*)a81); tb->b81 = _mm_loadu_si128((const __m128i*)B81);
    const e85_v v83 = e85_X(tb->k83), v87 = e85_X(tb->k87);
    tb->m83 = spu__ls_swap(v83);
    tb->k87r = spu__ls_swap(_mm_andnot_si128(v83, v87));
}

/* One speculative iteration: the fast forms.  Returns 0, leaving *s and the LS untouched, if some lane of some fma is out of range. */
static inline __attribute__((always_inline)) int e85_fast(uint8_t* const ls, const e85_tab* tb, const uint32_t b51, const uint32_t b52,
                                                          const uint32_t b53, e85_st* s)
{
    const uint32_t o2 = s->o2, o5 = s->o5, m19 = s->m19, m20 = s->m20, m21 = s->m21;
    const e85_v R6 = e85_raw(ls, E85_M(b51 + o2)), R7 = e85_raw(ls, E85_M(b51 + o5));
    const e85_v R45 = e85_raw(ls, E85_M(b52 + o2)), R44 = e85_raw(ls, E85_M(b52 + o5));
    const e85_v R43 = e85_raw(ls, E85_M(b53 + o2)), R8 = e85_raw(ls, E85_M(b53 + o5));
    const uint32_t w = ((uint32_t)ls[m20 + tb->i1] << 16) | (uint32_t)ls[m20 + tb->i3];
    const e85_v X17 = e85_raw(ls, m21), X16 = e85_raw(ls, m21 + 0x10);
    const e85_v M83 = tb->m83, K87 = tb->k87r;
    const e85_v Q98 = _mm_and_si128(R6, M83), Q97 = _mm_and_si128(R7, M83), Q28 = _mm_and_si128(R45, M83), Q9 = _mm_and_si128(R44, M83);
    const e85_v Q34 = _mm_or_si128(_mm_and_si128(R43, M83), K87), Q33 = _mm_or_si128(_mm_and_si128(R8, M83), K87);
    const e85_v F39 = _mm_or_si128(_mm_or_si128(_mm_shuffle_epi8(R45, tb->ka), _mm_shuffle_epi8(R6, tb->kb)), _mm_shuffle_epi8(R43, tb->kc));
    const e85_v F38 = _mm_or_si128(_mm_or_si128(_mm_shuffle_epi8(R44, tb->ka), _mm_shuffle_epi8(R7, tb->kb)), _mm_shuffle_epi8(R8, tb->kc));
    e85_v mx = _mm_setzero_si128();
    const e85_v F29 = e85_fma(s->h17, spu__ls_swap(Q34), F39, &mx);
    const e85_v F27 = e85_fma(s->h16, spu__ls_swap(Q33), F38, &mx);
    const e85_v F14 = e85_fma(s->h24, spu__ls_swap(Q28), F29, &mx);
    const e85_v F13 = e85_fma(s->h22, spu__ls_swap(Q9), F27, &mx);
    const e85_v F11 = e85_fma_last(s->h25, spu__ls_swap(Q98), F14, &mx);
    const e85_v F31 = e85_fma_last(s->h23, spu__ls_swap(Q97), F13, &mx);
    if (__builtin_expect(_mm_movemask_ps(_mm_castsi128_ps(_mm_cmplt_epi32(mx, _mm_set1_epi32(0x7F7FFFFF)))) != 0xF, 0)) return 0;
    E85_STAT_FAST();
    e85_st_raw(ls, m19 + 0x50, Q97); e85_st_raw(ls, m19 + 0x0, Q34); e85_st_raw(ls, m19 + 0x10, Q28);
    e85_st_raw(ls, m19 + 0x20, Q98); e85_st_raw(ls, m19 + 0x30, Q33); e85_st_raw(ls, m19 + 0x40, Q9);
    e85_st_raw(ls, s->m35 + 0x0, spu__ls_swap(F11)); e85_st_raw(ls, s->m35 + 0x10, spu__ls_swap(F31));
    const uint32_t n5 = w * 48u;
    s->o5 = n5; s->o2 = (n5 << 16) | (n5 >> 16);
    s->m19 = m19 + 96; s->m20 = m20 + 32; s->m21 = m21 + 32; s->m35 = s->m36; s->m36 += 32;
    s->h17 = spu__ls_swap(X17); s->h16 = spu__ls_swap(X16);
    s->h24 = _mm_or_si128(_mm_shuffle_epi8(X17, tb->ka82), tb->b82); s->h22 = _mm_or_si128(_mm_shuffle_epi8(X16, tb->ka82), tb->b82);
    s->h25 = _mm_or_si128(_mm_shuffle_epi8(X17, tb->ka81), tb->b81); s->h23 = _mm_or_si128(_mm_shuffle_epi8(X16, tb->ka81), tb->b81);
    return 1;
}
static inline __attribute__((always_inline)) u128 e85_add_lanes(u128 a, uint32_t d)
{
    u128 r; for (int i = 0; i < 4; i++) r._u32[i] = a._u32[i] + d; return r;
}

static void __attribute__((noinline)) edge_hand_8520(spu_context* ctx, uint8_t* const ls, u128* t)
{
#define T_(n) t[E8520_##n]
    static _Thread_local e85_tab tb;
    const uint32_t v = T_(18)._u32[0];
    const uint32_t b51 = T_(51)._u32[0], b52 = T_(52)._u32[0], b53 = T_(53)._u32[0];
    const uint32_t n = (v >> 1) - 1u;                 /* lean iterations, when v is even and >= 2 */
    int ok = (_mm_getcsr() & 0xE040u) == 0xE040u && (v & 1u) == 0 && v >= 2 && v <= (1u << 21);
    if (ok) {
        const __m128i dd = _mm_or_si128(_mm_or_si128(_mm_or_si128(e85_diff(&tb.k26, &T_(26)), e85_diff(&tb.k66, &T_(66))), _mm_or_si128(e85_diff(&tb.k67, &T_(67)), e85_diff(&tb.k80, &T_(80)))),
                                        _mm_or_si128(_mm_or_si128(e85_diff(&tb.k81, &T_(81)), e85_diff(&tb.k82, &T_(82))), _mm_or_si128(e85_diff(&tb.k83, &T_(83)), e85_diff(&tb.k87, &T_(87)))));
        if (!(tb.have && _mm_testz_si128(dd, dd))) {
            tb.k26 = T_(26); tb.k66 = T_(66); tb.k67 = T_(67); tb.k80 = T_(80); tb.k81 = T_(81); tb.k82 = T_(82); tb.k83 = T_(83); tb.k87 = T_(87);
            tb.have = 1;
            e85_build(&tb);
        }
        ok = tb.valid;
    }
    e85_st st;
    st.o2 = T_(2)._u32[0]; st.o5 = T_(5)._u32[0];
    st.m19 = T_(19)._u32[0] & (SPU_LS_MASK & ~0xFu); st.m20 = T_(20)._u32[0] & (SPU_LS_MASK & ~0xFu); st.m21 = T_(21)._u32[0] & (SPU_LS_MASK & ~0xFu);
    st.m35 = T_(35)._u32[0] & (SPU_LS_MASK & ~0xFu); st.m36 = T_(36)._u32[0] & (SPU_LS_MASK & ~0xFu);
    if (ok && n > 0) {      /* no-wrap guard: every lean iteration's stores and r20 / r21 loads stay below the end of the LS */
        const uint64_t lim = SPU_LS_MASK & ~0xFu, N1 = n - 1u;
        ok = (uint64_t)st.m19 + 96u * N1 + 0x50u <= lim && (uint64_t)st.m20 + 32u * N1 + 0x10u <= lim && (uint64_t)st.m21 + 32u * N1 + 0x10u <= lim &&
             (uint64_t)st.m35 + 0x10u <= lim && (n < 2 || (uint64_t)st.m36 + 32u * (n - 2u) + 0x10u <= lim);
    }
    if (!ok) { E85_STAT_V1(); edge_hand_8520_v1(ctx, ls, t); return; }
    E85_STAT_V2();
    st.h17 = e85_X(T_(17)); st.h16 = e85_X(T_(16)); st.h24 = e85_X(T_(24)); st.h22 = e85_X(T_(22)); st.h25 = e85_X(T_(25)); st.h23 = e85_X(T_(23));
    uint32_t k = 0;
    while (k < n && __builtin_expect(e85_fast(ls, &tb, b51, b52, b53, &st), 1)) k++;
    if (k < n) E85_STAT_REDO();      /* iteration k has a float outside the fast range: nothing of it is done, version 1 goes on */
    /* ---- the state at the top of iteration k, for version 1 ---- */
    if (k) {
        T_(2)._u32[0] = st.o2; T_(5)._u32[0] = st.o5;     /* only lane 0 is read before they are rewritten */
        T_(16) = e85_U(st.h16); T_(17) = e85_U(st.h17); T_(22) = e85_U(st.h22); T_(23) = e85_U(st.h23);
        T_(24) = e85_U(st.h24); T_(25) = e85_U(st.h25);
        T_(18) = e85_add_lanes(T_(18), (uint32_t)(-2 * (int32_t)k));
        T_(19) = e85_add_lanes(T_(19), 96u * k); T_(20) = e85_add_lanes(T_(20), 32u * k); T_(21) = e85_add_lanes(T_(21), 32u * k);
        T_(35) = e85_add_lanes(T_(36), 32u * (k - 1u));
        T_(36) = e85_add_lanes(T_(36), 32u * k);
    }
    edge_hand_8520_v1(ctx, ls, t);
    if (k) ctx->pc = 0x851C;
#undef T_
}
#else
static void __attribute__((noinline)) edge_hand_8520(spu_context* ctx, uint8_t* const ls, u128* t) { edge_hand_8520_v1(ctx, ls, t); }
#endif
