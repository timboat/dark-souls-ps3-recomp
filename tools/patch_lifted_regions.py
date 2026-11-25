#!/usr/bin/env python3
"""Lift the hot loops of a lifted SPU image as C loops, with the SPU registers in C locals.

The SPU lifter makes every basic block its own C function: registers are ctx->gpr[N] (a union, which clang
treats as "may alias anything") and every block-to-block transfer is a SPU_DIRECT tail call through five
runtime checks. A loop that spans several blocks (Edge Geometry's software-pipelined loops: CF8 -> E38 -> CF8,
the 4D60/4D68 and 8xxx groups) therefore stores and reloads its whole register file on every iteration and
its register rotation (spu_ori(x, 0) ...) is a load and a store per move.

This pass finds each strongly connected component of more than one block in the direct-transfer graph and,
for each block of it that is entered from outside (by a SPU_DIRECT), replaces that block's function body with
a region: every block of the component as a label, registers in locals (loaded once at entry), internal
transfers as a goto. The semantics are SPU_DIRECT's, exactly:
  - an internal edge stores ctx->pc and takes the goto only when SPU_DIRECT would take its tail call (same
    guard: g_spu_direct, steps, the stack-reset hint of the target, a pending enabled interrupt -- the event
    word read atomically, since another thread may set it and the loop would otherwise hoist the load);
    otherwise the registers are stored back and the original SPU_DIRECT runs (trampoline);
  - any other transfer (a SPU_DIRECT out of the region, SPU_RET, SPU_RET_REG, the trampoline, stop/halt)
    stores the registers back first and then runs as emitted;
  - any statement that uses ctx other than for a register or a local-store access (channels, calls into other
    lifted code, ...) is a barrier: registers stored back before it, all reloaded after it.
Every block keeps its own function (the function table, indirect branches and the slow path use them), and a
region keeps its entry block's symbol. Storing back is always safe (the locals stay valid), so the rules can
only cost time, not change results.
A self-loop block with a barrier outside its loop (a call or an indirect branch after it) gets the same
treatment for the loop part alone (loop_span_regions), when that part has no barrier, no exit and no other
control flow and nothing outside it jumps into it; the converted loops are printed (stdout and stderr).
Also, per region: ctx->ls is loaded once at entry (LS accesses use spu_ls_read128_b/write128_b on it), and the
edge guard is evaluated once at entry as rg_fast (g_spu_direct, steps, no interrupts enabled, no stack-reset
hint on any internal target), falling back to RG_DIRECT_OK per edge when it is false. A hint or g_spu_direct
changed by another thread is then seen at the next region entry. The file gets SPU_LS_NODIAG: the LS debug
probes (SPU_LS_WATCH, SPU_SMC_WATCH, SPU_LS_LOWREAD) do not see this job's accesses.

    python tools/patch_lifted_regions.py port/spu/job_F78892CDA94E44F0/spu_recomp.c   # idempotent
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_regions */"
SELF_LOOPS = True   # also single-block loops (a goto back inside one function)
FN_RE = re.compile(r"^void (\w+_spu_func_)([0-9A-F]+)\(spu_context\* ctx\) \{\s*$")
GPR_RE = re.compile(r"ctx->gpr\[(\d+)\]")
LS_CALL_RE = re.compile(r"\bspu_ls_(read128|write128)\(ctx,")
DIRECT_RE = re.compile(r"SPU_DIRECT\(ctx, (0x[0-9A-Fa-f]+), (\w+_spu_func_([0-9A-F]+))\);")
RET_RE = re.compile(r"\bSPU_RET\(ctx\);|\bSPU_RET_REG\(ctx, \d+\);")
COMMENT_LINE_RE = re.compile(r"/\*(?:(?!\*/).)*\*/;?")   # a line that is one comment and nothing else
LABEL_RE = re.compile(r"\bloc_([0-9A-F]+)\b")


def parse(lines):
    """-> (prefix, {pc: (start, end)}) line spans of each function (start = the 'void' line, end = '}')."""
    funcs, prefix, cur = {}, None, None
    for i, ln in enumerate(lines):
        m = FN_RE.match(ln)
        if m:
            prefix, cur = m.group(1), m.group(2)
            funcs[cur] = [i, None]
        elif cur is not None and ln == "}":
            funcs[cur][1] = i
            cur = None
    return prefix, {k: tuple(v) for k, v in funcs.items() if v[1] is not None}


def body(lines, span):
    return [ln for ln in lines[span[0] + 1:span[1]] if ln.strip()]


def is_barrier(st: str) -> bool:
    s = GPR_RE.sub("R", st)
    s = LS_CALL_RE.sub("LS(", s)
    s = DIRECT_RE.sub("D;", s)
    s = RET_RE.sub("RET;", s)
    return re.search(r"\bctx\b", s) is not None


def sccs(nodes, edges):
    sys.setrecursionlimit(100000)
    idx, low, st, on, out, c = {}, {}, [], set(), [], [0]

    def go(v):
        idx[v] = low[v] = c[0]; c[0] += 1; st.append(v); on.add(v)
        for w in edges.get(v, ()):
            if w not in nodes:
                continue
            if w not in idx:
                go(w); low[v] = min(low[v], low[w])
            elif w in on:
                low[v] = min(low[v], idx[w])
        if low[v] == idx[v]:
            comp = []
            while True:
                w = st.pop(); on.discard(w); comp.append(w)
                if w == v:
                    break
            out.append(comp)
    for v in nodes:
        if v not in idx:
            go(v)
    return out


def region(prefix, entry, comp, bodies):
    used, written = set(), set()
    for b in comp:
        for ln in bodies[b]:
            used.update(int(n) for n in GPR_RE.findall(ln))
            written.update(int(n) for n in re.findall(r"ctx->gpr\[(\d+)\](?:\._\w+\[\d+\])?\s*=(?!=)", ln))
    regs, wr = sorted(used), sorted(written)
    flush = " ".join(f"ctx->gpr[{n}] = r{n};" for n in wr)
    load = " ".join(f"r{n} = ctx->gpr[{n}];" for n in regs)
    inside = set(comp)
    targets = sorted({int(m.group(1), 16) for b in comp for ln in bodies[b] for m in DIRECT_RE.finditer(ln)
                      if m.group(3) in inside})
    hints = " | ".join(f"g_spu_stack_reset_hint[{(t >> 2) & 1023}u]" for t in targets) or "0"
    out = [f"        u128 {', '.join(f'r{n}' for n in regs)}; {MARK}", f"        {load}",
           "        uint8_t* const rg_ls = ctx->ls; (void)rg_ls;",
           # what RG_DIRECT_OK checks on every internal edge, once: none of it changes inside a region (steps and
           # ctx->ls belong to the drain loop; int_enable changes only in bie/bid/iret, barriers that a region
           # never contains). With interrupts enabled every edge still reads the event word.
           f"        const int rg_fast = g_spu_direct > 0 && ctx->steps && !ctx->int_enable && !({hints}); (void)rg_fast;"]
    order = [entry] + sorted(b for b in comp if b != entry)
    for b in order:
        out.append(f"rg_{b}: ;")
        for ln in bodies[b]:
            st = ln.strip()
            if COMMENT_LINE_RE.fullmatch(st):
                out.append(ln); continue
            st = LABEL_RE.sub(lambda m: f"rg_{b}_loc_{m.group(1)}", st)
            barrier = is_barrier(ln)
            st = GPR_RE.sub(lambda m: f"r{m.group(1)}", st)

            def edge(m):
                pc, fn, tgt = m.group(1), m.group(2), m.group(3)
                if tgt in inside:
                    return (f"{{ ctx->pc = {pc}; if (__builtin_expect(rg_fast || RG_DIRECT_OK(ctx, {pc}), 1)) goto rg_{tgt}; "
                            f"{flush} SPU_DIRECT(ctx, {pc}, {fn}); }}")
                return f"{{ {flush} SPU_DIRECT(ctx, {pc}, {fn}); }}"
            st = DIRECT_RE.sub(edge, st)
            st = st.replace("spu_ls_read128(ctx, ", "spu_ls_read128_b(ctx, rg_ls, ")
            st = st.replace("spu_ls_write128(ctx, ", "spu_ls_write128_b(ctx, rg_ls, ")
            st = RET_RE.sub(lambda m: f"{{ {flush} {m.group(0)} }}", st)
            if barrier:
                out.append(f"        {flush}")
                out.append(f"        {st}")
                out.append(f"        {load}")
            else:
                out.append(f"        {st}")
        # a block that falls off its end without a transfer would have returned to the drain loop
        if not re.search(r"SPU_DIRECT|SPU_RET|return", bodies[b][-1]):
            out.append(f"        {flush} return;")
    return out


GPR_USE_RE = re.compile(r"(&\s*)?ctx->gpr(\[(\d+)\])?((?:\.\w+)*)(\[\d+\])?")
WRITE_AFTER_RE = re.compile(r"\s*=(?!=)")
BAD_AFTER_RE = re.compile(r"\s*(?:[-+*/%&|^]=|<<=|>>=|\+\+|--)")


def gpr_uses_ok(ln):
    """Every ctx->gpr use in ln is a plain read or a plain assignment to one register (or one indexed element
    of it): -> (read set, written set), or None for anything else (an address taken, a compound assignment or
    increment, an unindexed or partly indexed member, ctx->gpr without a register number) -- fail closed."""
    rd, wr = set(), set()
    for m in GPR_USE_RE.finditer(ln):
        amp, idx, n, members, elem = m.group(1), m.group(2), m.group(3), m.group(4), m.group(5)
        if amp or idx is None:
            return None
        if members and not elem:
            return None                        # ctx->gpr[N]._u32 (an array: a pointer once passed on)
        if members.count(".") > 1:
            return None
        before = ln[:m.start()].rstrip()
        if before.endswith("++") or before.endswith("--"):
            return None
        if re.search(r"&\s*\(*\s*$", before):   # &(ctx->gpr[N]...): an address, however parenthesised
            return None
        after = ln[m.end():]
        if BAD_AFTER_RE.match(after):
            return None
        (wr if WRITE_AFTER_RE.match(after) else rd).add(int(n))
    return rd, wr


def loop_span_regions(b, lines_b):
    """A self-loop block whose loop part (its label .. the last backward goto to it) is barrier-free but whose
    other code is not (a call, an indirect branch, a channel op after the loop): only the loop part gets the
    registers in locals -- '{ u128 r..; load; loc_X: ... goto loc_X; flush }' -- and the rest is left as it is.
    Rejected (left as emitted) unless all of these hold for the span:
      - nothing in the span is a barrier, an SPU_DIRECT, an SPU_RET, a return/break/continue/switch;
      - it contains no other label and no goto other than to its own label;
      - no goto to its label lies outside it (C would let it jump into the block, past the loads);
      - every ctx->gpr use in it is one gpr_uses_ok understands (so the written set, which is flushed, is right);
      - its braces balance.
    -> (new body lines, [labels converted])"""
    out, done, pos = [], [], 0
    labs = [i for i, ln in enumerate(lines_b) if re.match(r"\s*loc_[0-9A-F]+:\s*$", ln)]
    for lab in labs:
        if lab < pos:
            continue
        name = lines_b[lab].strip()[:-1]
        go_re = re.compile(r"\bgoto %s;" % name)
        g = next((i for i in range(len(lines_b) - 1, lab, -1) if go_re.search(lines_b[i])), None)
        if g is None:
            continue
        span = lines_b[lab:g + 1]
        code = [ln for ln in span if not COMMENT_LINE_RE.fullmatch(ln.strip())]
        if any(is_barrier(ln) or DIRECT_RE.search(ln) or RET_RE.search(ln) for ln in code):
            continue
        if any(re.search(r"\b(return|break|continue|switch|case|default)\b", ln) for ln in code):
            continue
        if any(re.search(r"\bgoto (?!%s;)" % name, ln) or re.search(r"\b\w+:(?!:)\s*$", ln) for ln in code[1:]):
            continue
        if any(go_re.search(ln) for i, ln in enumerate(lines_b) if i < lab or i > g):
            continue                           # a jump into the span from outside it
        uses = [gpr_uses_ok(ln) for ln in code]
        if any(u is None for u in uses):
            continue
        depth, ok = 0, True
        for ln in code:
            for ch in ln:
                depth += (ch == "{") - (ch == "}")
                ok = ok and depth >= 0
        if not ok or depth:
            continue
        rd = set().union(*(u[0] for u in uses)); wr = set().union(*(u[1] for u in uses))
        regs, wrs = sorted(rd | wr), sorted(wr)
        if not regs:
            continue
        out.extend(lines_b[pos:lab])
        out.append(f"        {{ u128 {', '.join(f'r{n}' for n in regs)}; {MARK}")
        out.append("        " + " ".join(f"r{n} = ctx->gpr[{n}];" for n in regs))
        out.append("        uint8_t* const rg_ls = ctx->ls; (void)rg_ls;")
        for ln in span:
            ln = GPR_RE.sub(lambda m: f"r{m.group(1)}", ln)
            ln = ln.replace("spu_ls_read128(ctx, ", "spu_ls_read128_b(ctx, rg_ls, ")
            ln = ln.replace("spu_ls_write128(ctx, ", "spu_ls_write128_b(ctx, rg_ls, ")
            out.append(ln)
        out.append("        " + " ".join(f"ctx->gpr[{n}] = r{n};" for n in wrs) + " }")
        pos = g + 1
        done.append(f"{name}[{g - lab + 1} lines, {len(regs)} regs, {len(wrs)} written]")
    out.extend(lines_b[pos:])
    return out, done


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_regions: already applied")
        return 0
    lines = text.split("\n")
    prefix, spans = parse(lines)
    bodies = {pc: body(lines, sp) for pc, sp in spans.items()}
    edges = {pc: [m.group(3) for ln in b for m in DIRECT_RE.finditer(ln)] for pc, b in bodies.items()}
    preds = {}
    for a, ts in edges.items():
        for t in ts:
            preds.setdefault(t, set()).add(a)
    replace = {}
    for comp in sccs(list(bodies), edges):
        if "00000000" in comp:
            continue
        if len(comp) < 2:
            # a block that loops on itself inside its own function (a backward goto to one of its labels):
            # the same treatment keeps its registers in locals across iterations
            b = comp[0]
            if not (SELF_LOOPS and any(re.search(r"\bgoto loc_", ln) for ln in bodies[b])):
                continue
            if any(is_barrier(ln) for ln in bodies[b]):
                # the loop part only, when the barrier is outside it
                nb, done = loop_span_regions(b, bodies[b])
                if done:
                    replace[b] = nb
                    msg = f"patch_lifted_regions: loop part of {b}: {', '.join(done)}"
                    print(msg)
                    print(msg, file=sys.stderr)
                continue
            replace[b] = region(prefix, b, comp, bodies)
            print(f"patch_lifted_regions: loop {b}")
            continue
        cs = set(comp)
        entries = [b for b in comp if preds.get(b, set()) - cs]
        if any(is_barrier(ln) for b in comp for ln in bodies[b]):
            continue   # first version: barrier-free loops only (all the hot ones are)
        for e in entries:
            replace[e] = region(prefix, e, comp, bodies)
        print(f"patch_lifted_regions: region {'+'.join(sorted(comp))} entries {','.join(entries)}")
    out = []
    i = 0
    starts = {spans[pc][0]: pc for pc in replace}
    while i < len(lines):
        if i in starts:
            pc = starts[i]
            out.append(lines[i])
            out.extend(replace[pc])
            out.append("}")
            i = spans[pc][1] + 1
            continue
        out.append(lines[i])
        i += 1
    hdr = ("\n#if defined(__clang__)\n#pragma clang diagnostic ignored \"-Wunused-label\"   /* a region's entry label */\n#endif"
           "\n#define RG_DIRECT_OK(ctx, PC) (g_spu_direct > 0 && (ctx)->steps && "
           "!g_spu_stack_reset_hint[((PC) >> 2) & 1023u] && "
           "!((ctx)->int_enable && (__atomic_load_n(&(ctx)->event_status, __ATOMIC_RELAXED) & (ctx)->event_mask)))\n")
    text = "\n".join(out)
    text = text.replace('#include "spu_helpers.h"\n', '#include "spu_helpers.h"\n' + MARK + hdr, 1)
    # the LS diagnostics only log; their never-taken calls cost the register regions spills (spu_context.h)
    text = ("#define SPU_LS_NODIAG   /* patch_lifted_regions: no SPU_LS_WATCH / SPU_SMC_WATCH in this job */\n"
            + text)
    src.write_text(text)
    print(f"patch_lifted_regions: {len(replace)} region function(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
