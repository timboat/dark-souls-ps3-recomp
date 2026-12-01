/* edge_hand_8520.inc -- Edge Geometry skinning loop SPU 0x851C / 0x8520 (in function 0x84B8), hand-written.
 * Included into the Edge job's spu_recomp.c by tools/patch_lifted_outline.py, which calls it from the outlined
 * loop (edge_loop_000084B8_00008520) unless DSR_EDGE_HAND=0.
 *
 * Exact by construction: every value is the same spu_* helper applied to the same inputs as in the lifted loop
 * (the lean checked float forms included); what changes is only how the loop is held:
 *  - the address registers (r19, r20, r21, r36 and the bone-table bases r51..r53) are kept as plain integers next
 *    to their vectors, so no LS access extracts a vector lane (spu_ai adds the same immediate to every lane, so
 *    lane 0 of the vector and the integer advance together);
 *  - iterations before the last compute only what the next iteration and the stores need; the last iteration
 *    (known up front: the counter r18 reaches 0 in it) runs the whole body and leaves every register as the lifted
 *    loop leaves it.
 * LS loads all precede LS stores within an iteration, as in the lifted body, and the stores keep its order.
 *
 * Register array t[] layout (the outlined function's): asserted by the outliner. */
enum { E8520_2, E8520_3, E8520_4, E8520_5, E8520_6, E8520_7, E8520_8, E8520_9, E8520_11, E8520_13, E8520_14,
       E8520_15, E8520_16, E8520_17, E8520_18, E8520_19, E8520_20, E8520_21, E8520_22, E8520_23, E8520_24,
       E8520_25, E8520_26, E8520_27, E8520_28, E8520_29, E8520_30, E8520_31, E8520_33, E8520_34, E8520_35,
       E8520_36, E8520_38, E8520_39, E8520_40, E8520_41, E8520_42, E8520_43, E8520_44, E8520_45, E8520_51,
       E8520_52, E8520_53, E8520_66, E8520_67, E8520_80, E8520_81, E8520_82, E8520_83, E8520_84, E8520_85,
       E8520_87, E8520_97, E8520_98, E8520_N };

