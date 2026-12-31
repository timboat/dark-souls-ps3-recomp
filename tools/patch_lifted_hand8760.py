#!/usr/bin/env python3
"""Wire the hand kernel for the Edge skinning loop (4 bone weights per vertex, two vertices per iteration; ~9% of the Edge job) into the
lifted job.  The loop is outlined by tools/patch_lifted_outline.py as edge_loop_000086A8_00008760 and, textually identical, edge_loop_000084B8_00008760.

    python tools/patch_lifted_hand8760.py port/spu/job_F78892CDA94E44F0/spu_recomp.c      (run after patch_lifted_outline.py)

What it does, per outlined function whose body matches the fingerprint the kernel was written for (sha256 of the stripped body lines,
the signature line excluded):
  * inserts, right after the signature, `if (g_edge_hand_8760) { edge_hand_8760(ctx, rg_ls, t); return; }` (the lifted loop below stays: fallback and
    DSR_EDGE_HAND=0 for A/B), inside #if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__) -- the Mac / arm64 build keeps the lifted loop;
  * once, before the first of them, the kernel itself: tools/native/edge_hand_8760.inc.in with its last-iteration statements, declarations and
    write-back filled in FROM THE FUNCTION'S OWN TEXT (no game code is kept in the repository; the kernel follows whatever the lifter emitted,
    as long as the fingerprint says it is the loop the fast path was derived from).
Skips with a warning (the lifted loops stay) when a function is missing, differs, or has a different register layout.  Idempotent.
Does not combine with the HAND entries of patch_lifted_outline.py for the same loop (it skips a function that already calls edge_hand_8760)."""
import hashlib
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_hand8760 */"
GUARD = "#if defined(__AVX2__) && defined(__FMA__) && defined(__SSE4_1__)"
NAMES = ["edge_loop_000086A8_00008760", "edge_loop_000084B8_00008760"]
# sha256 of "\n".join(stripped lines of the function after its signature line, through the closing brace)
BODY_SHA = "ba0b2c9ca9f0f8e05ff3c7910b05cd49d0cfecf0da6a30fe32c7d2dd91ed605e"
NREGS = 75


def span(lines, name):
    i = next((k for k, l in enumerate(lines) if l.startswith("static void __attribute__((noinline)) " + name + "(")), None)
    if i is None:
        return None
    j = next((k for k in range(i, min(i + 600, len(lines))) if lines[k] == "}"), None)
    return None if j is None else (i, j)


def kernel(tpl, fn):
    """fn: the function's lines (signature first).  Returns the kernel text or None (with a reason printed)."""
    regs = [int(x) for x in re.findall(r"\br(\d+) = t\[\d+\]", fn[1])]
    if regs != sorted(regs) or len(regs) != NREGS:
        print("WARNING patch_lifted_hand8760: unexpected register layout"); return None
    k = next((i for i, l in enumerate(fn) if l.strip() == "for (;;) {"), None)
    e = next((i for i, l in enumerate(fn) if l.strip() == "if (!(r48._u32[0] != 0)) break;"), None)
    if k is None or e is None:
        print("WARNING patch_lifted_hand8760: loop shape differs"); return None
    body = [l.strip() for l in fn[k + 1:e]]
    pre = [l.strip() for l in fn[e + 2:next(i for i in range(e + 2, len(fn)) if fn[i].strip() == "}")]]
    if len(pre) != 2 or fn[e + 1].strip() != "looped = 1;":
        print("WARNING patch_lifted_hand8760: back-edge statements differ"); return None
    fs = next((i for i, l in enumerate(body) if l.startswith("spu_ls_write128_b")), None)
    if fs is None or any("spu_ls_read128_b" in l for l in body[fs:]):
        print("WARNING patch_lifted_hand8760: an LS load follows the first store (the speculative iteration relies on loads-before-stores)"); return None
    written = sorted({int(m.group(1)) for s in body + pre for m in [re.match(r"r(\d+) = ", s)] if m})
    ix = ["0"] * 100
    for n, r in enumerate(regs):
        ix[r] = str(n)
    idx = "static const uint8_t e87_ix[100] = {" + ", ".join(ix) + "};   /* register number -> t[] index (the outlined function's layout) */"
    decls = "        u128 " + ", ".join(f"r{r}" for r in regs) + ";"
    last = "\n".join("        " + s for s in body)
    wb = " ".join(f"T_({r}) = r{r};" for r in written)
    for tag in ("@@IDXTABLE@@", "@@DECLS@@", "@@LAST@@", "@@WRITEBACK@@"):
        if tag not in tpl:
            print("WARNING patch_lifted_hand8760: template lacks " + tag); return None
    return tpl.replace("@@IDXTABLE@@", idx).replace("@@DECLS@@", decls).replace("@@LAST@@", last).replace("@@WRITEBACK@@", wb)


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_hand8760: already applied")
        return 0
    tpl = (Path(__file__).resolve().parent / "native" / "edge_hand_8760.inc.in").read_text()
    lines = text.split("\n")
    todo, kern = [], None
    for name in NAMES:
        sp = span(lines, name)
        if sp is None:
            print(f"WARNING patch_lifted_hand8760: {name} not found -- not outlined (a different lift?)")
            continue
        i, j = sp
        fn = lines[i:j + 1]
        if any("edge_hand_8760(ctx" in l for l in fn):
            print(f"patch_lifted_hand8760: {name} is already hooked"); continue
        sha = hashlib.sha256("\n".join(l.strip() for l in fn[1:]).encode()).hexdigest()
        if sha != BODY_SHA:
            print(f"WARNING patch_lifted_hand8760: {name} is not the loop the kernel was written for -- not patched")
            continue
        if kern is None:
            kern = kernel(tpl, fn)
            if kern is None:
                return 0
        todo.append((name, i))
    if not todo:
        print("patch_lifted_hand8760: nothing to patch")
        return 0
    for name, i in sorted(todo, key=lambda x: -x[1]):             # bottom up, so the indices stay valid
        lines.insert(i + 1, GUARD + "\n"
                     "        if (__builtin_expect(g_edge_hand_8760, 1)) { edge_hand_8760(ctx, rg_ls, t); return; }   " + MARK + "\n#endif")
    first = min(i for _, i in todo)
    pre = (GUARD + "\n#include <stdlib.h>\n"
           "static int g_edge_hand_8760 = 1;   /* DSR_EDGE_HAND=0: the outlined lifted loops instead (A/B) */\n"
           "__attribute__((constructor)) static void edge_hand_8760_init(void) {\n"
           "    const char* e = getenv(\"DSR_EDGE_HAND\"); if (e && e[0] == '0') g_edge_hand_8760 = 0; }\n"
           "/* tools/native/edge_hand_8760.inc.in */\n" + kern + "\n#endif")
    lines.insert(first, pre)
    src.write_text("\n".join(lines))
    print(f"patch_lifted_hand8760: hand kernel hooked into {', '.join(n for n, _ in todo)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
