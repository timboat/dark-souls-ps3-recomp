#!/bin/zsh
# Unhollowed: install Dark Souls (BLUS-30782) natively on macOS from your own disc image, in one go -- what the
# Unhollowed app's Install button runs (mac/installer):
#
#   DSR_ISO="/path/to/Dark Souls (USA) (En,Fr,Es).iso" mac/install.sh      # a .dkey next to it is used
#   DSR_ISO=<Redump .iso or .zip of it> DSR_KEY=<32 hex digits or a .dkey file> mac/install.sh
#   mac/install.sh [step ...]                                             # only those steps of mac/setup.sh
#
# It checks the free disk space, unpacks a .zip of the image if you gave one (into cache/disc, removed again
# once the install is done), then runs mac/setup.sh. Run it again after a failure or a quit and it continues:
# each step of mac/setup.sh skips what is already done. One install at a time in this folder. Then: mac/play.sh.
# Environment: what mac/setup.sh reads (DSR_ISO, DSR_KEY, JOBS, PY, ...), DSR_NEED_GB (the free space asked for).
set -e
setopt pipefail
here=${0:A:h}
ROOT=${here:h}
cd "$ROOT"
for p in /usr/local/bin /opt/homebrew/bin; do [ -d "$p" ] && path=("$p" ${path:#$p}); done
export PATH

say()  { print -r -- "==> $*"; }
fail() { print -r -- "ERROR: $*"; exit 1; }

mkdir -p "$ROOT/logs"
lock=$ROOT/logs/install.pid
if [ -f "$lock" ] && kill -0 "$(cat "$lock")" 2>/dev/null; then
    fail "another install is already running in $ROOT (process $(cat "$lock")). Wait for it, or stop it, and run this again."
fi
print -r -- $$ >"$lock"
trap 'rm -f "$lock"' EXIT

extracted=0; [ -f "$ROOT/game/.extracted" ] && extracted=1
built=0; [ -x "$ROOT/port/build_mac/DarkSoulsRecomp" ] && [ -x "$ROOT/port/build_mac/DarkSoulsRecomp_window" ] && built=1

# A .zip of the image (Redump's download): the .iso inside it, unpacked next to the port.
zip_tmp=$ROOT/cache/disc
iso_bytes=0
if (( ! extracted )) && [[ "${DSR_ISO:l}" == *.zip ]]; then
    [ -f "$DSR_ISO" ] || fail "no such file: $DSR_ISO"
    # the .dkey sits next to the .zip, not next to the unpacked .iso
    if [ -z "$DSR_KEY" ]; then
        for k in "${DSR_ISO:r}".dkey "${DSR_ISO:r}".key; do [ -f "$k" ] && { export DSR_KEY=$k; break; }; done
    fi
    member=$(zipinfo -1 "$DSR_ISO" 2>/dev/null | grep -i '\.iso$' | head -n 1) || true
    [ -n "$member" ] || fail "there is no .iso inside $DSR_ISO"
    pat=${member//\[/\\[}   # unzip takes member names as wildcard patterns
    iso_bytes=$(unzip -Zl "$DSR_ISO" "$pat" 2>/dev/null | awk 'NR==1 {print $4}') || true
    [[ "$iso_bytes" == <-> ]] || iso_bytes=0
fi

# What an install leaves on the disk (measured): the game files 4.7 GB, port/ 2.0 GB (the build 1.4 of it), the
# toolkit and the venv 0.1 GB; asked for with room for the build on the way. A .zip needs the unpacked .iso too.
if (( ! built )); then
    need=${DSR_NEED_GB:-15}
    (( extracted )) && need=$(( need > 8 ? need - 8 : 2 ))
    unpacked=0; [ -n "$member" ] && [ -f "$zip_tmp/$member" ] && unpacked=$(stat -f %z "$zip_tmp/$member")
    (( iso_bytes > unpacked )) && need=$(( need + (iso_bytes - unpacked + 1073741823) / 1073741824 ))
    have=$(( $(df -k "$ROOT" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
    (( have >= need )) || fail "not enough free disk space: $have GB free, about $need GB are needed. Free some space and run this again."
fi

if [ -n "$member" ]; then
    say "unzip (the disc image from the .zip)"
    if [ ! -f "$zip_tmp/$member" ] || [ "$(stat -f %z "$zip_tmp/$member")" != "$iso_bytes" ]; then
        rm -rf "$zip_tmp"; mkdir -p "$zip_tmp"
        unzip -q -o "$DSR_ISO" "$pat" -d "$zip_tmp" || { rm -rf "$zip_tmp"; fail "could not unpack $DSR_ISO"; }
    fi
    export DSR_ISO=$zip_tmp/$member
    print -r -- "  $member"
fi

"$here/setup.sh" "$@"
[ -f "$ROOT/game/.extracted" ] && rm -rf "$zip_tmp"
(( $# )) || print -r -- "Installed. Play with mac/play.sh (or the Unhollowed app's PLAY)."
