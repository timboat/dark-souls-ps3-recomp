#!/usr/bin/env python3
"""lift_all.py -- the whole lift for Unhollowed, the same on Windows, macOS and Linux.

Runs from the repository root, after port/EBOOT.elf exists and deps/ps3recomp is patched:

  1. PPU + SPU lift (ppu_loader, gen_imports, ppu_lifter, extract_spu_images, build_spu_workloads), skipped
     while port/.lifted is newer than port/EBOOT.elf and the toolkit stamp it was made with (--force: always)
  2. the SPURS jobs kept in the EBOOT (Edge Geometry): extract_spurs_jobs.py + lift_spurs_jobs.py
  3. the lifted-code patches, all idempotent: patch_lifted_jq.py (job queue push/sync -> runtime),
     patch_lifted_regions.py (Edge's loops as C loops), patch_lifted_zp.py (zero-product float sites),
     patch_lifted_fps.py (DSR_60FPS frame pacing), patch_lifted_sjlj.py (setjmp / longjmp that really jump:
     Lua's error recovery), patch_lifted_hgq.py (the HighGraphics task queue re-checked after a wait),
     patch_lifted_menumask.py (the menu mask to the runtime: the menu mouse), patch_lifted_point.py (hover-select:
     project/ds_point.cpp), patch_lifted_perf.py (the hitch recorder's step hook: project/ds_perf.cpp)
  3b. lift_opt.py: a faster copy of the patched PPU code in port/lift_opt, which the build compiles instead of
      port/recompiled (project/CMakeLists.txt, DS_LIFT_OPT). After every patch: they match the lifter's text.
      DSR_LIFT_OPT=0 turns it off, DSR_LIFT_OPT_PASSES=a,b,... picks its passes.
  4. FMOD's DSP plugins + dev_flash codecs, lifted position-independent (lift_ls_overlays.py); extra
     callback entries from port/spu_lsovl_db / logs/lsdump when present
  5. patch_lifted_decloop.py: SPU decrementer delay loops wait once, as long as on a PS3 (all SPU sources)

  python tools/lift_all.py [--jobs N] [--force] [--dev-flash DIR]

ps3recomp's tools import their siblings, so they run without -P / -I.
"""
import argparse, glob, os, subprocess, sys

CODE_END = '0x15704dc'
EDGE_JOB = 'port/spu/job_F78892CDA94E44F0/spu_recomp.c'


