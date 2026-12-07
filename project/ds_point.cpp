// ds_point.cpp -- menu pointing for Dark Souls (BLUS30782 v1.00): the menu item under the mouse arrow gets selected,
// and a click on it confirms (cellPad.c's click rule). Ported from the Demon's Souls port's (its NOTES fix 93); the
// hooks in the lifted code come from tools/patch_lifted_point.py (draw loops, input gate) and
// tools/patch_lifted_menumask.py (menu mask changes). DS_POINT=0 turns it off (the plain menu mouse stays).
//
// Item rectangles: the dialog draw loops draw every menu item as a Null shape named cursor%d_%d, button%d_%d,
// list_cursor%d_%d or cursor_button%d_%d (the same names as Demon's Souls'), right after putting the dialog's world
// matrix at drawer+0x30 (drawer class 017C84D8):
//   func_0110F508 / func_0110F504 (Demon's Souls func_00F5F878): dialog r21, child r28, drawer r31, the child's
//                 rect on the stack at r1+0x1B0 (Demon's Souls 0x19C);
//   func_0110E750 (Demon's Souls func_00F5EAC0): dialog r15, child r31, drawer r19, rect r1+0x174.
// The rect through the matrix is the item's rectangle in 1280x720 menu units (checked against frame dumps: the
// inventory rows and the Start tabs). Child: +0x18 flags (0x40000000 = shown), +0x1C its name (char**).
//
// Focus: only the dialog that has input calls the input gate func_01109940 (Demon's Souls func_00F55A18) with
// dlg+0xA4 bit 31 set (Demon's Souls +0xA0: Dark Souls' base dialog fields sit 4 bytes later). Each focused
// dialog's class step then moves its selection the game's own way, so its sound, help text and highlight follow.
//
// DS_POINT_LOG=1 logs the drawn items (every DS_POINT_EVERY frames, default 30), the focused dialogs and the moves.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "ppu_recomp.h"

extern "C" {
extern uint8_t* vm_base;
unsigned ps3_ld_frame_index(void);
int ps3_host_pointer(float* x, float* y, unsigned* seq);   // cellPad.c: the arrow, while the mouse has authority
int ps3_host_pointer_pos(float* x, float* y);              // cellPad.c: the arrow, authority or not
void ps3_host_point_hit(int state);                        // cellPad.c: what a click would land on
void ps3_host_menu_step(int dx, int dy);                   // cellPad.c: d-pad presses for the game (+x right, +y down)
void ps3_indirect_call(ppu_context* ctx);
extern PPU_THREAD_LOCAL void (*g_trampoline_fn)(void*);
}

