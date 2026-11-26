"""Probe/extract files from a PS3 disc ISO (plain regions read from sector 0; encrypted sectors
are AES-128-CBC with the disc key, IV = sector number). Needs the `cryptography` package for --key.
usage: iso_extract.py <iso> probe | list | get <out_dir> [--key HEX] (--all | PATH ...)
       iso_extract.py <iso> status [--key HEX]
A decrypted image (the same layout with the encrypted regions already decrypted, e.g. a backup made on a
PS3 or by a dumper's "decrypt" option, or one whose sector-0 table lists the whole disc as plain) is
extracted without --key; with --key it would be decrypted twice.
`status` tells which kind an image is, from the first sector of PS3_GAME/USRDIR/EBOOT.BIN (an SCE file:
"SCE\0"). It prints one word and exits 0: `decrypted` (no key needed), `encrypted` (a key is needed;
no --key given) or `key-ok` (encrypted, and --key decrypts it). A wrong --key prints `key-wrong` and exits
1; an image that is not a PS3 game disc exits 2.
"""
import struct, sys, os
SECT = 2048

def regions(s0):
    n = struct.unpack('>I', s0[0:4])[0]
    return [struct.unpack('>II', s0[8 + i * 8:16 + i * 8]) for i in range(n)]

def dec(key, buf, lba):
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    d = Cipher(algorithms.AES(key), modes.CBC(b'\0' * 12 + struct.pack('>I', lba))).decryptor()
    return d.update(buf) + d.finalize()

def files_of(f):
    def rd(lba, n):
        f.seek(lba * SECT); return f.read(n)
    out = {}
    def walk(lba, size, path):
        d = rd(lba, size); i = 0
        while i < len(d):
            L = d[i]
            if L == 0: i = (i // SECT + 1) * SECT; continue
            r = d[i:i + L]; ext = struct.unpack('<I', r[2:6])[0]; sz = struct.unpack('<I', r[10:14])[0]
            name = r[33:33 + r[32]]
            if name not in (b'\0', b'\1'):
                nm = name.decode('latin1').split(';')[0]
                if r[25] & 2: walk(ext, sz, path + nm + '/')
                else:
                    # ISO9660 multi-extent (flag 0x80): a >4 GiB file is several records with one name
                    k = path + nm
                    if k in out and out[k][3]:
                        _, tot, exts, _ = out[k]; exts.append((ext, sz)); out[k] = (exts[0][0], tot + sz, exts, bool(r[25] & 0x80))
                    else: out[k] = (ext, sz, [(ext, sz)], bool(r[25] & 0x80))
            i += L
    pvd = rd(16, SECT); root = pvd[156:190]
    walk(struct.unpack('<I', root[2:6])[0], struct.unpack('<I', root[10:14])[0], '/')
    return {k: v[:3] for k, v in out.items()}

def status(f, regs, fl, key=None):
    e = fl.get('/PS3_GAME/USRDIR/EBOOT.BIN')
    if e is None:
        return 'not-ps3', 2
    lba = e[0]
    f.seek(lba * SECT); s = f.read(SECT)
    if len(s) < SECT:
        return 'not-ps3', 2
    if s[:4] == b'SCE\0' or any(st <= lba <= en for st, en in regs):
        return 'decrypted', 0
    if key is None:
        return 'encrypted', 0
    return ('key-ok', 0) if dec(key, s, lba)[:4] == b'SCE\0' else ('key-wrong', 1)

def main():
    a = sys.argv[1:]; key = None
    if '--key' in a:
        i = a.index('--key'); key = bytes.fromhex(a[i + 1]); del a[i:i + 2]
    f = open(a[0], 'rb'); s0 = f.read(SECT); f.seek(SECT); s1 = f.read(SECT)
    if a[1] == 'status':
        f.seek(16 * SECT); pvd = f.read(SECT)
        try:
            if pvd[1:6] != b'CD001' or s1[:12] != b'PlayStation3': raise ValueError('not a PS3 disc image')
            regs = regions(s0); fl = files_of(f)
        except (struct.error, IndexError, ValueError, RecursionError):
            print('not-ps3'); sys.exit(2)
        word, rc = status(f, regs, fl, key)
        print(word); sys.exit(rc)
    regs = regions(s0)
    fl = files_of(f)
    if a[1] == 'probe':
        print('regions', len(regs), regs[:6], '...')
        print('sector1 id', s1[:16])
        print('files', len(fl), 'total', sum(v[1] for v in fl.values()) / 2**30, 'GiB')
        lba = fl['/PS3_GAME/USRDIR/EBOOT.BIN'][0]
        f.seek(lba * SECT); print('EBOOT lba', lba, 'first bytes', f.read(8))
        print('EBOOT in plain region:', any(s <= lba <= e for s, e in regs))
    elif a[1] == 'list':
        for k, (l, s, _x) in sorted(fl.items(), key=lambda t: t[0]): print(f'{s:12d} {l:9d} {k}')
    elif a[1] == 'get':
        od = a[2]
        paths = a[3:]
        if paths == ['--all']:
            paths = [k for k in fl if not k.startswith('/PS3_UPDATE/')]
        for n, p in enumerate(sorted(paths, key=lambda k: fl['/' + k.lstrip('/')][0])):
            p = '/' + p.lstrip('/'); lba, sz, exts = fl[p]; o = os.path.join(od, p.lstrip('/')); os.makedirs(os.path.dirname(o), exist_ok=True)
            with open(o, 'wb') as w:
                for lba, esz in exts:
                    left = esz; l = lba
                    while left > 0:
                        f.seek(l * SECT); s = f.read(SECT)
                        if key and not any(st <= l <= e for st, e in regs): s = dec(key, s, l)
                        w.write(s[:min(SECT, left)]); left -= SECT; l += 1
            if len(paths) < 20 or n % 50 == 0: print('got', p, sz, flush=True)

if __name__ == '__main__':
    main()