def run(args, log=None, cwd=None):
    print('  ' + ' '.join(os.path.basename(a) if i < 2 else a for i, a in enumerate(args)), flush=True)
    if log:
        if cwd and log != os.devnull and not os.path.isabs(log):
            log = os.path.join(cwd, log)   # the log lives next to what it describes (port/)
        with open(log, 'w') as f:
            r = subprocess.run(args, cwd=cwd, stdout=f, stderr=subprocess.STDOUT)
    else:
        r = subprocess.run(args, cwd=cwd)
    if r.returncode:
        sys.exit(f'failed ({r.returncode}): {" ".join(args)}' + (f' -- see {log}' if log else ''))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--jobs', type=int, default=8, help='lifter worker processes (default 8: keep the load moderate)')
    ap.add_argument('--force', action='store_true', help='redo the PPU/SPU lift even if it looks current')
    ap.add_argument('--dev-flash', default='dev_flash', help='dev_flash tree with sys/external/*.pic (optional)')
    a = ap.parse_args()
    py = sys.executable
    root = os.getcwd()
    R = os.path.join(root, 'deps', 'ps3recomp', 'tools')
    if not os.path.isfile('port/EBOOT.elf'):
        sys.exit('no port/EBOOT.elf: decrypt the EBOOT first')
    if not os.path.isfile(os.path.join(R, 'ppu_lifter.py')):
        sys.exit('no deps/ps3recomp: set up the toolkit first')

    stamp = 'port/.lifted'
    current = (os.path.isfile(stamp) and os.path.getmtime(stamp) >= os.path.getmtime('port/EBOOT.elf')
               and os.path.isfile('port/recompiled/ppu_recomp.h'))
    if a.force or not current:
        print('==> lift (PPU + SPU)', flush=True)
        if os.path.exists(stamp): os.remove(stamp)
        port = os.path.join(root, 'port')
        run([py, f'{R}/ppu_loader.py', 'EBOOT.elf', '-o', 'out/'], 'lift_loader.log', port)
        run([py, f'{R}/gen_imports.py', 'EBOOT.elf', '-o', 'out/imports_named.json'], 'lift_imports.log', port)
        run([py, f'{R}/ppu_lifter.py', 'EBOOT.elf', '--functions', 'out/EBOOT.functions.json',
             '--hle-stubs', 'out/EBOOT.imports.json', '--output', 'recompiled/', '--code-end', CODE_END,
             '--chunks', '64', '--jobs', str(a.jobs)], 'lift.log', port)
        run([py, f'{R}/extract_spu_images.py', 'EBOOT.elf', '--output', 'spu/images'], 'lift_spu_extract.log', port)
        run([py, f'{R}/build_spu_workloads.py', '--images', 'spu/images', '--lifted', 'spu',
             '--out', 'spu/spu_workloads.c', '--constructor'], 'lift_spu.log', port)
        open(stamp, 'w').close()
    else:
        print('==> lift: current (port/.lifted; --force to redo)', flush=True)

    print('==> SPURS jobs in the EBOOT (Edge Geometry)', flush=True)
    run([py, 'tools/extract_spurs_jobs.py', 'port/EBOOT.elf', 'port/spu_miss'])
    run([py, 'tools/lift_spurs_jobs.py', 'deps/ps3recomp', 'port/spu_miss', 'port/spu'], 'port/lift_jobs.log')

    print('==> lifted-code patches', flush=True)
    run([py, 'tools/patch_lifted_jq.py', 'port/spu'])
    for job in sorted(glob.glob('port/spu/job_*/spu_recomp.c')):
        run([py, 'tools/patch_lifted_regions.py', job], os.devnull)
    if os.path.isfile(EDGE_JOB):
        run([py, 'tools/patch_lifted_zp.py', EDGE_JOB])
        run([py, 'tools/patch_lifted_outline.py', EDGE_JOB])
        run([py, 'tools/patch_lifted_hand75c0.py', EDGE_JOB])   # x86-only hand kernel for the 75C0 loop (guarded in the source)
        run([py, 'tools/patch_lifted_hand4d68.py', EDGE_JOB])   # the same for the 4D68 decompression loop
        run([py, 'tools/patch_lifted_hand8760.py', EDGE_JOB])   # the same for the 8760 skinning loop (both outlined twins)
        run([py, 'tools/patch_lifted_hand68e8.py', EDGE_JOB])   # the same for the 68E8 bit-field loop
        run([py, 'tools/patch_lifted_hand4870.py', EDGE_JOB])   # the same for the 4870 cull loop (DSR_EDGE_HAND_4870=0 too)
    run([py, 'tools/patch_lifted_fps.py', 'port/recompiled'])
    run([py, 'tools/patch_lifted_sjlj.py', 'port/recompiled'])
    run([py, 'tools/patch_lifted_hgq.py', 'port/recompiled'])
    run([py, 'tools/patch_lifted_menumask.py', 'port/recompiled'])
    run([py, 'tools/patch_lifted_point.py', 'port/recompiled'])
    run([py, 'tools/patch_lifted_perf.py', 'port/recompiled'])

    # after every patch_lifted_* on port/recompiled; port/recompiled itself is not changed
    if os.environ.get('DSR_LIFT_OPT', '').strip() != '0':
        print('==> optimised copy of the PPU code (DSR_LIFT_OPT=0 turns it off)', flush=True)
        passes = os.environ.get('DSR_LIFT_OPT_PASSES', '').strip()
        run([py, 'tools/lift_opt.py', 'port/recompiled', 'port/lift_opt'] + (['--passes', passes] if passes else []))

    print('==> FMOD plugins, position-independent', flush=True)
    os.makedirs('logs/lsdump', exist_ok=True)
    extra = [p for p in (os.path.join(a.dev_flash, 'sys', 'external', n) for n in ('flashMP3.pic', 'flashATRAC.pic'))
             if os.path.isfile(p)]
    run([py, 'tools/lift_ls_overlays.py', 'deps/ps3recomp', 'logs/lsdump', 'port/spu/images', 'port/spu']
        + (['--extra'] + extra if extra else []))
    # after the overlays: two of the delay loops are in FMOD plugin code
    run([py, 'tools/patch_lifted_decloop.py', 'port/spu'])
    print('==> lift done', flush=True)


if __name__ == '__main__':
    main()
