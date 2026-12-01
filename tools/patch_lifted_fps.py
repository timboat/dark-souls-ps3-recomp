#!/usr/bin/env python3
"""Wire the lifted Dark Souls frame pacing to the runtime's DSR_60FPS switch (cellSpursJq.c).

Whatcookie's RPCS3 "Unlock FPS" patch for BLUS30782 v1.00, done in the lifted C instead of the EBOOT:
  0x00146E40  stb r29,0x70C(r31); stb r29,0x70D(r31); stb r29,0x70F(r31)
              -> with DSR_60FPS: li r4,2; stb r4,0x70C(r31); stb r4,0x70D(r31)
  0x001423E8  lfs f31,-0x7F54(r30)  (the fixed 1/30 s step)
              -> with DSR_60FPS: f31 = the measured frame time, capped at 0.05 s
  0x00C35EC8  the display object's vsync interval setter (r4 = mode; mode 5 = the engine's own no-vsync mode:
              interval 0 at +0x14, so the present at func_00C35E88 never waits for the vblank semaphore, and
              cellGcmSetFlipMode(3))
              -> with DSR_UNCAPPED=1 (and DSR_60FPS): r4 = 5 whatever the game asks for. NOT the console's
              behaviour: the frame rate is no longer capped at 60, and game code with fixed 1/30 or 1/60
              steps (outside the patched one) runs faster above 60. A test mode (docs/NOTES.md).
Without DSR_60FPS the original instructions run. Idempotent.

    python tools/patch_lifted_fps.py port/recompiled
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_fps */"
STORES = ("        vm_write8(ctx->gpr[31] + 0x70C, ctx->gpr[29]);\n"
          "        vm_write8(ctx->gpr[31] + 0x70D, ctx->gpr[29]);\n"
          "        vm_write8(ctx->gpr[31] + 0x70F, ctx->gpr[29]);\n")
STORES_NEW = ("        if (ds_fps_unlock()) { " + MARK + "\n"
              "            ctx->gpr[4] = 2; vm_write8(ctx->gpr[31] + 0x70C, 2); vm_write8(ctx->gpr[31] + 0x70D, 2);\n"
              "        } else {\n" + STORES + "        }\n")
DT = ("        { uint32_t tmp = vm_read32(ctx->gpr[30] + -0x7F54); float ftmp; memcpy(&ftmp, &tmp, 4); "
      "ctx->fpr[31] = ftmp; }\n        ctx->fpr[1] = ctx->fpr[31];\n")
DT_NEW = ("        if (ds_fps_unlock()) ctx->fpr[31] = ds_frame_dt(); else " + MARK + "\n" + DT)
DECL = 'extern "C" int ds_fps_unlock(void);\nextern "C" double ds_frame_dt(void);\n'
VSYNC_HEAD = "void func_00C35EC8(ppu_context* ctx) {\n    PPU_MM_SNAP\n"
VSYNC_NEW = (VSYNC_HEAD + "        if (ds_uncapped()) ctx->gpr[4] = 5; " + MARK + "\n")
VSYNC_DECL = 'extern "C" int ds_uncapped(void);\n'


def patch_vsync(files) -> int:
    for f in files:
        text = f.read_text()
        if VSYNC_NEW in text:
            return 1
        i = text.find(VSYNC_HEAD)
        if i < 0:
            continue
        text = text[:i] + VSYNC_NEW + text[i + len(VSYNC_HEAD):]
        first = re.search(r"^void ", text, re.M)
        text = text[:first.start()] + VSYNC_DECL + text[first.start():]
        f.write_text(text)
        return 1
    return 0


def patch(path: Path, old: str, new: str, lr_hint: str) -> int:
    text = path.read_text()
    n = 0
    out, pos = [], 0
    while True:
        i = text.find(old, pos)
        if i < 0:
            break
        # only the site in the right function: the hint names the enclosing function, or an lr nearby
        fn = text.rfind("\nvoid func_", 0, i)
        enclosing = text[fn + 6:text.find("(", fn)] if fn >= 0 else ""
        already = text[max(0, i - 17):i] == "        } else {\n"   # the original kept in a patched site
        if not already and (lr_hint in text[max(0, i - 1500):i] or enclosing in lr_hint.split(",")):
            out.append(text[pos:i]); out.append(new); n += 1
        else:
            out.append(text[pos:i + len(old)])
        pos = i + len(old)
    out.append(text[pos:])
    if n:
        text = "".join(out)
        if DECL not in text:
            first = re.search(r"^void ", text, re.M)
            text = text[:first.start()] + DECL + text[first.start():]
        path.write_text(text)
    return n


def main() -> int:
    rec = Path(sys.argv[1] if len(sys.argv) > 1 else "port/recompiled")
    files = sorted(rec.glob("ppu_recomp_*.cpp"))
    alltext = "".join(f.read_text() for f in files)
    have_st = "ds_fps_unlock()) { " + MARK in alltext
    have_dt = "ds_frame_dt(); else " + MARK in alltext
    n_vs = patch_vsync(files)
    if not n_vs:
        print("patch_lifted_fps: vsync interval setter func_00C35EC8 not found -- different lift?", file=sys.stderr)
        return 1
    if have_st and have_dt:
        print("patch_lifted_fps: already applied")
        return 0
    n_st = 1 if have_st and alltext.count("ds_fps_unlock()) { " + MARK) >= 2 else sum(patch(f, STORES, STORES_NEW, "func_00146CE8,func_00146CEC,func_00146CF4") for f in files)
    n_dt = 1 if have_dt else sum(patch(f, DT, DT_NEW, "lr = 0x001423E4;") for f in files)
    if not n_st or not n_dt:
        print(f"patch_lifted_fps: sites not found (stores {n_st}, step {n_dt}) -- different lift?", file=sys.stderr)
        return 1
    print(f"patch_lifted_fps: {n_st} pacing store site(s), {n_dt} step site(s) -> DSR_60FPS, vsync setter -> DSR_UNCAPPED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
