#!/bin/sh
# Double-click in Finder: packs the logs of the last two runs, crash reports and this Mac's specs into
# logs/report_<date>.zip to attach to a GitHub issue (tools/make_report.py). No saves, game files or keys go in;
# your user name and the Mac's name are removed. Unhollowed.app's "Report a problem" makes the same zip.
cd "$(dirname "$0")/.." || exit 1
PY=.venv/bin/python
[ -x "$PY" ] || PY=$(command -v python3)
# (run it, not just find it: a Mac without Apple's command-line tools has a python3 that only asks to install them)
if [ -n "$PY" ] && "$PY" -c '' 2>/dev/null; then PYTHONUTF8=1 "$PY" tools/make_report.py "$@"; CODE=$?
else echo "No Python yet: install the game first (Unhollowed.app or mac/install.sh)."; CODE=1; fi
if [ -t 0 ]; then printf '\nPress Return to close.'; read -r _; fi
exit $CODE
