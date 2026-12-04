#!/usr/bin/env python3
"""regen_runtime_patch.py -- regenerate patches/darksouls-runtime.patch on Windows.

The port's runtime changes live in two places: the working tree of
deps/ps3recomp (a git checkout of the toolkit) and the patch file that
carries them. This is the Python equivalent of tools/regen_runtime_patch.sh,
which needs bash and therefore does not run in a plain PowerShell prompt.

It does exactly what the shell script does:

  1. Build the BASE: the toolkit at the pinned commit with
     patches/ps3recomp-local.patch applied. Every change that is not in
     that base is the runtime patch.
  2. Copy the current deps/ps3recomp working tree over the base, and take
     the staged diff as the new patch.
  3. Check that the new patch applies cleanly on a fresh base.
  4. Keep each unchanged file section's COMMITTED line endings: a checkout on
     the other OS has that file with other line endings, and the section
     would otherwise flip between CRLF and LF with every regeneration, which
     is how a 5,000-line diff of nothing appears in a review.

  --check writes nothing: it exits 0 when deps/ps3recomp holds exactly what
  the committed patch makes (line endings and blob ids aside), and 1 when it
  has edits of its own. That is the CI gate: a change in deps/ps3recomp that
  never reached the patch file is a change nobody else will get.

  Run from the repository root:
      python tools/regen_runtime_patch.py
      python tools/regen_runtime_patch.py --check
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

COMMIT = '4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514'
PATCH_NAME = 'darksouls-runtime.patch'
LOCAL_PATCH = 'ps3recomp-local.patch'

# One file's section of a patch.
_SECTION_SPLIT = re.compile(rb'(?=^diff --git )', re.M)
_SECTION_KEY = re.compile(rb'diff --git a/(\S+) b/')


def git(args, cwd=None, check=True, capture=True, input=None):
    r = subprocess.run(['git'] + args, cwd=cwd, input=input,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and r.returncode != 0:
        sys.stderr.write(r.stderr.decode('utf-8', 'replace'))
        raise SystemExit('git %s failed (exit %d)' % (' '.join(args), r.returncode))
    return r


def sections(data):
    """The patch split into one entry per file."""
    out = []
    for part in _SECTION_SPLIT.split(data):
        if not part:
            continue
        m = _SECTION_KEY.match(part)
        out.append((m.group(1) if m else None, part))
    return out


def normalise(part):
    """A section with the line endings and the blob ids taken out, so two
    sections that differ only in those compare equal."""
    return b'\n'.join(l for l in part.replace(b'\r\n', b'\n').split(b'\n')
                      if not l.startswith(b'index '))


def build_base(dst, root):
    """The toolkit at COMMIT with the local patch applied."""
    sdk = os.path.join(root, 'deps', 'ps3recomp')
    git(['clone', '-q', '--no-checkout', sdk, dst])
    git(['checkout', '-q', COMMIT], cwd=dst)
    git(['apply', '--whitespace=nowarn', os.path.join(root, 'patches', LOCAL_PATCH)], cwd=dst)
    # The staged diff must be measured against the base *with* the local patch
    # applied. Without this commit, every file of ps3recomp-local.patch would
    # show up again as a "new" runtime change (the shell script does the same).
    git(['add', '-A'], cwd=dst)
    git(['-c', 'user.name=x', '-c', 'user.email=x@x', 'commit', '-q', '-m', 'base'], cwd=dst)


def new_patch(root, work):
    """The patch that turns the base into the current deps/ps3recomp."""
    sdk = os.path.join(root, 'deps', 'ps3recomp')

    # The files that differ from the base's HEAD, new ones included.
    r = git(['status', '--porcelain', '-uall'], cwd=sdk)
    files = []
    for line in r.stdout.decode('utf-8', 'replace').splitlines():
        if not line.strip():
            continue
        # "XY path" -- the path starts at column 3.
        path = line[3:].strip()
        if ' -> ' in path:      # a rename: both sides matter
            path = path.split(' -> ')[-1]
        files.append(path.strip('"'))

    for f in files:
        src = os.path.join(sdk, f)
        dst = os.path.join(work, f)
        if os.path.isdir(src):
            continue
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)

    git(['add', '-A'], cwd=work)
    r = git(['diff', '--cached', '--binary'], cwd=work)
    return r.stdout


def patch_eol(patch_bytes, tree):
    """The patch with each file's section normalised to the line endings that
    file has in the tree (tools/patch_eol.py)."""
    py = sys.executable
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'patch_eol.py')
    r = subprocess.run([py, script, '-', tree], input=patch_bytes,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        sys.stderr.write(r.stderr.decode('utf-8', 'replace'))
        raise SystemExit('patch_eol.py failed')
    return r.stdout

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--check', action='store_true',
                    help='write nothing; exit 0 when deps/ps3recomp matches the committed patch')
    ap.add_argument('--root', default=None, help='the repository root (default: this script\'s parent)')
    a = ap.parse_args(argv)

    root = a.root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    root = os.path.abspath(root)
    os.chdir(root)

    sdk = os.path.join(root, 'deps', 'ps3recomp')
    if not os.path.isdir(os.path.join(sdk, '.git')):
        print('no deps/ps3recomp', file=sys.stderr)
        return 2

    committed_path = os.path.join(root, 'patches', PATCH_NAME)
    if not os.path.isfile(committed_path):
        print('no patches/%s' % PATCH_NAME, file=sys.stderr)
        return 2

    tmp = tempfile.mkdtemp(prefix='regen-')
    try:
        base_a = os.path.join(tmp, 'a')
        build_base(base_a, root)

        fresh = new_patch(root, base_a)

        base_b = os.path.join(tmp, 'b')
        build_base(base_b, root)

        if a.check:
            # The committed patch may carry CRLF sections from a Windows
            # checkout; compare with those made LF, without the index lines
            # (their blob ids follow the line endings).
            old = open(committed_path, 'rb').read()
            old_cmp = b'\n'.join(l for l in patch_eol(old, base_b).split(b'\n')
                                 if not l.startswith(b'index '))
            new_cmp = b'\n'.join(l for l in fresh.split(b'\n')
                                 if not l.startswith(b'index '))
            if old_cmp == new_cmp:
                print('deps/ps3recomp matches patches/%s' % PATCH_NAME)
                return 0
            print('deps/ps3recomp has edits of its own (not in patches/%s):' % PATCH_NAME)
            # Compare sections the same way as the whole patch: without the
            # index lines (their abbreviated blob ids have different lengths
            # depending on the git version that wrote the patch).
            old_s = {k: normalise(v) for k, v in sections(patch_eol(old, base_b))}
            new_s = {k: normalise(v) for k, v in sections(fresh)}
            for f in sorted(set(old_s) | set(new_s), key=lambda b: (b or b'')):
                if old_s.get(f) != new_s.get(f):
                    print('  ' + (f.decode('utf-8', 'replace') if f else '?'))
            return 1

        # It has to apply on a fresh base, or the patch is broken.
        r = git(['apply', '--check', '--whitespace=nowarn', '-'], cwd=base_b,
                check=False, input=fresh)
        if r.returncode != 0:
            # Retry with the line endings normalized to the tree's.
            normalized = patch_eol(fresh, base_b)
            r = git(['apply', '--check', '--whitespace=nowarn', '-'], cwd=base_b,
                    check=False, input=normalized)
            if r.returncode != 0:
                sys.stderr.write(r.stderr.decode('utf-8', 'replace'))
                raise SystemExit('the regenerated patch does not apply on the base')
            fresh = normalized

        # A section the committed patch already has (the same change, line
        # endings and blob ids aside) is kept as it is committed.
        old_sections = dict(sections(open(committed_path, 'rb').read()))
        out = []
        for key, part in sections(fresh):
            old = old_sections.get(key)
            out.append(old if old is not None and normalise(old) == normalise(part) else part)
        fresh = b''.join(out)

        old_count = open(committed_path, 'rb').read().count(b'diff --git ')
        new_count = fresh.count(b'diff --git ')
        with open(committed_path, 'wb') as f:
            f.write(fresh)
        print('patches/%s: %d -> %d files, applies cleanly on %s + %s'
              % (PATCH_NAME, old_count, new_count, COMMIT, LOCAL_PATCH))
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == '__main__':
    sys.exit(main())
