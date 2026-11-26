#!/usr/bin/env python3
"""install_firmware.py -- the PS3 firmware's dev_flash/ tree from the update on your disc, without RPCS3.

    tools/install_firmware.py --iso GAME.iso  -o dev_flash --keys KEYFILE   # PUP read from the disc image
    tools/install_firmware.py --pup PS3UPDAT.PUP -o dev_flash --keys KEYFILE
    tools/install_firmware.py ... --only sys/external                       # just that part of the tree
    tools/install_firmware.py --iso GAME.iso --info                         # describe the PUP, write nothing

The game loads a few firmware files at run time (FMOD's codecs sys/external/flashMP3.pic and flashATRAC.pic).
They are not in this repository; the disc carries the whole firmware as PS3_UPDATE/PS3UPDAT.PUP (3.70 on
BLUS-30782), and this unpacks it the way RPCS3's "Install Firmware" does:

    PUP ("SCEUF")  --entry 0x300-->  update_files.tar
    each dev_flash_*.tar.aa.* in it is an SCE package: metadata info AES-256-CBC with the SCEPKG erk/riv,
    metadata AES-128-CTR, sections AES-128-CTR (zlib when compressed); section 2 is a tar
    of dev_flash/...  -->  extracted under -o

The output is byte-identical to what RPCS3 installs from the same PUP. On a Redump image the PUP lies in an
unencrypted region, so --iso needs no disc key (--key HEX is used if part of it is encrypted).

The SCEPKG keys come from the key file tools/fetch_keys.py writes (a [scepkg] block, type=PKG, taken from
RPCS3's public rpcs3/Crypto/key_vault.h); when --keys names a file without them, fetch_keys.py is run to add
them. No key is in this repository and none is printed.

The tree is written to <out>.partial and renamed to <out> when complete (an existing <out> is an error unless
--force). Needs the `cryptography` (or pycryptodome) package, as tools/decrypt_self.py does.
"""
import argparse
import contextlib
import io
import os
import shutil
import struct
import sys
import tarfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import decrypt_self as ds   # noqa: E402  (AES wrapper, key-file parser, SCE metadata)
import fetch_keys          # noqa: E402

SECT = 2048
UPDATE_FILES_TAR = 0x300


class FwError(Exception):
    pass


def log(msg):
    print(msg, file=sys.stderr, flush=True)


# --------------------------------------------------------------------------
# reading the PUP
# --------------------------------------------------------------------------
def pup_from_iso(iso, key=None):
    """The disc's PS3_UPDATE/PS3UPDAT.PUP as bytes, straight from the image."""
    import iso_extract as ie
    with open(iso, 'rb') as f:
        regs = ie.regions(f.read(SECT))
        fl = ie.files_of(f)
        ent = fl.get('/PS3_UPDATE/PS3UPDAT.PUP')
        if ent is None:
            raise FwError('%s has no PS3_UPDATE/PS3UPDAT.PUP' % iso)
        _lba, size, exts = ent
        out = bytearray()
        for lba, esz in exts:
            n = (esz + SECT - 1) // SECT
            plain = all(any(s <= l <= e for s, e in regs) for l in (lba, lba + n - 1))
            f.seek(lba * SECT)
            buf = f.read(n * SECT)
            if not plain:
                if key is None:
                    # part of it is encrypted on this image: decrypt sector by sector
                    raise FwError('the PUP is in an encrypted region of this image: pass --key')
                buf = b''.join(
                    blk if any(s <= l <= e for s, e in regs) else ie.dec(key, blk, l)
                    for l, blk in ((lba + i, buf[i * SECT:(i + 1) * SECT]) for i in range(n)))
            out += buf[:esz]
    if len(out) != size:
        raise FwError('the PUP is truncated in the image')
    return bytes(out)


def pup_entries(pup):
    if len(pup) < 0x30 or pup[:8] != b'SCEUF\0\0\0':
        raise FwError('not a PS3 update (no SCEUF magic)')
    _m, pkg_ver, img_ver, nfiles, hdr_len, data_len = struct.unpack_from('>8sQQQQQ', pup, 0)
    if not 0 < nfiles < 256 or 0x30 + nfiles * 0x40 > len(pup):
        raise FwError('implausible PUP header (%d files)' % nfiles)
    files = {}
    for i in range(nfiles):
        eid, off, ln = struct.unpack_from('>QQQ', pup, 0x30 + i * 0x20)
        if off + ln > len(pup):
            raise FwError('PUP entry 0x%X is past the end of the file (truncated PUP?)' % eid)
        files[eid] = (off, ln)
    hashes = {}
    for i in range(nfiles):
        eid = struct.unpack_from('>Q', pup, 0x30 + nfiles * 0x20 + i * 0x20)[0]
        o = 0x30 + nfiles * 0x20 + i * 0x20 + 8
        hashes[eid] = pup[o:o + 20]
    return dict(package_version=pkg_ver, image_version=img_ver, header_length=hdr_len,
                data_length=data_len), files, hashes


