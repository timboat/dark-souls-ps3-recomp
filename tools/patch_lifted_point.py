#!/usr/bin/env python3
"""Menu pointing hooks in the lifted Dark Souls code (BLUS30782 v1.00); the logic is project/ds_point.cpp.

1. Before each child-shape draw in the dialog draw loops (the child's vtable +0x4C called with (child, drawer)):
       func_0110F508 / func_0110F504 at 0x011106BC / 0x011109F8:
           ds_pt_rect(dialog r21, child r28, drawer r31, r1 + 0x1B0, site)
       func_0110E750 at 0x0110F3E4 / 0x0110F4EC:
           ds_pt_rect(dialog r15, child r31, drawer r19, r1 + 0x174, site)
   (Demon's Souls' func_00F5F878 / func_00F5EAC0, its NOTES fix 93: the same registers, the rect slot moved.)
2. At the entry of the input gate func_01109940 (dialog r3, key id r4; Demon's Souls func_00F55A18):
       ds_pt_apply_gate(ctx)
Each part idempotent on its own.

    python tools/patch_lifted_point.py port/recompiled
"""
import sys
from pathlib import Path

MARK = "/* patch_lifted_point */"
GMARK = "/* patch_lifted_point gate */"
SITES = [  # (call site lr, dialog reg, child reg, drawer reg, rect stack offset, site id)
    ("0x011106BC", 21, 28, 31, 0x1B0, 1),
    ("0x011109F8", 21, 28, 31, 0x1B0, 2),
    ("0x0110F3E4", 15, 31, 19, 0x174, 3),
    ("0x0110F4EC", 15, 31, 19, 0x174, 4),
]
DECL = 'extern "C" void ds_pt_rect(uint32_t dlg, uint32_t child, uint32_t drawer, uint32_t rect, int site);\n'
GDECL = 'extern "C" void ds_pt_apply_gate(ppu_context* ctx);\n'
GHEAD = "void func_01109940(ppu_context* ctx) {\n    PPU_MM_SNAP\n"


def add_decl(text, decl):
    first = text.find("\nvoid ")
    return text[:first + 1] + decl + text[first + 1:]


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "port/recompiled")
    files = sorted(root.glob("ppu_recomp_*.cpp"))
    draw = gate = False
    for f in files:
        text = f.read_text()
        changed = False
        if "void func_0110F508(" in text:
            draw = True
            if MARK not in text:
                for lr, d, c, w, off, site in SITES:
                    call = f"        ctx->lr = {lr}; ps3_indirect_call(ctx); DRAIN_TRAMPOLINE(ctx);\n"
                    if not 1 <= text.count(call) <= 2:   # func_0110F504 / func_0110F508: the same body lifted twice
                        print(f"patch_lifted_point: call {lr} found {text.count(call)} times in {f.name} -- a different lift?")
                        return 1
                    hook = (f"        ds_pt_rect((uint32_t)ctx->gpr[{d}], (uint32_t)ctx->gpr[{c}], (uint32_t)ctx->gpr[{w}], "
                            f"(uint32_t)ctx->gpr[1] + 0x{off:X}, {site}); {MARK}\n")
                    text = text.replace(call, hook + call)
                text = add_decl(text, DECL)
                changed = True
                print(f"patch_lifted_point: {f.name}: draw hooks")
        if GHEAD in text:
            gate = True
            if GMARK not in text:
                text = text.replace(GHEAD, GHEAD + f"        ds_pt_apply_gate(ctx); {GMARK}\n")
                text = add_decl(text, GDECL)
                changed = True
                print(f"patch_lifted_point: {f.name}: input gate hook")
        if changed:
            f.write_text(text)
    if not (draw and gate):
        print(f"patch_lifted_point: not found: {'' if draw else 'func_0110F508 '}{'' if gate else 'func_01109940'}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
