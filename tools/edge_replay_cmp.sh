#!/usr/bin/env bash
# tools/edge_replay_cmp.sh <rounds> <variant dir name>...   e.g. tools/edge_replay_cmp.sh 7 avx2 avx2_new
# Replays $CORPUS (default logs/edgecap_iz: 400 real Edge jobs) through each exe in port/build_variants/<name>/, round-robin, and prints per variant
# the median / best / worst of the best-of-30 us per job, and whether every run was exact.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 1
ROUNDS="$1"; shift
if tasklist //fo csv | cut -d, -f1 | grep -i -q -E '^"DarkSoulsRecomp'; then echo "DarkSoulsRecomp is running -- not starting"; exit 2; fi
declare -A RES; declare -A OK
for v in "$@"; do RES[$v]=""; OK[$v]=1; done
for ((i = 0; i < ROUNDS; i++)); do
  for v in "$@"; do
    rm -rf gamedata && cp -r saves gamedata
    exe="$(pwd -W)/port/build_variants/$v/DarkSoulsRecomp.exe"
    DSR_EXE="$exe" bash tools/run_dev.sh 120 DSR_EDGE_REPLAY=${CORPUS:-logs/edgecap_iz} DSR_EDGE_REPLAY_REPS=30 > logs/replay_cmp_driver.txt 2>&1
    line=$(grep -a "edgecap\] replay" logs/run_err.txt | tail -1)
    us=$(echo "$line" | sed -n 's/.*(\([0-9.]*\) us\/job).*/\1/p')
    echo "$line" | grep -q " 400 job(s) exact, 0 mismatched" || OK[$v]=0
    RES[$v]="${RES[$v]} $us"
  done
done
for v in "$@"; do
  python - "$v" "${OK[$v]}" ${RES[$v]} <<'EOF'
import sys, statistics as st
v, ok, xs = sys.argv[1], sys.argv[2], [float(x) for x in sys.argv[3:]]
print("%-12s median %6.2f  best %6.2f  worst %6.2f us/job  (%d runs)  %s" % (v, st.median(xs), min(xs), max(xs), len(xs), "all exact" if ok == "1" else "MISMATCH SEEN"))
EOF
done
