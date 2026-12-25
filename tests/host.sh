#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# All fixtures are synthetic text. Never invoke a device, codec or project renderer.
set -euo pipefail -C
unset CDPATH
export LC_ALL=C
cd -P "$(dirname "$0")/.."
tool=$PWD
for file in scripts/*.sh tests/*.sh; do /bin/bash -n "$file"; done
stop() { echo "$*" >&2; exit 1; }
for dir in data data/tmp; do
    [[ ! -L $dir ]] || stop "Linked $dir"
    [[ -d $dir ]] || mkdir "$dir"
done
export TMPDIR="$PWD/data/tmp"
tmp=$(mktemp -d "$TMPDIR/host.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
/bin/bash scripts/build.sh
source scripts/receipts.sh
cd "$tmp"
reject() {
    if "$@" > /dev/null 2>&1; then stop "Unexpected acceptance $*"; fi
}
film() { /bin/bash "$tool/scripts/film.sh" "$@"; }
args=(sample-02 sample.mp4 48 32 25 5 2 2 0,4 silent)
for name in ../x . /abs x/y 'x y' -x; do
    reject film preflight "$name" "${args[@]:1}"
done
reject film preflight sample-02 ../x.mp4 "${args[@]:2}"
reject film preflight "${args[@]:0:2}" 33 "${args[@]:3}"
reject film preflight "${args[@]:0:8}" 0,5 silent
reject film preflight "${args[@]:0:9}" unknown
[[ ! -e data ]]
echo 'PASS rejected invalid paths and format policies'
proof() {
    awk -v size=48x32 -v fps=25 -v total=5 -v samples=2 -v instances=2 -v stills=2 \
        -v bytes=11520 -f "$tool/scripts/proof.awk"
}
awk 'BEGIN{
    print "device=Synthetic Device registry=1 unified=1"
    print "size=48x32 fps=25 frames=5 samples=2"
    print "indices=3"
    for(i=0;i<5;i++)
        printf "frame=%d completed=1 draws=1 instances=2 start=%d.000000000 end=%d.001000000 gpu_ms=1.000000\n",i,i+1,i+1
    print "PASS frames=5 nv12_bytes=11520 stills=2 wall_ms=4200.000000"
}' >synthetic
proof <synthetic
sed 's/draws=1/draws=2/' synthetic | reject proof
timeline() {
    awk -v size=48x32 -v fps=25 -v total=5 -v mode="$1" -v audio="$2" -f "$tool/scripts/timeline.awk"
}
for mode in packets decode; do
    v=h264 a=alac
    if [[ $mode == decode ]]; then v=rawvideo a=pcm_s16le; fi
    {
        echo '#tb 0: 1/25'
        echo '#media_type 0: video'
        echo "#codec_id 0: $v"
        echo '#dimensions 0: 48x32'
        for i in 0 1 2 3 4; do echo "0, $i, $i, 1, 2304, 0x$i"; done
    } >"$mode.video"
    {
        echo '#tb 1: 1/48000'
        echo '#media_type 1: audio'
        echo "#codec_id 1: $a"
        cat "$mode.video"
        echo '1, 0, 0, 4800, 100, 0x1'
        echo '1, 4800, 4800, 4800, 100, 0x2'
    } >"$mode.both"
    timeline "$mode" silent <"$mode.video"
    timeline "$mode" copy-alac <"$mode.both"
    reject timeline "$mode" silent <"$mode.both"
    reject timeline "$mode" copy-alac <"$mode.video"
    sed '$d' "$mode.both" | reject timeline "$mode" copy-alac
    sed '$s/4800/4799/' "$mode.both" | reject timeline "$mode" copy-alac
done

# No actual media. Keep exactly the same receipt functions as the production stages.
mkdir -p first/checks
cd first
movie=sample.mp4
stills=(frame-000.png frame-004.png)
raw=(frames.nv12 "${stills[@]}" render.log render.time render.summary products.sha256 settings.txt)
encoded=("$movie" render.sha256 encode.log encode.time)
for name in "${raw[@]}" "$movie" encode.log encode.time checks/{packets,decode,timeline}.log; do
    echo 'fixture' >"$name"
done
echo 'sample.mp4 48x32 25 5 2 2 0,4 silent' >|settings.txt
render_receipt record
encoded_receipt record
accepted_receipt record
cd ..
mv first "relocated sample"
cd "relocated sample"
film check-render "${args[@]}"
film check-accepted "${args[@]}"
shasum -a 256 -c --quiet render.sha256
rm frames.nv12
film check-accepted "${args[@]}"
shasum -a 256 -c --quiet checks/verified.sha256
if film check-render "${args[@]}" 2>missing; then stop 'Accepted missing raw'; fi
grep -Fq 'Missing, linked or empty frames.nv12' missing
[[ ! -e frames.nv12 ]]
mv "$movie" original
ln -s original "$movie"
reject film check-accepted "${args[@]}"
unlink "$movie"
mv original "$movie"
echo damaged >>"$movie"
reject film check-accepted "${args[@]}"
echo 'PASS relocated receipts, raw deletion, missing report, symlink and corruption checks'
