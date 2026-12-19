# mem_summary.py <out dir> <area seconds>: per-area table from tools/mem_tour.sh's samples (peak / end phys_footprint,
# mean guest fps after the area's first 15 s), plus the tour's mean p95 frame time from the host window's log.
import sys, statistics as st
out, area_s = sys.argv[1], int(sys.argv[2])
rows = [l.rstrip('\n').replace('\\t', '\t').split('\t') for l in open(f'{out}/samples.tsv')][1:]
warps = [l.replace('\\t', ' ').split() for l in open(f'{out}/warps.tsv')]
lines = []
for i, (tw, name) in enumerate(warps):
    tw = int(tw); te = tw + area_s
    g = [int(r[2]) for r in rows if r[2] and r[1] == name]
    w = [int(r[3]) for r in rows if r[3] and r[1] == name]
    # fps: skip the first 15 s of the area (the load)
    f = [float(r[4]) for r in rows if r[1] == name and len(r) > 4 and r[4] and int(r[0]) >= tw + 15]
    lines.append(f"{name:8s} game peak {max(g)/1024:7.0f} MB  end {g[-1]/1024:7.0f} MB  window {max(w)/1024:5.0f} MB  "
                 f"fps {st.mean(f) if f else 0:5.1f}")
title = [int(r[2]) for r in rows if r[1] == 'title' and r[2]]
hdr = f"title (loaded) game {title[-1]/1024:.0f} MB" if title else "title: no samples"
import re, os
log = os.path.join(out, 'logs', 'last_run_err.txt')
p95 = [float(m.group(1)) for m in (re.search(r'RSX FPS.*p95_ms=([0-9.]+)', l) for l in open(log, errors='replace')) if m] \
      if os.path.exists(log) else []
p95 = p95[150:]   # past the title and the load
if p95: lines.append(f"tour p95 frame time mean {st.mean(p95):.1f} ms")
open(f'{out}/summary.txt', 'w').write(hdr + '\n' + '\n'.join(lines) + '\n')
print(hdr); print('\n'.join(lines))
