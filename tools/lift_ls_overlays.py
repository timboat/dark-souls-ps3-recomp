#!/usr/bin/env python3
"""lift_ls_overlays.py -- lift SPU plugins at the local-store address a title relocated them to.

Dark Souls' FMOD SPU mixer loads its DSP/codec plugins (the small `fmod_dsp_*` SPU ELFs embedded in
the EBOOT, and firmware .pic codecs) into swap slots at runtime-chosen LS addresses and applies their
relocations there. Code lifted at the ELF's own address never matches, so the runtime fell back to
the SPU interpreter for every call (~235/s): FMOD missed ~60% of its audio blocks.

Input: whole-LS dumps written by the runtime with SPU_DUMP_UNLIFTED=<dir> (ls_img<id>_pc<pc>.bin,
one per distinct miss). For every dump this finds which plugin's .text sits around the missed pc and
at which base, cuts the relocated .text out of the dump, lifts it at that LS address, and writes:

  <spu_dir>/lsovl_<plugin>_<lsa>/spu_recomp.{c,h}   (picked up by the project's SPU glob)
  <spu_dir>/lsovl_register.c                         (constructor: spu_begin_image + spu_lsovl_register)

The runtime uses an overlay only while LS holds exactly those bytes, so a plugin at another address,
or a different plugin in the same slot, falls back to the interpreter (and gets dumped for next time).
Generated output embeds the title's code bytes: it lives under port/ (never committed).

usage: python tools/lift_ls_overlays.py <ps3recomp_dir> <dump_dir> <plugin_elf_dir> <spu_dir> [--extra file.pic ...]
"""
import argparse, glob, os, re, struct, subprocess, sys

FIRST_IMAGE_ID = 300


def text_of(path):
    """(text_vaddr, text_bytes, entry) of an SPU ELF / .pic, from its section headers."""
    d = open(path, 'rb').read()
    if d[:4] != b'\x7fELF':
        return None
    u16 = lambda o: struct.unpack_from('>H', d, o)[0]
    u32 = lambda o: struct.unpack_from('>I', d, o)[0]
    entry, phoff, shoff, phn, shn, shstr = u32(0x18), u32(0x1C), u32(0x20), u16(0x2C), u16(0x30), u16(0x32)
    if shoff and shoff + shn * 40 <= len(d):
        S = [struct.unpack_from('>10I', d, shoff + i * 40) for i in range(shn)]
        so = S[shstr][4]
        for s in S:
            name = d[so + s[0]:d.index(b'\0', so + s[0])]
            if name == b'.text' and s[1] == 1 and s[5]:
                return s[3], d[s[4]:s[4] + s[5]], entry
    # no sections: the first executable PT_LOAD
    for i in range(phn):
        t, off, va, pa, fs, ms, fl, al = struct.unpack_from('>8I', d, phoff + i * 32)
        if t == 1 and fs and fl & 1:
            return va, d[off:off + fs], entry
    return None


