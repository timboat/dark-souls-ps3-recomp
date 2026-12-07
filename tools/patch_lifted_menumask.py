#!/usr/bin/env python3
"""Tell the runtime which game menus are open (Dark Souls BLUS30782 v1.00): the menu mouse.

func_00A7DB30 is Dark Souls' menu bitmask -- the counterpart of Demon's Souls' func_00720F80 (its NOTES fix 89),
with the same menu-manager fields at the same offsets giving the same bits (+0x5C 0x4, +0x98 0x20, +0x94 0x10,
+0x80 0x400, +0x34 0x40, ...), plus bits from helper calls. The game's player input code calls it every frame (33
sites around 0x00193B00-0x00194200) and ignores its action buttons while mask & 0x7FFFF77F != 0.

At its return this hands the mask to ps3_host_menu_state() (deps/ps3recomp libs/input/cellPad.c), which turns the
menu mouse on while mask & PAD_MENU_GATE != 0 -- PLAY.bat / mac/play.sh set PAD_MENU_GATE=0x7FFFF77F, Dark Souls'
own gate: left click = confirm (Cross), right click = back (Circle), the wheel = d-pad up / down, mouse 4 / 5 and
Page Up / Down = L1 / R1. DES_MENU_LOG=1 logs every change of the mask. Idempotent.

    python tools/patch_lifted_menumask.py port/recompiled
"""
import sys
from pathlib import Path

MARK = "/* patch_lifted_menumask */"
OLD = ("loc_00A7DDB4:\n"
       "        ctx->gpr[0] = vm_read64(ctx->gpr[1] + 0xA0);\n"
       "        ctx->gpr[3] = ppc_rldicl(ctx->gpr[31], 0, 32);\n")
NEW = (OLD + "        ps3_host_menu_state((unsigned)ctx->gpr[3]); " + MARK + "\n")
PMARK = "/* patch_lifted_menumask point */"
POINT = "        ds_pt_mask((unsigned)ctx->gpr[3]); " + PMARK + "\n"   # project/ds_point.cpp: menu pointing
DECL = 'extern "C" void ps3_host_menu_state(unsigned mask);\n'
PDECL = 'extern "C" void ds_pt_mask(unsigned mask);\n'


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "port/recompiled")
    for f in sorted(root.glob("ppu_recomp_*.cpp")):
        text = f.read_text()
        if "void func_00A7DB30(" not in text:
            continue
        if MARK in text:
            if PMARK in text:
                print(f"patch_lifted_menumask: {f.name} already patched")
                return 0
            text = text.replace(NEW, NEW + POINT)   # a tree patched before the pointing hook existed
            first = text.find("\nvoid ")
            f.write_text(text[:first + 1] + PDECL + text[first + 1:])
            print(f"patch_lifted_menumask: {f.name}: pointing hook added")
            return 0
        if text.count(OLD) != 1:
            print(f"patch_lifted_menumask: the return of func_00A7DB30 not found once in {f.name} -- a different lift?")
            return 1
        text = text.replace(OLD, NEW + POINT)
        first = text.find("\nvoid ")
        text = text[:first + 1] + DECL + PDECL + text[first + 1:]
        f.write_text(text)
        print(f"patch_lifted_menumask: {f.name}: func_00A7DB30 reports the menu mask")
        return 0
    print("patch_lifted_menumask: func_00A7DB30 not found")
    return 1


if __name__ == "__main__":
    sys.exit(main())
