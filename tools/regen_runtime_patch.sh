#!/usr/bin/env bash
# Regenerate patches/darksouls-runtime.patch from deps/ps3recomp as it is now: every file that differs from the
# toolkit commit + patches/ps3recomp-local.patch goes into the patch (new files included), then the result is
# checked to apply cleanly on top of the same base. Run from the repository root.
#   tools/regen_runtime_patch.sh
set -euo pipefail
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
git -C "$T/b" apply --check --whitespace=nowarn "$T/new.patch"
old=$(grep -c '^diff --git' patches/darksouls-runtime.patch || true); new=$(grep -c '^diff --git' "$T/new.patch")
cp "$T/new.patch" patches/darksouls-runtime.patch
echo "patches/darksouls-runtime.patch: $old -> $new files, applies cleanly on $COMMIT + ps3recomp-local.patch"