static void __attribute__((noinline)) edge_hand_8520(spu_context* ctx, uint8_t* const ls, u128* t)
{
#define T_(n) t[E8520_##n]
    /* loop invariants */
    const u128 r26 = T_(26), r66 = T_(66), r67 = T_(67), r80 = T_(80), r81 = T_(81), r82 = T_(82);
    const u128 r83 = T_(83), r87 = T_(87);
    const uint32_t b51 = T_(51)._u32[0], b52 = T_(52)._u32[0], b53 = T_(53)._u32[0];
    /* carried */
    u128 r2 = T_(2), r5 = T_(5), r16 = T_(16), r17 = T_(17), r18 = T_(18);
    u128 r22 = T_(22), r23 = T_(23), r24 = T_(24), r25 = T_(25);
    u128 r19 = T_(19), r20 = T_(20), r21 = T_(21), r35 = T_(35), r36 = T_(36);
    uint32_t a19 = r19._u32[0], a20 = r20._u32[0], a21 = r21._u32[0], a35 = r35._u32[0];
    int looped = 0;
    for (;;) {
        const int last = (uint32_t)(r18._u32[0] - 2u) == 0;   /* r18 = spu_ai(r18, -2), then the back edge tests it */
        if (__builtin_expect(last, 0)) break;
        /* ---- a lean iteration: the stores and what the next iteration reads ---- */
        const uint32_t o2 = r2._u32[0], o5 = r5._u32[0];
        const u128 r6  = spu_ls_read128_b(ctx, ls, b51 + o2);
        const u128 r7  = spu_ls_read128_b(ctx, ls, b51 + o5);
        const u128 r45 = spu_ls_read128_b(ctx, ls, b52 + o2);
        const u128 r44 = spu_ls_read128_b(ctx, ls, b52 + o5);
        const u128 r43 = spu_ls_read128_b(ctx, ls, b53 + o2);
        const u128 r8  = spu_ls_read128_b(ctx, ls, b53 + o5);
        const u128 r84l = spu_ls_read128_b(ctx, ls, a20 + 0x0);
        const u128 r40 = spu_ls_read128_b(ctx, ls, a20 + 0x10);
        const u128 r17n = spu_ls_read128_b(ctx, ls, a21 + 0x0);
        const u128 r16n = spu_ls_read128_b(ctx, ls, a21 + 0x10);
        const u128 r98 = spu_selb(r83, r6, r83);
        const u128 r97 = spu_selb(r83, r7, r83);
        const u128 r28 = spu_selb(r83, r45, r83);
        const u128 r42 = spu_shufb(r45, r6, r67);
        const u128 r9  = spu_selb(r83, r44, r83);
        const u128 r41 = spu_shufb(r44, r7, r67);
        const u128 r34 = spu_selb(r87, r43, r83);
        const u128 r33 = spu_selb(r87, r8, r83);
        const u128 r39 = spu_shufb(r42, r43, r66);
        const u128 r38 = spu_shufb(r41, r8, r66);
        const u128 r29 = spu_fma(r17, r34, r39);
        const u128 r30 = spu_shufb(r84l, r40, r26);
        const u128 r27 = spu_fma(r16, r33, r38);
        const u128 r14 = spu_fma(r24, r28, r29);
        const u128 r13 = spu_fma(r22, r9, r27);
        const u128 r11 = spu_fma(r25, r98, r14);
        const u128 r31 = spu_fma(r23, r97, r13);
        spu_ls_write128_b(ctx, ls, a19 + 0x50, r97);
        spu_ls_write128_b(ctx, ls, a19 + 0x0, r34);
        spu_ls_write128_b(ctx, ls, a19 + 0x10, r28);
        spu_ls_write128_b(ctx, ls, a19 + 0x20, r98);
        spu_ls_write128_b(ctx, ls, a19 + 0x30, r33);
        spu_ls_write128_b(ctx, ls, a19 + 0x40, r9);
        spu_ls_write128_b(ctx, ls, a35 + 0x0, r11);        /* r35: the entry value, then r36 of the previous iteration */
        spu_ls_write128_b(ctx, ls, a35 + 0x10, r31);
        /* carried state for the next iteration */
        r5  = spu_a(spu_shli(r30, 5), spu_shli(r30, 4));
        r2  = spu_roti(r5, 16);
        r18 = spu_ai(r18, -2);
        r19 = spu_ai(r19, 96);  a19 += 96;
        r20 = spu_ai(r20, 32);  a20 += 32;
        r21 = spu_ai(r21, 32);  a21 += 32;
        r17 = r17n; r16 = r16n;
        r24 = spu_shufb(r17, r80, r82);
        r22 = spu_shufb(r16, r80, r82);
        r25 = spu_shufb(r17, r80, r81);
        r23 = spu_shufb(r16, r80, r81);
        /* end of body: r35 = r36, r84 = r36; then 0x851C: r36 = r84 + 32 */
        r35 = r36; a35 = r35._u32[0];
        r36 = spu_ai(r36, 32);
        looped = 1;
    }
    /* ---- the last iteration, whole, as the lifted body runs it ---- */
    {
        u128 r3, r4, r6, r7, r8, r9, r11, r13, r14, r15, r27, r28, r29, r30, r31, r33, r34, r38, r39, r40, r41,
             r42, r43, r44, r45, r84, r85, r97, r98;
        r15 = spu_ai(r21, 32);
        r6 = spu_ls_read128_b(ctx, ls, b51 + r2._u32[0]);
        r85 = spu_ai(r19, 96);
        r7 = spu_ls_read128_b(ctx, ls, b51 + r5._u32[0]);
        r18 = spu_ai(r18, -2);
        r45 = spu_ls_read128_b(ctx, ls, b52 + r2._u32[0]);
        r44 = spu_ls_read128_b(ctx, ls, b52 + r5._u32[0]);
        r43 = spu_ls_read128_b(ctx, ls, b53 + r2._u32[0]);
        r2 = spu_ai(r20, 32);
        r8 = spu_ls_read128_b(ctx, ls, b53 + r5._u32[0]);
        r98 = spu_selb(r83, r6, r83);
        r97 = spu_selb(r83, r7, r83);
        r84 = spu_ls_read128_b(ctx, ls, r20._u32[0] + 0x0);
        r28 = spu_selb(r83, r45, r83);
        r42 = spu_shufb(r45, r6, r67);
        r9 = spu_selb(r83, r44, r83);
        r41 = spu_shufb(r44, r7, r67);
        r34 = spu_selb(r87, r43, r83);
        r40 = spu_ls_read128_b(ctx, ls, r20._u32[0] + 0x10);
        r33 = spu_selb(r87, r8, r83);
        r20 = spu_shlqbyi(r2, 0);
        r39 = spu_shufb(r42, r43, r66);
        r38 = spu_shufb(r41, r8, r66);
        r29 = spu_fma(r17, r34, r39);
        r30 = spu_shufb(r84, r40, r26);
        r27 = spu_fma(r16, r33, r38);
        r17 = spu_ls_read128_b(ctx, ls, r21._u32[0] + 0x0);
        r84 = spu_ori(r36, 0);
        r16 = spu_ls_read128_b(ctx, ls, r21._u32[0] + 0x10);
        r21 = spu_ori(r15, 0);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x50, r97);
        r3 = spu_shli(r30, 4);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x0, r34);
        r4 = spu_shli(r30, 5);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x10, r28);
        r14 = spu_fma(r24, r28, r29);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x20, r98);
        r13 = spu_fma(r22, r9, r27);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x30, r33);
        spu_ls_write128_b(ctx, ls, r19._u32[0] + 0x40, r9);
        r5 = spu_a(r4, r3);
        r19 = spu_ori(r85, 0);
        r24 = spu_shufb(r17, r80, r82);
        r2 = spu_roti(r5, 16);
        r22 = spu_shufb(r16, r80, r82);
        r11 = spu_fma(r25, r98, r14);
        r25 = spu_shufb(r17, r80, r81);
        r31 = spu_fma(r23, r97, r13);
        r23 = spu_shufb(r16, r80, r81);
        spu_ls_write128_b(ctx, ls, r35._u32[0] + 0x0, r11);
        spu_ls_write128_b(ctx, ls, r35._u32[0] + 0x10, r31);
        r35 = spu_ori(r36, 0);
        T_(2) = r2; T_(3) = r3; T_(4) = r4; T_(5) = r5; T_(6) = r6; T_(7) = r7; T_(8) = r8; T_(9) = r9;
        T_(11) = r11; T_(13) = r13; T_(14) = r14; T_(15) = r15; T_(16) = r16; T_(17) = r17; T_(18) = r18;
        T_(19) = r19; T_(20) = r20; T_(21) = r21; T_(22) = r22; T_(23) = r23; T_(24) = r24; T_(25) = r25;
        T_(27) = r27; T_(28) = r28; T_(29) = r29; T_(30) = r30; T_(31) = r31; T_(33) = r33; T_(34) = r34;
        T_(35) = r35; T_(36) = r36; T_(38) = r38; T_(39) = r39; T_(40) = r40; T_(41) = r41; T_(42) = r42;
        T_(43) = r43; T_(44) = r44; T_(45) = r45; T_(84) = r84; T_(85) = r85; T_(97) = r97; T_(98) = r98;
    }
    if (looped) ctx->pc = 0x851C;
#undef T_
}