def find_base(ls, text, step=32):
    """LS address of text[0] in this dump: the offset most 32-byte probes agree on."""
    votes, total = {}, 0
    for k in range(0, len(text) - 32, step):
        probe = text[k:k + 32]
        if probe.count(0) > 24:
            continue
        total += 1
        j = ls.find(probe)
        while j >= 0:
            votes[j - k] = votes.get(j - k, 0) + 1
            j = ls.find(probe, j + 4)
            if len(votes) > 4096:
                break
    if not votes or not total:
        return None
    lsa, n = max(votes.items(), key=lambda t: t[1])
    return lsa if n * 2 >= total else None   # most of the code must match; the rest is relocated


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ps3recomp'); ap.add_argument('dumps'); ap.add_argument('plugins'); ap.add_argument('spu_dir')
    ap.add_argument('--extra', nargs='*', default=[], help='more plugin ELFs, e.g. dev_flash .pic codecs')
    a = ap.parse_args()
    sys.path.insert(0, os.path.join(a.ps3recomp, 'tools'))
    from wrap_spu_elf import wrap
    from build_spu_workloads import debase_includes

    plugins = []
    for p in sorted(glob.glob(os.path.join(a.plugins, '*.elf'))) + a.extra:
        t = text_of(p)
        if t and len(t[1]) <= 0x20000:
            plugins.append((os.path.splitext(os.path.basename(p))[0], t))

    # Every (plugin, LS address) ever seen is kept in <spu_dir>/../spu_lsovl_db (relocated .text +
    # entry list), so a later run that only dumps the NEW misses still regenerates all overlays.
    import json
    db = os.path.join(os.path.dirname(os.path.abspath(a.spu_dir)), 'spu_lsovl_db')
    os.makedirs(db, exist_ok=True)
    combos = {}   # (plugin, lsa) -> {'text': bytes, 'pcs': set, 'entry': int}
    for meta in glob.glob(os.path.join(db, '*.json')):
        j = json.load(open(meta))
        combos[(j['plugin'], j['lsa'])] = {'text': open(meta[:-5] + '.bin', 'rb').read(),
                                           'pcs': set(j['pcs']), 'entry': j['entry']}
    for dump in sorted(glob.glob(os.path.join(a.dumps, 'ls_img*_pc*.bin'))):
        m = re.search(r'ls_img(\d+)_pc([0-9A-Fa-f]+)\.bin$', dump)
        pc = int(m.group(2), 16)
        ls = open(dump, 'rb').read()
        hit = None
        for name, (va, text, entry) in plugins:
            lsa = find_base(ls, text)
            if lsa is not None and lsa <= pc < lsa + len(text):
                hit = (name, lsa, ls[lsa:lsa + len(text)], va, entry)
                break
        if not hit:
            print(f'{os.path.basename(dump)}: pc 0x{pc:05X} is in no known plugin -- left to the interpreter')
            continue
        name, lsa, code, va, entry = hit
        c = combos.setdefault((name, lsa), {'text': code, 'pcs': set(), 'entry': lsa + (entry - va)})
        if c['text'] != code:
            print(f'{name} @0x{lsa:05X}: dumps disagree on the relocated bytes -- keeping the first')
        c['pcs'].add(pc)
        print(f'{os.path.basename(dump)}: pc 0x{pc:05X} = {name} .text at LS 0x{lsa:05X} (+0x{len(code):X})')
    for (name, lsa), c in combos.items():
        key = os.path.join(db, f'{name}_{lsa:05X}')
        open(key + '.bin', 'wb').write(c['text'])
        json.dump({'plugin': name, 'lsa': lsa, 'entry': c['entry'], 'pcs': sorted(c['pcs'])}, open(key + '.json', 'w'))

    os.makedirs(a.spu_dir, exist_ok=True)
    for old in glob.glob(os.path.join(a.spu_dir, 'lsovl_*')):
        if os.path.isdir(old):
            for f in glob.glob(os.path.join(old, '*')): os.remove(f)
            os.rmdir(old)
    reg_ext, reg_body, blobs = [], [], []
    for idx, ((name, lsa), c) in enumerate(sorted(combos.items())):
        tag = f'lsovl_{name.split("_at_")[0]}_{lsa:05X}'
        out = os.path.join(a.spu_dir, tag)
        os.makedirs(out)
        elf = os.path.join(out, 'code.elf')
        entry = c['entry'] if lsa <= c['entry'] < lsa + len(c['text']) else lsa
        open(elf, 'wb').write(wrap(c['text'], base=lsa, entry=entry))
        extra = ','.join(f'0x{p:X}' for p in sorted(c['pcs'] | {entry}))
        r = subprocess.run([sys.executable, os.path.join(a.ps3recomp, 'tools', 'spu_lifter.py'), elf,
                            '--auto-functions', elf, '--extra-funcs', extra, '--symbol-prefix', tag + '_',
                            '-o', out], capture_output=True, text=True)
        os.remove(elf)
        if r.returncode:
            sys.exit(f'lift failed for {tag}:\n{r.stdout}\n{r.stderr}')
        for f in ('spu_recomp.h', 'spu_recomp.c'):
            debase_includes(os.path.join(out, f))
        image_id = FIRST_IMAGE_ID + idx
        reg_ext.append(f'extern void {tag}_spu_recomp_register(void);')
        blobs.append(f'static const unsigned char {tag}_bytes[{len(c["text"])}] = {{' +
                     ','.join(str(b) for b in c['text']) + '};')
        reg_body.append(f'    spu_begin_image({image_id}); {tag}_spu_recomp_register();\n'
                        f'    spu_lsovl_register({image_id}, 0x{lsa:05X}u, {len(c["text"])}u, {tag}_bytes);')
        print(f'{tag}: image {image_id}, entries {extra}')
    src = ['/* Generated by tools/lift_ls_overlays.py: SPU plugins lifted at their runtime LS address. */',
           '#include <stdint.h>', 'extern void spu_begin_image(int image_id);',
           'extern void spu_lsovl_register(int image_id, uint32_t lsa, uint32_t size, const uint8_t* bytes);']
    src += reg_ext + blobs + ['', '__attribute__((constructor)) static void lsovl_register_all(void)', '{']
    src += reg_body + ['}', '']
    open(os.path.join(a.spu_dir, 'lsovl_register.c'), 'w').write('\n'.join(src))
    print(f'{len(combos)} overlay(s) -> {os.path.join(a.spu_dir, "lsovl_register.c")}')


if __name__ == '__main__':
    main()