static inline uint32_t rd32(uint32_t a) { const uint8_t* p = vm_base + a; return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static inline uint16_t rd16(uint32_t a) { const uint8_t* p = vm_base + a; return (uint16_t)(p[0] << 8 | p[1]); }
static inline uint8_t rd8(uint32_t a) { return vm_base[a]; }
static inline void wr32(uint32_t a, uint32_t v) { uint8_t* p = vm_base + a; p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v; }
static inline float rdf(uint32_t a) { const uint32_t u = rd32(a); float f; memcpy(&f, &u, 4); return f; }
static inline int ok_ea(uint32_t a) { return a >= 0x10000u && a < 0x20000000u; }

static void ds_pt_str(uint32_t p, char* out, int n)
{
    int i = 0;
    if (ok_ea(p)) {
        const int wide = rd8(p) == 0 && rd8(p + 1) != 0;   // the game's names are mostly UTF-16BE
        for (; i < n - 1; i++) {
            const unsigned ch = wide ? rd16(p + 2 * i) : rd8(p + i);
            if (!ch) break;
            out[i] = (ch >= 32 && ch < 127) ? (char)ch : '?';
        }
    }
    out[i] = 0;
}
static void ds_pt_dlg_name(uint32_t dlg, char* out, int n)
{
    out[0] = 0;
    if (!ok_ea(dlg) || rd32(dlg + 0xDC) != 3) return;
    const uint32_t s = rd32(dlg + 0xD8) + 8;
    if (ok_ea(s)) ds_pt_str(rd32(s + 0x18) > 7 ? rd32(s + 4) : s + 4, out, n);
}

static int ds_pt_log_on(void)
{
    static int on = -1;
    if (on < 0) { const char* e = std::getenv("DS_POINT_LOG"); on = (e && *e && *e != '0') ? 1 : 0; }
    return on;
}
static int ds_pt_on(void)
{
    static int on = -1;
    if (on < 0) { const char* e = std::getenv("DS_POINT"); on = (e && *e == '0') ? 0 : 1; }
    return on;
}

// ---- the item table -------------------------------------------------------------------------------------------
// Every drawn item with its rectangle, owning dialog and the frame it was last drawn in; an entry is current while
// it was drawn in the last few frames (the draw loop and the input run on the game thread, the frame count on the
// render thread: no per-step swap needed).
enum { PK_CURSOR = 1, PK_BUTTON0 = 2, PK_LIST = 3, PK_TAB = 4, PK_BUTTON = 5 };
#define PK(k) (1u << (k))
struct ds_pt_ent { uint32_t dlg, vt, child; unsigned frame; uint8_t kind, row, col; float l, t, r, b; };
static ds_pt_ent g_tab[1024];
static int g_n;
static unsigned g_mask_frame;     // the frame the menu mask last changed (open / slide animations settle first)

static int ds_pt_parse(const char* cn, uint8_t* kind, uint8_t* row, uint8_t* col)
{
    int a = 0, b = 0;
    if (std::sscanf(cn, "cursor_button%d_%d", &a, &b) == 2) { *kind = PK_BUTTON0; *row = (uint8_t)a; *col = (uint8_t)b; return 1; }
    if (!std::strncmp(cn, "cursor_button", 13) && std::sscanf(cn + 13, "%d", &a) == 1) { *kind = PK_BUTTON0; *row = 0; *col = (uint8_t)a; return 1; }
    if (std::sscanf(cn, "list_cursor%d_%d", &a, &b) == 2) { *kind = PK_LIST; *row = (uint8_t)a; *col = (uint8_t)b; return 1; }
    if (std::sscanf(cn, "tab_cursor%d_%d", &a, &b) == 2) { *kind = PK_TAB; *row = (uint8_t)a; *col = (uint8_t)b; return 1; }
    if (std::sscanf(cn, "cursor%d_%d", &a, &b) == 2) { *kind = PK_CURSOR; *row = (uint8_t)a; *col = (uint8_t)b; return 1; }
    if (std::sscanf(cn, "button%d_%d", &a, &b) == 2) { *kind = PK_BUTTON; *row = (uint8_t)a; *col = (uint8_t)b; return 1; }
    return 0;
}

static void ds_pt_record(uint32_t dlg, uint32_t child, uint32_t drawer, uint32_t rect)
{
    if (rd32(drawer) != 0x017C84D8u) return;
    if (!(rd32(child + 0x18) & 0x40000000u)) return;   // hidden
    const uint32_t h = rd32(child + 0x1C);
    const uint32_t np = ok_ea(h) ? rd32(h) : 0;
    if (!ok_ea(np)) return;
    char cn[32];
    ds_pt_str(np, cn, sizeof cn);
    uint8_t kind, row, col;
    if (!ds_pt_parse(cn, &kind, &row, &col)) return;
    float m[16];
    for (int k = 0; k < 16; k++) m[k] = rdf(drawer + 0x30 + 4 * k);
    const float l = rdf(rect), t = rdf(rect + 4), r = rdf(rect + 8), b = rdf(rect + 12);
    const unsigned f = ps3_ld_frame_index();
    int slot = -1, oldest = 0;
    for (int i = 0; i < g_n; i++) {
        if (g_tab[i].child == child && g_tab[i].dlg == dlg) { slot = i; break; }
        if (g_tab[i].frame < g_tab[oldest].frame) oldest = i;
    }
    if (slot < 0) slot = g_n < 1024 ? g_n++ : oldest;
    ds_pt_ent* e = &g_tab[slot];
    e->dlg = dlg; e->vt = rd32(dlg); e->child = child; e->frame = f; e->kind = kind; e->row = row; e->col = col;
    e->l = l * m[0] + t * m[4] + m[12]; e->t = l * m[1] + t * m[5] + m[13];
    e->r = r * m[0] + b * m[4] + m[12]; e->b = r * m[1] + b * m[5] + m[13];
}

static int ds_pt_current(const ds_pt_ent* e) { return ps3_ld_frame_index() - e->frame <= 3u; }

// the item of one of `kinds` in dialog dlg under (x, y): 1 = hit
static int ds_pt_find_at(uint32_t dlg, unsigned kinds, float x, float y, int* row, int* col)
{
    int hit = 0;
    for (int i = 0; i < g_n; i++) {
        const ds_pt_ent* e = &g_tab[i];
        if (e->dlg != dlg || !(PK(e->kind) & kinds) || !ds_pt_current(e)) continue;
        if (x >= e->l && x < e->r && y >= e->t && y < e->b) { *row = e->row; *col = e->col; hit = 1; }
    }
    return hit;
}
static int ds_pt_settled(void) { return ps3_ld_frame_index() - g_mask_frame >= 8u; }
// the item under the arrow, authority or not (for the click rule's hit state)
static int ds_pt_find(uint32_t dlg, unsigned kinds, int* row, int* col)
{
    float x, y;
    if (!ds_pt_settled() || !ps3_host_pointer_pos(&x, &y)) return 0;
    return ds_pt_find_at(dlg, kinds, x, y, row, col);
}

extern "C" void ds_pt_rect(uint32_t dlg, uint32_t child, uint32_t drawer, uint32_t rect, int site)
{
    if (!ok_ea(child) || !ok_ea(drawer) || !ok_ea(rect) || !ok_ea(dlg)) return;
    if (ds_pt_on()) ds_pt_record(dlg, child, drawer, rect);
    if (!ds_pt_log_on()) return;
    static unsigned every = 0;
    if (!every) { const char* e = std::getenv("DS_POINT_EVERY"); every = (e && atoi(e) > 0) ? (unsigned)atoi(e) : 30; }
    if (ps3_ld_frame_index() % every) return;
    char cn[48] = "", dn[48] = "";
    { const uint32_t h = rd32(child + 0x1C); ds_pt_str(ok_ea(h) ? rd32(h) : 0, cn, sizeof cn); }
    ds_pt_dlg_name(dlg, dn, sizeof dn);
    float m[16];
    for (int k = 0; k < 16; k++) m[k] = rdf(drawer + 0x30 + 4 * k);
    const float l = rdf(rect), t = rdf(rect + 4), r = rdf(rect + 8), b = rdf(rect + 12);
    const float sl = l * m[0] + t * m[4] + m[12], st = l * m[1] + t * m[5] + m[13];
    const float sr = r * m[0] + b * m[4] + m[12], sb = r * m[1] + b * m[5] + m[13];
    std::fprintf(stderr, "[pt-rect] f=%u s=%d dlg=%08X vt=%08X dn=%s act=%u a4=%08X ch=%08X cn=%s fl=%08X drw=%08X "
                 "loc=(%.1f,%.1f,%.1f,%.1f) scr=(%.1f,%.1f,%.1f,%.1f)\n",
                 ps3_ld_frame_index(), site, dlg, rd32(dlg), dn, rd8(dlg + 0x98), rd32(dlg + 0xA4), child, cn,
                 rd32(child + 0x18), rd32(drawer), l, t, r, b, sl, st, sr, sb);
}

// The hit state cellPad.c's click rule reads: 1 = over the selected item, 2 = over another item, 0 = over no item,
// -1 = no pointing-aware dialog has focus (then a click confirms anywhere, the plain menu mouse).
static unsigned g_pub_frame;
static int g_pub_state = -1;
static void ds_pt_publish(int state)
{
    g_pub_frame = ps3_ld_frame_index();
    if (state != g_pub_state) { g_pub_state = state; ps3_host_point_hit(state); }
}

// The menu manager (the object func_00A7DB30 reads the open menus from): **(*(TOC - 0x6C3C) - 0x8000), TOC 0x019729C0.
static uint32_t ds_pt_menuman(void)
{
    const uint32_t t = rd32(0x019729C0u - 0x6C3Cu);
    const uint32_t g = ok_ea(t - 0x8000u) ? rd32(t - 0x8000u) : 0;
    return ok_ea(g) ? rd32(g) : 0;
}

// patch_lifted_menumask.py: every menu mask the game computes (many times a frame)
extern "C" void ds_pt_mask(unsigned mask)
{
    static unsigned last = 0xFFFFFFFFu;
    const unsigned f = ps3_ld_frame_index();
    if (mask != last) { last = mask; g_mask_frame = f; }
    if (ds_pt_log_on() && mask) {   // the menu manager's words that change while menus are open (finding their params)
        static uint32_t prev[0x100]; static unsigned pf = 0xFFFFFFFFu;
        const uint32_t mm = ds_pt_menuman();
        if (f % 120 == 0 && f != pf) {
            const uint32_t t = rd32(0x019729C0u - 0x6C3Cu);
            std::fprintf(stderr, "[pt-mm] f=%u toc=%08X t-8000=%08X mm=%08X +34=%08X +5C=%08X mask=%08X\n", f, t,
                         ok_ea(t - 0x8000u) ? rd32(t - 0x8000u) : 0, mm, ok_ea(mm) ? rd32(mm + 0x34) : 0,
                         ok_ea(mm) ? rd32(mm + 0x5C) : 0, mask);
        }
        if (ok_ea(mm) && f != pf) {
            for (int i = 0; i < 0x100; i++) {
                const uint32_t v = rd32(mm + 4 * i);
                if (pf != 0xFFFFFFFFu && v != prev[i])
                    std::fprintf(stderr, "[pt-mm] f=%u mm=%08X +0x%03X: %08X -> %08X\n", f, mm, 4 * i, prev[i], v);
                prev[i] = v;
            }
            pf = f;
        }
    }
    if (g_pub_state != -1 && f - g_pub_frame > 2u) { g_pub_state = -1; ps3_host_point_hit(-1); }   // no focused list now
}

// ---- calling the game's own functions from a hook (as the Demon's Souls port does) -----------------------------
static void ds_pt_drain(ppu_context* ctx)
{
    while (g_trampoline_fn) { void (*tf)(void*) = g_trampoline_fn; g_trampoline_fn = 0; tf((void*)ctx); }
}
// obj->vtable[slot_off](obj, r4, r5), on a stack below the hooked function's, everything restored after
static void ds_pt_vcall(ppu_context* ctx, uint32_t obj, uint32_t slot_off, uint64_t r4, uint64_t r5)
{
    ppu_context save = *ctx;
    ctx->gpr[1] -= 0x400; ctx->lr = 0x01109940;
    const uint32_t opd = rd32(rd32(obj) + slot_off);
    ctx->gpr[3] = obj; ctx->gpr[4] = r4; ctx->gpr[5] = r5;
    ctx->ctr = rd32(opd);
    ctx->gpr[2] = rd32(opd + 4);
    ps3_indirect_call(ctx); ds_pt_drain(ctx);
    *ctx = save;
}
static void ds_pt_log_apply(const char* what, uint32_t dlg, int from, int to)
{
    if (ds_pt_log_on()) std::fprintf(stderr, "[pt-apply] f=%u %s dlg=%08X %d -> %d\n", ps3_ld_frame_index(), what, dlg, from, to);
}

static void ds_pt_publish(int state);
// One pointing step for an "index field" selection: publish the hit state; on a new pointer move over another item
// return 1 with *want.
static int ds_pt_index(uint32_t self, unsigned kinds, int use_col, int cur, int count, int* want, unsigned* done_seq)
{
    int r, c; unsigned seq;
    const int over = ds_pt_find(self, kinds, &r, &c);
    const int k = use_col ? c : r;
    const int valid = over && k >= 0 && k < count;
    ds_pt_publish(valid ? (k == cur ? 1 : 2) : 0);
    if (!valid || k == cur) return 0;
    float x, y;
    if (!ps3_host_pointer(&x, &y, &seq) || seq == *done_seq) return 0;
    *done_seq = seq; *want = k;
    return 1;
}

// The input gate func_01109940(dlg, id): a dialog's input handler calls it only while it has focus. The place for a
// per-class pointing step (once per dialog per frame).
extern "C" void ds_pt_apply_gate(ppu_context* ctx)
{
    static int busy;
    static uint32_t last_self; static unsigned last_frame = 0xFFFFFFFFu;
    if (busy || !ds_pt_on()) return;
    const uint32_t self = (uint32_t)ctx->gpr[3];
    if (!ok_ea(self) || (int32_t)rd32(self + 0xA4) >= 0) return;   // only the dialog with input
    const unsigned f = ps3_ld_frame_index();
    if (self == last_self && f == last_frame) return;
    last_self = self; last_frame = f;
    const uint32_t vt = rd32(self);
    if (!ok_ea(vt)) return;
    busy = 1;
    const uint32_t vf34 = rd32(rd32(vt + 0x88));
    if (ds_pt_log_on() && f % 10 == 0 && vt != 0x017C1918u) {   // 017C1918: the HUD slots (always focused in play)
        char dn[48]; ds_pt_dlg_name(self, dn, sizeof dn);
        char fl[200]; int n = 0;
        for (uint32_t o = 0xE8; o <= 0x114 && n < 190; o += 4) n += std::snprintf(fl + n, sizeof fl - n, " %X", rd32(self + o));
        std::fprintf(stderr, "[pt-gate] f=%u dlg=%08X vt=%08X dn=%s vf33=%08X vf34=%08X vf35=%08X id=0x%X E8..114:%s\n",
                     f, self, vt, dn, rd32(rd32(vt + 0x84)), vf34, rd32(rd32(vt + 0x8C)), (unsigned)ctx->gpr[4], fl);
    }
    if (vt == 0x017C1238u) {
        // The Start menu panel (Demon's Souls' DsMenuDlgStartTab): four tabs cursor0_0..cursor0_3; the tab is the menu
        // manager's parameter 0x4B (mm+0x14+0x4B*4 = +0x140, Demon's Souls' slot too). It moves only by input, so the
        // pointer asks cellPad.c for that many left / right presses (ps3_host_menu_step): the game's own sound and
        // highlight. No new request while earlier presses are still on their way.
        static unsigned done = 0xFFFFFFFFu, pend_frame;
        static int pend = -1;
        const uint32_t mm = ds_pt_menuman();
        const int cur = ok_ea(mm) ? (int)rd32(mm + 0x140) : -1;
        int r, c; unsigned seq; float x, y;
        if (cur >= 0 && cur < 4) {
            const int over = ds_pt_find(self, PK(PK_CURSOR), &r, &c) && r == 0 && c < 4;
            if (ds_pt_log_on() && f % 30 == 0) {
                float px = -1, py = -1; const int have = ps3_host_pointer_pos(&px, &py);
                int nd = 0, nc = 0;
                for (int i = 0; i < g_n; i++) { if (g_tab[i].dlg == self) { nd++; if (ds_pt_current(&g_tab[i])) nc++; } }
                std::fprintf(stderr, "[pt-tab] f=%u self=%08X cur=%d ptr=%d (%.0f,%.0f) over=%d r=%d c=%d items=%d current=%d settled=%d\n",
                             f, self, cur, have, px, py, over, over ? r : -1, over ? c : -1, nd, nc, ds_pt_settled());
            }
            ds_pt_publish(over ? (c == cur ? 1 : 2) : 0);
            if (pend >= 0 && cur != pend && f - pend_frame < 30u) { busy = 0; return; }
            pend = -1;
            if (over && c != cur && ps3_host_pointer(&x, &y, &seq) && seq != done) {
                done = seq; pend = c; pend_frame = f;
                ds_pt_log_apply("starttab", self, cur, c);
                ps3_host_menu_step(c - cur, 0);
            }
        }
    } else if (vt == 0x017C6988u || vt == 0x017C2980u) {
        // One-column menus whose row moves only by input: the Start menu's fourth tab (017C6988, row +0xF8) and the
        // title's NEW GAME / LOAD GAME (017C2980, row +0x100). Rows are button%d_0 (inside cursor%d_0); the count is
        // what is drawn. The pointer walks there with up / down presses, reading the row back after each.
        static unsigned done = 0xFFFFFFFFu, tgt_frame, step_frame;
        static uint32_t tgt_dlg; static int tr = -1, presses;
        const uint32_t row_off = vt == 0x017C6988u ? 0xF8u : 0x100u;
        int n = 0;
        for (int i = 0; i < g_n; i++)
            if (g_tab[i].dlg == self && ds_pt_current(&g_tab[i]) && g_tab[i].col == 0 && g_tab[i].row + 1 > n &&
                (g_tab[i].kind == PK_BUTTON || g_tab[i].kind == PK_CURSOR))
                n = g_tab[i].row + 1;
        const int r0 = (int)rd32(self + row_off);
        if (n > 0 && n <= 16 && r0 >= 0 && r0 < n) {
            int r, c; unsigned seq; float x, y;
            int over = ds_pt_find(self, PK(PK_BUTTON), &r, &c);
            if (!over) over = ds_pt_find(self, PK(PK_CURSOR), &r, &c);
            over = over && c == 0 && r < n;
            ds_pt_publish(over ? (r == r0 ? 1 : 2) : 0);
            if (over && r != r0 && ps3_host_pointer(&x, &y, &seq) && seq != done) {
                done = seq; tgt_dlg = self; tr = r; tgt_frame = f; presses = 0; step_frame = 0;
                ds_pt_log_apply(vt == 0x017C6988u ? "tab3menu" : "title", self, r0, r);
            }
            if (tr >= 0 && tgt_dlg == self) {
                if (r0 == tr || f - tgt_frame > 180u || presses > 16) tr = -1;
                else if (f - step_frame >= 6u) { step_frame = f; presses++; ps3_host_menu_step(0, tr > r0 ? 1 : -1); }
            }
        }
    } else if (vf34 == 0x00906BA0u || vf34 == 0x00952B10u || rd32(rd32(vt + 0x8C)) == 0x009113E0u) {
        // ButtonGroup family (the equipment grid I02-00, ...; Demon's Souls' DsMenuDlgButtonGroup): row +0xF4, column
        // +0xF8 of rows +0xFC x columns +0x100, cells button%d_%d (inside the slightly larger cursor%d_%d). The rows
        // are irregular (a down press may change the column), so the pointer walks there with d-pad presses
        // (ps3_host_menu_step), the row first, one press at a time, reading back where the game put the cursor:
        // the game's own moves, sound and highlight. Gives up on a target after 3 s without getting there.
        static unsigned done = 0xFFFFFFFFu, tgt_frame, step_frame;
        static uint32_t tgt_dlg; static int tr = -1, tc = -1, presses;
        const int r0 = (int)rd32(self + 0xF4), c0 = (int)rd32(self + 0xF8);
        const int rows = (int)rd32(self + 0xFC), cols = (int)rd32(self + 0x100);
        if (rows > 0 && rows <= 32 && cols > 0 && cols <= 32 && r0 >= 0 && r0 < rows && c0 >= 0 && c0 < cols) {
            int r, c; unsigned seq; float x, y;
            int over = ds_pt_find(self, PK(PK_BUTTON), &r, &c);
            if (!over) over = ds_pt_find(self, PK(PK_CURSOR), &r, &c);
            over = over && r < rows && c < cols;
            ds_pt_publish(over ? ((r == r0 && c == c0) ? 1 : 2) : 0);
            if (over && (r != r0 || c != c0) && ps3_host_pointer(&x, &y, &seq) && seq != done) {
                done = seq; tgt_dlg = self; tr = r; tc = c; tgt_frame = f; presses = 0; step_frame = 0;
                ds_pt_log_apply("buttongroup", self, r0 * 100 + c0, r * 100 + c);
            }
            if (tr >= 0 && tgt_dlg == self) {
                if ((r0 == tr && c0 == tc) || f - tgt_frame > 180u || presses > 24) tr = -1;   // there, or given up
                else if (f - step_frame >= 6u) {   // one press, then wait for the game to move the cursor
                    step_frame = f; presses++;
                    if (r0 != tr) ps3_host_menu_step(0, tr > r0 ? 1 : -1);
                    else ps3_host_menu_step(tc > c0 ? 1 : -1, 0);
                }
            }
        }
    } else if (vf34 == 0x00957A44u) {
        // Listbox family (inventory, equipment lists, shops, talk choices, ...; Demon's Souls vf34 0x00781658): visible
        // rows +0xF4, the row in the view +0x100, count +0x104, view top +0x108; the game's own post-move = vf33
        // (+0x84, (this, up, changed): sound / blink / detail refresh per class) + vf35 (+0x8C, snap the cursor).
        // Rows are list_cursor%d_0 or cursor%d_0; a row past the end of the list is no item.
        static unsigned done = 0xFFFFFFFFu;
        const int vis = (int)rd32(self + 0xF4), cnt = (int)rd32(self + 0x104), top = (int)rd32(self + 0x108);
        const int row = (int)rd32(self + 0x100);
        int want;
        if (vis > 0 && vis <= 32 && cnt >= 0 && cnt <= 4096 && top >= 0 && top <= cnt && row >= 0 && row < vis) {
            const int rows = (cnt - top) < vis ? (cnt - top) : vis;
            if (ds_pt_index(self, PK(PK_LIST) | PK(PK_CURSOR), 0, row, rows, &want, &done)) {
                ds_pt_log_apply("listbox", self, row, want);
                wr32(self + 0x100, (uint32_t)want);
                ds_pt_vcall(ctx, self, 0x84, want < row ? 1 : 0, 1);
                ds_pt_vcall(ctx, self, 0x8C, 0, 0);
            }
        }
    }
    busy = 0;
}
