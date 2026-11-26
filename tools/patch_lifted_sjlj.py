#!/usr/bin/env python3
"""Make the game's setjmp / longjmp work in the lifted code (runtime/platform/ps3_sjlj.h).

A lifted longjmp restores the guest registers from the jmp_buf and then returns into whoever
called it, instead of jumping back to the setjmp site. Dark Souls' Lua 5.0 raises script errors
with longjmp (luaD_throw -> luaD_rawrunprotected): the Asylum Demon's AI compares a nil distance
right after the first bonfire rest, the game catches that on a PS3, but here the VM went on with
the catcher's registers (L = 0) and the game quit with exit(1).

This finds the setjmp and longjmp bodies by what they do (store / load r1, r31 and lr at jmp_buf
+0x0 / +0xA0 / +0xA8), then:
  * every `ctx->lr = X; func_SETJMP(ctx); DRAIN_TRAMPOLINE(ctx);` also takes a host setjmp in that
    same frame, keyed by the guest jmp_buf address (r3 before the call);
  * longjmp's normal exit does a host longjmp to that frame (ps3_sjlj_longjmp), so the code after
    the setjmp call runs again with r3 = the value, as on the PS3.
Idempotent.

    python tools/patch_lifted_sjlj.py port/recompiled
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_sjlj */"
DECL = ('#include <setjmp.h>\n'
        'extern "C" jmp_buf* ps3_sjlj_slot(uint32_t key);\n'
        'extern "C" void ps3_sjlj_longjmp(uint32_t key);\n')
FUNC = re.compile(r'^void (func_[0-9A-F]{8})\(ppu_context\* ctx\) \{\r?\n(.*?)^\}\r?$', re.S | re.M)
SETJMP_SIG = ('vm_write64(ctx->gpr[3] + 0x0, ctx->gpr[1]);', 'vm_write64(ctx->gpr[3] + 0xA0, ctx->gpr[31]);',
              'vm_write64(ctx->gpr[3] + 0xA8, ctx->gpr[0]);')
LONGJMP_SIG = ('ctx->gpr[1] = vm_read64(ctx->gpr[3] + 0x0);', 'ctx->gpr[31] = vm_read64(ctx->gpr[3] + 0xA0);',
               'ctx->gpr[0] = vm_read64(ctx->gpr[3] + 0xA8);')


def main():
    root = Path(sys.argv[1] if len(sys.argv) > 1 else 'port/recompiled')
    files = sorted(root.glob('ppu_recomp_*.cpp'))
    texts = {f: f.read_bytes().decode('latin1') for f in files}
    setjmps, longjmps = set(), {}
    for f, t in texts.items():
        for m in FUNC.finditer(t):
            body = m.group(2)
            if all(s in body for s in SETJMP_SIG):
                setjmps.add(m.group(1))
            if all(s in body for s in LONGJMP_SIG):
                longjmps[m.group(1)] = f
    if not setjmps or not longjmps:
        sys.exit(f'patch_lifted_sjlj: setjmp {sorted(setjmps)} / longjmp {sorted(longjmps)} not found')
    print(f'setjmp: {", ".join(sorted(setjmps))}   longjmp: {", ".join(sorted(longjmps))}')

    call = re.compile(r'(ctx->lr = 0x[0-9A-F]+; (' + '|'.join(sorted(setjmps)) +
                      r')\(ctx\); DRAIN_TRAMPOLINE\(ctx\);)(?! ' + re.escape('if (setjmp') + ')')
    sites = 0
    for f, t in texts.items():
        n = [0]

        def sub(m):
            n[0] += 1
            return ('{ const uint32_t _sjk = (uint32_t)ctx->gpr[3]; ' + m.group(1) +
                    ' if (setjmp(*ps3_sjlj_slot(_sjk))) g_trampoline_fn = 0; } ' + MARK)
        t2 = call.sub(sub, t)
        # longjmp bodies: remember the key on entry, host longjmp at the normal exit (the first return)
        for name, lf in longjmps.items():
            if lf != f:
                continue
            m = FUNC.search(t2, t2.index(f'void {name}(ppu_context* ctx) {{'))
            body = m.group(2)
            if MARK in body:
                continue
            nl = '\r\n' if '\r\n' in body else '\n'
            snap = 'PPU_MM_SNAP' + nl
            assert body.count(snap) >= 1, name
            body2 = body.replace(snap, snap + '    const uint32_t _sjk = (uint32_t)ctx->gpr[3]; ' + MARK + nl, 1)
            ret = '        return;' + nl
            assert ret in body2, name
            body2 = body2.replace(ret, '        ps3_sjlj_longjmp(_sjk); ' + MARK + nl + ret, 1)
            t2 = t2[:m.start(2)] + body2 + t2[m.end(2):]
            n[0] += 1
        if t2 != t:
            if DECL not in t2:
                inc = t2.index('#include "ppu_recomp.h"')
                eol = t2.index('\n', inc) + 1
                t2 = t2[:eol] + DECL + t2[eol:]
            f.write_bytes(t2.encode('latin1'))
            sites += n[0]
            print(f'  {f.name}: {n[0]}')
    print(f'patch_lifted_sjlj: {sites} site(s) patched')


if __name__ == '__main__':
    main()
