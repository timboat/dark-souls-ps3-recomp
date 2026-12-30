#!/usr/bin/env bash
# Regenerate patches/darksouls-runtime.patch from deps/ps3recomp as it is now: every file that differs from the
# toolkit commit + patches/ps3recomp-local.patch goes into the patch (new files included), then the result is
# checked to apply cleanly on top of the same base. Run from the repository root.
#   tools/regen_runtime_patch.sh
#   tools/regen_runtime_patch.sh --check   # writes nothing: exit 0 when deps/ps3recomp holds exactly what the committed
#                                          # patch makes (line endings and blob ids aside), 1 when it has edits of its own
set -euo pipefail
CHECK=0; [ "${1:-}" = --check ] && CHECK=1
COMMIT=4e8f3ca87a3e1d87bb83b8b7e9348fe2685cd514
ROOT=$(pwd)
[ -d deps/ps3recomp/.git ] || { echo "no deps/ps3recomp"; exit 2; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
base() {   # $1: dir -> the toolkit at COMMIT with the local patch applied
    git clone -q --no-checkout "$ROOT/deps/ps3recomp" "$1"
    git -C "$1" checkout -q "$COMMIT"
    git -C "$1" apply --whitespace=nowarn "$ROOT/patches/ps3recomp-local.patch"
}
base "$T/a"
git -C "$T/a" add -A
git -C "$T/a" -c user.name=x -c user.email=x@x commit -q -m base
git -C deps/ps3recomp status --porcelain -uall | awk '{print $2}' | while read -r f; do
    mkdir -p "$(dirname "$T/a/$f")"; cp "deps/ps3recomp/$f" "$T/a/$f"
done
git -C "$T/a" add -A
git -C "$T/a" diff --cached --binary > "$T/new.patch"
base "$T/b"
if (( CHECK )); then
    # the committed patch may carry CRLF sections from a Windows checkout: compare with those made LF, without
    # the index lines (their blob ids follow the line endings)
    py=$(command -v python3); [ -x "$ROOT/.venv/bin/python" ] && py=$ROOT/.venv/bin/python
    # Windows: python3 may be only the Microsoft Store stub, which runs nothing
    { [ -n "$py" ] && "$py" -c '' 2>/dev/null; } || py=$(command -v python)
    # ... and without the function name after a hunk's "@@" (each git picks its own: Windows and macOS differ for .m files)
    "$py" "$ROOT/tools/patch_eol.py" patches/darksouls-runtime.patch "$T/b" | grep -v '^index ' | sed -E 's/^(@@ [^@]* @@).*/\1/' > "$T/old.cmp" || true
    grep -v '^index ' "$T/new.patch" | sed -E 's/^(@@ [^@]* @@).*/\1/' > "$T/new.cmp" || true
    if cmp -s "$T/old.cmp" "$T/new.cmp"; then echo "deps/ps3recomp matches patches/darksouls-runtime.patch"; exit 0; fi
    echo "deps/ps3recomp has edits of its own (not in patches/darksouls-runtime.patch):"
    "$py" - "$T/old.cmp" "$T/new.cmp" <<'PYEOF'
import re, sys
def sections(p):
    d = open(p, 'rb').read()
    return {m.group(1).decode(): part for part in re.split(rb'(?=^diff --git )', d, flags=re.M)
            for m in [re.match(rb'diff --git a/(\S+) b/', part)] if m}
a, b = sections(sys.argv[1]), sections(sys.argv[2])
for f in sorted(set(a) | set(b)):
    if a.get(f) != b.get(f): print('  ' + f)
PYEOF
    exit 1
fi
git -C "$T/b" apply --check --whitespace=nowarn "$T/new.patch"
# A section the committed patch already has (the same change, line endings and blob ids aside) is kept as it is
# committed: a checkout on the other OS has that file with other line endings, and its section would otherwise flip
# between CRLF and LF with every regeneration.
py=$(command -v python3); [ -x "$ROOT/.venv/bin/python" ] && py=$ROOT/.venv/bin/python
    # Windows: python3 may be only the Microsoft Store stub, which runs nothing
    { [ -n "$py" ] && "$py" -c '' 2>/dev/null; } || py=$(command -v python)
"$py" - patches/darksouls-runtime.patch "$T/new.patch" <<'PYEOF'
import re, sys
def split(d):
    return [p for p in re.split(rb'(?=^diff --git )', d, flags=re.M) if p]
def key(p):
    m = re.match(rb'diff --git a/(\S+) b/', p); return m.group(1) if m else None
def norm(p):
    return b'\n'.join(l for l in p.replace(b'\r\n', b'\n').split(b'\n') if not l.startswith(b'index '))
old = {key(p): p for p in split(open(sys.argv[1], 'rb').read())}
out = []
for p in split(open(sys.argv[2], 'rb').read()):
    o = old.get(key(p))
    out.append(o if o is not None and norm(o) == norm(p) else p)
open(sys.argv[2], 'wb').write(b''.join(out))
PYEOF
git -C "$T/b" apply --check --whitespace=nowarn "$T/new.patch" 2>/dev/null ||
    git -C "$T/b" apply --check --whitespace=nowarn <("$py" "$ROOT/tools/patch_eol.py" "$T/new.patch" "$T/b")
old=$(grep -c '^diff --git' patches/darksouls-runtime.patch || true); new=$(grep -c '^diff --git' "$T/new.patch")
cp "$T/new.patch" patches/darksouls-runtime.patch
echo "patches/darksouls-runtime.patch: $old -> $new files, applies cleanly on $COMMIT + ps3recomp-local.patch"
