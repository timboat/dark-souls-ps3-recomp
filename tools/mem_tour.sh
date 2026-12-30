#!/bin/zsh
# mem_tour.sh <tag> <60fps 0|1> [VAR=value ...] -- memory footprint over a fixed warp tour (macOS).
# Stops any running DarkSoulsRecomp first. Loads the test save from a scratch copy (never the hdd0/ saves): the
# title-menu presses below take the first save slot. Then it warps Blighttown, Burg, Izalith, Anor Londo,
# Kiln, AREA_S seconds each. Every 2 s it samples `footprint` of the game and of its host window process; at the end of
# each area it keeps a full `footprint` and `vmmap --summary` of the game. Results in $OUT/<tag>/:
#   samples.tsv  t  area  game_kb  window_kb  guest_fps   (phys_footprint, GPU memory included; fps: the host
#                window's latest [RSX FPS] line, PS3RECOMP_METAL_FPS=1)
#   <area>.footprint / <area>.vmmap, summary.txt
# Environment: SAVE (a savedata folder to copy, default ~/Documents/Dark-Souls-Recomp/test_save_backup),
# OUT (default logs/mem), MEMDIAG=1 (heap + leaks at Kiln), AREA_S (default 75), LOAD_S (title -> in game, default 120).
set -u
D=${0:A:h:h}
TAG=$1; FPS=$2; shift 2
SAVE=${SAVE:-$HOME/Documents/Dark-Souls-Recomp/test_save_backup}
OUT=${OUT:-$D/logs/mem}/$TAG; AREA_S=${AREA_S:-75}; LOAD_S=${LOAD_S:-120}
rm -rf $OUT; mkdir -p $OUT/gamedata/dev_hdd0/home/00000001/savedata/BLUS30782DRAKS005 $OUT/hdd1 $OUT/logs
cp -R $SAVE/ $OUT/gamedata/dev_hdd0/home/00000001/savedata/BLUS30782DRAKS005/
# the title menus: Cross through the logos / press start / Continue, with waits long enough for a cold start
print -l 'T 48000' '0x4000 20' 'T 22000' '0x4000 20' 'T 3000' '0x8 20' 'T 3000' '0x4000 20' 'T 2500' '0x8 20' \
         'T 3000' '0x4000 20' 'T 4000' '0x4000 20' > $OUT/pad.txt
AREA=title; print -r -- $AREA > $OUT/area

pkill -f DarkSoulsRecomp_window; pkill -x DarkSoulsRecomp; sleep 2
(cd $D && env "$@" DSR_60FPS=$FPS PS3RECOMP_METAL_FPS=1 DSR_SECONDS=$(( LOAD_S + AREA_S * 5 + 60 + ${MEMDIAG:-0} * 900 )) \
     PS3_GAMEDATA_ROOT=$OUT/gamedata PS3_HDD0_ROOT=$OUT/hdd0 PS3_HDD1_ROOT=$OUT/hdd1 DSR_LOG_DIR=$OUT/logs PAD_CMD_FILE=$OUT/pad.txt \
     mac/play.sh > $OUT/play.out 2>&1 &)
for i in {1..30}; do GPID=$(pgrep -x DarkSoulsRecomp | head -1); [ -n "$GPID" ] && break; sleep 1; done
WPID=$(pgrep -f DarkSoulsRecomp_window | head -1)
[ -n "${GPID:-}" ] || { print "game did not start"; exit 1; }
T0=$(date +%s)

fp_kb() {   # footprint in KB of pid $1 ("Footprint: 1.2 GB" etc.)
  footprint -p $1 2>/dev/null | awk '/Footprint:/ { for (i = 1; i <= NF; i++) if ($i == "Footprint:") {
      v = $(i+1); u = $(i+2); m = (u == "GB") ? 1048576 : (u == "MB") ? 1024 : (u == "KB") ? 1 : 1/1024;
      printf "%d", v * m; exit } }'
}
fps_now() { grep -a 'RSX FPS' $OUT/logs/last_run_err.txt 2>/dev/null | tail -1 | sed -E 's/.*guest=([0-9.]+).*/\1/'; }
( print -- "t\tarea\tgame_kb\twindow_kb\tguest_fps" > $OUT/samples.tsv
  while kill -0 $GPID 2>/dev/null; do
    print -- "$(( $(date +%s) - T0 ))\t$(<$OUT/area)\t$(fp_kb $GPID)\t$(fp_kb $WPID)\t$(fps_now)" >> $OUT/samples.tsv
    sleep 2
  done ) &
SAMPLER=$!

snap() { footprint -p $GPID > $OUT/$1.footprint 2>&1; vmmap --summary $GPID > $OUT/$1.vmmap 2>&1
  # MEMDIAG=1: also `heap` (allocations by size / type) and `leaks` at the last area -- slow, it stalls the game
  if [[ ${MEMDIAG:-0} == 1 && $1 == kiln ]]; then heap -s $GPID > $OUT/$1.heap 2>&1; leaks $GPID > $OUT/$1.leaks 2>&1; fi; }
sleep $LOAD_S; snap title_loaded
for spec in "blight 14 0 1400980" "burg 10 1 -1" "izalith 14 1 -1" "anor 15 1 1510980" "kiln 18 0 -1"; do
  set -- ${=spec}
  print -r -- $1 > $OUT/area
  print -r -- "G $2 $3 $4" >> $OUT/pad.txt
  print -- "$(( $(date +%s) - T0 ))\t$1" >> $OUT/warps.tsv
  sleep $(( AREA_S - 8 )); snap $1; sleep 8
done
print -r -- end > $OUT/area
pkill -f DarkSoulsRecomp_window; pkill -x DarkSoulsRecomp; sleep 2; kill $SAMPLER 2>/dev/null

python3 $D/tools/mem_summary.py $OUT $AREA_S
