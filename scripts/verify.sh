#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
# Invoke once from the fresh run directory. Keep evidence on failure.
set -euo pipefail -C
export LC_ALL=C
stop() { echo "Verification stopped. $*" >&2; exit 1; }
[[ $# == 5 && $0 == /* && $(pwd -P) == */data/output/* ]] || stop 'Use film.sh verify.'
rules="$(dirname "$0")/timeline.awk"
movie=$1 size=$2 fps=$3 total=$4 audio=$5
[[ $movie =~ ^[a-zA-Z0-9_-]+[.]mp4$ && $movie != -* ]] || stop 'Invalid movie'
for file in "$movie" encode.log encode.time "$rules"; do
    [[ ! -L $file && -f $file && -s $file ]] || stop "Missing, empty or linked input $file"
done
[[ ! -e checks && ! -L checks ]] || stop 'Checks destination occupied.'
grep -Fq '(h264_videotoolbox)' encode.log || stop 'No H.264 VideoToolbox mapping.'
if grep -Ei 'fall(ing)? back|fallback|software encoder|unsupported|not supported|not available|not been used|ignored' encode.log >&2; then
    stop 'Inspect encoder warnings.'
fi
awk '/^encode_seconds=[0-9]+([.][0-9]+)?$/ {split($0,t,"="); ok=t[2]+0>0}
     END{exit !(NR==1 && ok)}' encode.time || stop 'Invalid encode timer.'

mkdir checks
timeline() {
    local mode=$1
    shift
    # Map every stream so an unexpected audio or data track cannot disappear.
    if ! ffmpeg -hide_banner -nostdin -xerror -copyts -hwaccel none -err_detect explode \
        -i "$movie" -map 0 "$@" -f framecrc - 2>"checks/$mode.log" |
        awk -v mode="$mode" -v size="$size" -v fps="$fps" -v total="$total" -v audio="$audio" -f "$rules"; then
        tail -n 12 "checks/$mode.log" >&2
        stop "Inspect checks/$mode.log"
    fi
}
{
    timeline packets -c copy
    awk -v size="$size" -v fps="$fps" -v total="$total" '
         /^Output #/ {exit}
         /Duration: / {
             split($2,t,":"); duration=(3600*t[1]+60*t[2]+t[3])-total/fps
             timed=(duration>=-0.011 && duration<=0.011)
         }
         /Video: h264 .*yuv420p\(tv, bt709(\/bt709\/bt709)?[,)]/ {
             format=index($0,size) && index($0," " fps " fps")
         }
         END{exit !(format && timed)}' checks/packets.log ||
        stop 'Expected timed limited BT.709 H.264. Inspect checks/packets.log.'
    timeline decode -fps_mode:v passthrough -c:v rawvideo -pix_fmt +yuv420p -c:a pcm_s16le
} | tee checks/timeline.log
echo "PASS MP4 packet timing and full software decode ($audio)."