def pup_version(pup, files):
    off, ln = files.get(0x100, (0, 0))   # entry 0x100: version.txt
    return pup[off:off + ln].decode('ascii', 'replace').strip() if ln else '?'


# --------------------------------------------------------------------------
# an SCE package (dev_flash_*.tar.aa.*)
# --------------------------------------------------------------------------
def sce_pkg_sections(d, keys):
    """The decrypted (and inflated) sections of an SCE package, as RPCS3's SCEDecrypter::MakeFile."""
    if len(d) < 0x60 or d[:4] != b'SCE\0':
        raise FwError('not an SCE file')
    _mg, _ver, key_rev, htype, meta_off, hdr_len, _dlen = struct.unpack_from('>4sIHHIQQ', d, 0)
    if htype != 3:
        raise FwError('SCE header type %d is not a package' % htype)
    off = 0x20 + meta_off
    enc = d[off:off + 0x40]
    last = None
    if key_rev & 0x8000:                       # debug package: metadata info in the clear
        cands = [None]
    else:
        cands = keys.pkg_key_sets(key_rev)
        if not cands:
            raise FwError('no SCEPKG key in the key file')
    for kv in cands:
        info = enc if kv is None else ds.AES.new(kv[0], ds.AES.MODE_CBC, kv[1]).decrypt(enc)
        try:
            sections, dkeys = ds.sce_metadata(d, off, hdr_len, info)
            break
        except ds.SelfError as e:
            last = e
    else:
        raise FwError('the package metadata did not decrypt with the SCEPKG key (%s)' % last)
    out = []
    for i, s in enumerate(sections):
        blob = d[s['data_off']:s['data_off'] + s['data_size']]
        if len(blob) != s['data_size']:
            raise FwError('section %d is truncated' % i)
        if s['encrypted'] == 3:
            if max(s['key_idx'], s['iv_idx']) >= len(dkeys):
                raise FwError('section %d key index out of range' % i)
            blob = ds.aes_ctr(dkeys[s['key_idx']], dkeys[s['iv_idx']], blob)
        if s['compressed'] == 2:
            try:
                blob = zlib.decompress(blob)
            except zlib.error as e:
                raise FwError('section %d does not inflate (%s)' % (i, e))
        out.append(blob)
    return out


# --------------------------------------------------------------------------
# install
# --------------------------------------------------------------------------
def safe_rel(name):
    """dev_flash/a/b -> a/b; None for anything outside dev_flash/ or with .. in it."""
    p = name.replace('\\', '/').lstrip('/')
    parts = [x for x in p.split('/') if x not in ('', '.')]
    if not parts or parts[0] != 'dev_flash' or '..' in parts:
        return None
    return '/'.join(parts[1:])


def install(pup, out, keys, only=None, verbose=False):
    _hdr, files, hashes = pup_entries(pup)
    if UPDATE_FILES_TAR not in files:
        raise FwError('the PUP has no update_files.tar (entry 0x300)')
    off, ln = files[UPDATE_FILES_TAR]
    upd = tarfile.open(fileobj=io.BytesIO(pup[off:off + ln]), mode='r:')
    pkgs = [m for m in upd.getmembers() if m.isfile() and os.path.basename(m.name).startswith('dev_flash_')]
    if not pkgs:
        raise FwError('update_files.tar has no dev_flash_* packages')
    only = [o.strip('/') for o in (only or []) if o.strip('/')]
    nfiles = nbytes = 0
    for n, m in enumerate(pkgs, 1):
        secs = sce_pkg_sections(upd.extractfile(m).read(), keys)
        if len(secs) < 3:
            raise FwError('%s has %d sections; expected 3 or more' % (m.name, len(secs)))
        inner = tarfile.open(fileobj=io.BytesIO(secs[2]), mode='r:')
        for t in inner.getmembers():
            rel = safe_rel(t.name)
            if rel is None:
                log('  skipped %s (outside dev_flash/)' % t.name)
                continue
            if only and not any(rel == o or rel.startswith(o + '/') or o.startswith(rel + '/') for o in only):
                continue
            dst = os.path.join(out, rel) if rel else out
            if t.isdir():
                os.makedirs(dst, exist_ok=True)
            elif t.isfile():
                if only and not any(rel == o or rel.startswith(o + '/') for o in only):
                    continue
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, 'wb') as w:
                    shutil.copyfileobj(inner.extractfile(t), w)
                nfiles += 1
                nbytes += t.size
            elif verbose:
                log('  skipped %s (not a file or folder)' % t.name)
        if verbose or n % 10 == 0 or n == len(pkgs):
            log('  %d/%d packages (%d files)' % (n, len(pkgs), nfiles))
    return nfiles, nbytes


