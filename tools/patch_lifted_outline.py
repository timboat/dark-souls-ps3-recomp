#!/usr/bin/env python3
"""Outline hot self-loops of a lifted SPU job into small functions of their own (exact: the loop's statements are
copied verbatim, in order).

The region lifter (tools/patch_lifted_regions.py) keeps a whole SPU function's registers in C locals -- 90-odd u128
values for Edge Geometry's skinning function -- and clang spills even inside its tightest loops: about 40 of the
261 instructions of one Edge skinning iteration were stack spills and reloads of shuffle constants. A loop moved
into its own function, with its registers passed in and out once, keeps them in registers.

A loop here is two lifted blocks, as the region lifter emits them:

    rg_<pre>: ;    <statements>  { ... goto rg_<head>; ... }        the back-edge target (pc = <pre>)
    rg_<head>: ;   <statements>  if (<cond>) { { ctx->pc = 0x<pre>; ... goto rg_<pre>; ... } }

and it runs as: head, then while <cond>: pre, head. At rg_<head> the lifted code gets

    if (rg_fast) { <fn>(ctx, rg_ls, &rA, &rB, ...); goto rg_<head>_x; }

(rg_fast: the condition under which the lifted code itself takes the in-function gotos) and rg_<head>_x: is placed
after the back-edge statement, where the lifted loop falls out. Idempotent.

    python tools/patch_lifted_outline.py port/spu/job_F78892CDA94E44F0/spu_recomp.c
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_outline */"
PREFIX = "job_F78892CDA94E44F0_spu_func_"
# (lifted function, loop pre block, loop head block)
LOOPS = [
    (fn, pre, head)
    for fn in ("000084B8", "000086A8")            # Edge skinning: the same three loops in both region functions
    for pre, head in (("0000851C", "00008520"), ("00008758", "00008760"), ("00008E84", "00008E88"))
]

REG = re.compile(r"\br(\d+)\b")


def func_span(text, fn):
    i = text.find(f"\nvoid {PREFIX}{fn}(spu_context* ctx) {{\n")
    if i < 0:
        return None
    j = text.find("\n}\n", i)
    return i + 1, j + 3


def outline(text, fn, pre, head):
    span = func_span(text, fn)
    if not span:
        raise SystemExit(f"outline: {PREFIX}{fn} not found")
    a, b = span
    body = text[a:b]
    name = f"edge_loop_{fn}_{head}"
    if f"{name}(ctx" in body:
        return text, False
    lines = body.split("\n")
    try:
        ip = lines.index(f"rg_{pre}: ;")
        ih = lines.index(f"rg_{head}: ;")
    except ValueError:
        raise SystemExit(f"outline: labels rg_{pre} / rg_{head} not in {fn}")
    # the pre block: plain statements, then the one jump compound into rg_<head>, then rg_<head>
    pre_lines = lines[ip + 1:ih]
    if not pre_lines or f"goto rg_{head};" not in pre_lines[-1] or not pre_lines[-1].strip().startswith("{ {"):
        raise SystemExit(f"outline: rg_{pre} does not fall into rg_{head}")
    pre_stmts = [l.strip() for l in pre_lines[:-1]]
    if any("goto" in l or l.startswith("rg_") or l.startswith("{") for l in pre_stmts):
        raise SystemExit(f"outline: rg_{pre} has a branch of its own")
    k = ih + 1
    while k < len(lines) and f"goto rg_{pre};" not in lines[k]:
        if lines[k].startswith("rg_") or "goto rg_" in lines[k]:
            raise SystemExit(f"outline: {head} block has another label or branch at line {k}: {lines[k][:80]}")
        k += 1
    back = lines[k]
    m = re.match(r"\s*if \((.*?)\) \{ \{ ctx->pc = 0x" + pre.lstrip("0").upper() + r";", back)
    if not m:
        m = re.match(r"\s*if \((.*?)\) \{ \{ ctx->pc = 0x([0-9A-F]+);", back)
        if not m or int(m.group(2), 16) != int(pre, 16):
            raise SystemExit(f"outline: unexpected back edge in {head}: {back[:120]}")
    cond = m.group(1)
    stmts = [l.strip() for l in lines[ih + 1:k]]
    regs = sorted({int(x) for s in stmts + pre_stmts + [cond] for x in REG.findall(s)})
    written = sorted({int(x) for s in stmts + pre_stmts for x in re.findall(r"^r(\d+) = ", s)})
    idx = {r: i for i, r in enumerate(regs)}
    # registers in and out by value through a temporary array: the lifted function's locals stay promotable
    fn_text = (f"static void __attribute__((noinline)) {name}(spu_context* ctx, uint8_t* const rg_ls, u128* t) {{ {MARK}\n"
               f"        u128 {', '.join(f'r{r} = t[{idx[r]}]' for r in regs)};\n"
               f"        int looped = 0;\n"
               f"        for (;;) {{\n"
               + "".join(f"            {s}\n" for s in stmts) +
               f"            if (!({cond})) break;\n"
               f"            looped = 1;\n"
               + "".join(f"            {s}\n" for s in pre_stmts) +
               f"        }}\n"
               f"        if (looped) ctx->pc = 0x{int(pre, 16):X};\n"
               f"        {' '.join(f't[{idx[r]}] = r{r};' for r in written)}\n"
               f"}}\n")
    lines[ih] = (f"rg_{head}: ;\n        if (__builtin_expect(rg_fast, 1)) {{ u128 t_[{len(regs)}] = {{ {', '.join(f'r{r}' for r in regs)} }}; "
                 f"{name}(ctx, rg_ls, t_); {' '.join(f'r{r} = t_[{idx[r]}];' for r in written)} goto rg_{head}_x; }} {MARK}")
    lines[k] = back + f"\nrg_{head}_x: ;"
    new_body = "\n".join(lines)
    return text[:a] + fn_text + new_body + text[b:], True


def main() -> int:
    p = Path(sys.argv[1] if len(sys.argv) > 1 else "port/spu/job_F78892CDA94E44F0/spu_recomp.c")
    text = p.read_text()
    n = 0
    for fn, pre, head in LOOPS:
        text, did = outline(text, fn, pre, head)
        n += did
    if n:
        p.write_text(text)
    print(f"patch_lifted_outline: {n} loop(s) outlined ({len(LOOPS)} listed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
