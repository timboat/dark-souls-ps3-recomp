#!/usr/bin/env python3
"""patch_eol.py -- make a patch's line endings match the tree it is applied to.

A patch regenerated on Windows carries CRLF hunks for the files that are CRLF in a Windows checkout (Git's
autocrlf); the same files are LF in a Mac / Linux checkout, so the hunks do not apply there. Stripping every CR
breaks the other way: some toolkit files really do have CRLF lines. This converts a file's section to LF only
when that file has no CR in the target tree (a new file, or one that is LF there), and leaves the rest as is.

usage: python tools/patch_eol.py <patch> <tree> > fixed.patch
       python tools/patch_eol.py - <tree> < fixed.patch > normalized.patch

The patch may be given as "-" to read it from stdin, which is what a caller
that already has the bytes in memory does (the bytes are read and written
unchanged, so no encoding is lost on the way through).
"""
import os, re, sys


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    patch, tree = sys.argv[1], sys.argv[2]
    if patch == '-':
        data = sys.stdin.buffer.read()
    else:
        data = open(patch, 'rb').read()
    out = []
    for part in re.split(rb'(?=^diff --git )', data, flags=re.M):
        m = re.match(rb'diff --git a/(\S+) b/', part)
        if m and b'\r\n' in part:
            f = os.path.join(tree, m.group(1).decode())
            if not os.path.exists(f) or b'\r' not in open(f, 'rb').read():
                part = part.replace(b'\r\n', b'\n')
        out.append(part)
    sys.stdout.buffer.write(b''.join(out))


if __name__ == '__main__':
    main()