def load_keys(path):
    """The key file, with the SCEPKG keys added by fetch_keys.py when it has none."""
    path = os.path.abspath(os.path.expanduser(path))
    k = ds.Keys.load(path) if os.path.exists(path) else ds.Keys()
    if not k.pkg_key_sets():
        log('the key file has no firmware-package key yet: fetching it (tools/fetch_keys.py)')
        with contextlib.redirect_stdout(sys.stderr):   # fetch_keys prints the key file's path
            rc = fetch_keys.main(['--out', path])
        if rc != 0:
            raise FwError('could not fetch the firmware-package key')
        k = ds.Keys.load(path)
        if not k.pkg_key_sets():
            raise FwError('%s still has no SCEPKG key' % path)
    return k


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument('--iso', help='the disc image (PS3_UPDATE/PS3UPDAT.PUP is read from it)')
    src.add_argument('--pup', help='a PS3UPDAT.PUP')
    ap.add_argument('--key', help='disc key (32 hex digits or a .dkey file), only if the PUP is encrypted on the image')
    ap.add_argument('-o', '--out', help='dev_flash folder to write')
    ap.add_argument('--keys', default=fetch_keys.default_path(), help='key file (default: %(default)s)')
    ap.add_argument('--only', action='append', help='only this path under dev_flash/ (repeatable), e.g. sys/external')
    ap.add_argument('--force', action='store_true', help='replace an existing --out')
    ap.add_argument('--info', action='store_true', help='describe the PUP, write nothing')
    ap.add_argument('-v', '--verbose', action='store_true')
    a = ap.parse_args(argv)
    try:
        if a.iso:
            key = None
            if a.key:
                kv = a.key
                if os.path.isfile(kv):
                    with open(kv, 'rb') as f:
                        raw = f.read()
                    kv = raw[:16].hex() if len(raw) == 16 else raw.decode('ascii', 'replace').strip()
                key = bytes.fromhex(kv)
            log('reading PS3_UPDATE/PS3UPDAT.PUP from %s' % a.iso)
            pup = pup_from_iso(a.iso, key)
        else:
            with open(a.pup, 'rb') as f:
                pup = f.read()
        hdr, files, hashes = pup_entries(pup)
        log('PUP: firmware %s, %d entries, %.0f MB' % (pup_version(pup, files), len(files), len(pup) / 2**20))
        if a.info:
            for eid, (off, ln) in sorted(files.items()):
                print('0x%04X  offset 0x%08X  %10d bytes' % (eid, off, ln))
            return 0
        if not a.out:
            ap.error('-o/--out is required')
        out = os.path.abspath(a.out)
        if os.path.exists(out) and not a.force:
            raise FwError('%s already exists (--force to replace it)' % out)
        keys = load_keys(a.keys)
        tmp = out + '.partial'
        shutil.rmtree(tmp, ignore_errors=True)
        os.makedirs(tmp)
        n, b = install(pup, tmp, keys, a.only, a.verbose)
        if a.only and n == 0:
            raise FwError('nothing under %s in this firmware' % ', '.join(a.only))
        if os.path.exists(out):
            shutil.rmtree(out)
        os.replace(tmp, out)
        log('  dev_flash: %d files, %.0f MB -> %s' % (n, b / 2**20, out))
        print(out)
        return 0
    except (FwError, ds.SelfError, tarfile.TarError, OSError, ValueError) as e:
        log('error: %s' % e)
        return 1


if __name__ == '__main__':
    sys.exit(main())
