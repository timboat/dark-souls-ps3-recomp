"""edge_hotinsn.py <exe> <map> <outdir> <rips.txt>...: merge rip files; write
  <outdir>/summary.txt        samples by function, and by instruction mnemonic over all job code
  <outdir>/<function>.txt     the function's disassembly with sample counts on every instruction that got any
"""
import bisect, collections, os, re, subprocess, sys

exe, mapf, outdir = sys.argv[1:4]
ripfiles = sys.argv[4:]
os.makedirs(outdir, exist_ok=True)

syms = []
for line in open(mapf, errors='replace'):
    m = re.match(r'\s*[0-9a-fA-F]{4}:[0-9a-fA-F]{8}\s+(\S+)\s+([0-9a-fA-F]{16})', line)
    if m:
        syms.append((int(m.group(2), 16), m.group(1)))
syms.sort()
addrs = [a for a, _ in syms]

def sym_of(a):
    i = bisect.bisect_right(addrs, a) - 1
    return (syms[i][0], syms[i][1], addrs[i + 1] if i + 1 < len(addrs) else syms[i][0] + 0x10000) if i >= 0 else None

hits = collections.Counter()
for rf in ripfiles:
    for line in open(rf):
        p = line.split()
        if len(p) >= 2:
            hits[int(p[0], 16)] += int(p[1])
total = sum(hits.values())

byfunc = collections.defaultdict(collections.Counter)
for a, c in hits.items():
    s = sym_of(a)
    if s:
        byfunc[(s[0], s[1], s[2])][a] += c

order = sorted(byfunc.items(), key=lambda kv: -sum(kv[1].values()))
mnem = collections.Counter()
lines = ['total samples %d over %d rip files' % (total, len(ripfiles)), '', 'by function:']
for (a0, name, a1), hc in order[:30]:
    s = sum(hc.values())
    lines.append('  %5.1f%%  %6d  %s  (%d bytes)' % (100.0 * s / total, s, name, a1 - a0))

for (a0, name, a1), hc in order:
    s = sum(hc.values())
    if s < total * 0.004:
        continue
    out = subprocess.run(['llvm-objdump', '-d', '--no-show-raw-insn', '--start-address=0x%x' % a0,
                          '--stop-address=0x%x' % a1, exe], capture_output=True, text=True).stdout.splitlines()
    ins = []
    for l in out:
        m = re.match(r'\s*([0-9a-f]+):\s*(.*)', l)
        if m:
            ins.append((int(m.group(1), 16), m.group(2).strip()))
    fn = re.sub(r'[^A-Za-z0-9_]+', '_', name)[:80]
    with open(os.path.join(outdir, fn + '.txt'), 'w') as f:
        f.write('%s  %d bytes  %d instructions  %d samples (%.1f%% of the run)\n' % (name, a1 - a0, len(ins), s, 100.0 * s / total))
        for a, t in ins:
            c = hc.get(a, 0)
            f.write('%7s %x  %s\n' % (c if c else '', a, t))
            if c:
                mnem[t.split()[0] if t else '?'] += c
lines += ['', 'by mnemonic (the functions above, instruction hits only):']
mt = sum(mnem.values())
for m, c in mnem.most_common(45):
    lines.append('  %5.1f%%  %s' % (100.0 * c / mt, m))
open(os.path.join(outdir, 'summary.txt'), 'w').write('\n'.join(lines) + '\n')
print('\n'.join(lines[:48]))
