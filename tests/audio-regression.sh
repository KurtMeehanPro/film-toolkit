#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Black-box test. Only the test fixture uses libx264. Every audio input is zeros.
set -euo pipefail -C
unset CDPATH
export LC_ALL=C
cd -P "$(dirname "$0")/.."
driver=$PWD/scripts/audio.sh
fail() { echo "FAIL $*" >&2; exit 1; }
[[ -f $driver && ! -L $driver ]] || fail 'Run against the integrated audio toolkit'
for dir in data data/tmp; do
    [[ ! -L $dir ]] || fail "Linked $dir"
    [[ -d $dir ]] || mkdir "$dir"
done
export TMPDIR=$PWD/data/tmp
tmp=$(mktemp -d "$TMPDIR/audio-regression.XXXXXXXX")
cleanup() {
    [[ $tmp == "$TMPDIR"/audio-regression.???????? && -d $tmp && ! -L $tmp ]] || return 1
    cd -P "$TMPDIR"
    rm -r "$tmp"
}
trap cleanup EXIT
cd -P "$tmp"
mkdir -p 'data/input files/checks' data/output
source_dir='data/input files'
picture=$source_dir/picture.mp4
approval=$source_dir/checks/verified.sha256
wav=$source_dir/'mono silence.wav'
alac=$source_dir/'stereo silence.m4a'
plan='data/guide plan.tsv'
run=data/output/sample
audio() { /bin/bash "$driver" "$@"; }
ff() { ffmpeg -nostdin -hide_banner -nostats -xerror -v error -n "$@"; }
digest() { shasum -a 256 <"$1" | awk '{print $1}'; }
rejected=0
reject() {
    local expected=$1
    shift
    if "$@" >|negative.log 2>&1; then fail "Unexpected acceptance: $*"; fi
    grep -Fq "$expected" negative.log || { cat negative.log >&2; fail "Expected $expected"; }
    rejected=$((rejected+1))
}
# Restore even the original inode after each test, including linked copies.
tamper() {
    local item=$1 mode=$2
    shift 2
    mv "$item" "$item.saved"
    if [[ $mode == link ]]; then
        ln -s "${item##*/}.saved" "$item"
    else
        cp "$item.saved" "$item"
        printf 'changed\n' >>"$item"
    fi
    reject "$@"
    rm "$item"
    mv "$item.saved" "$item"
}

# Seven reordered video frames at 24 fps = 14,000 samples per channel.
# Use a 24,000 Hz video time base and leave a short final ALAC packet.
ff -f lavfi -i testsrc2=size=64x48:rate=24 -frames:v 7 -an \
    -vf setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709 \
    -c:v libx264 -threads:v 1 -bf 2 -pix_fmt yuv420p \
    -x264-params b-adapt=0:scenecut=0:colorprim=bt709:transfer=bt709:colormatrix=bt709 \
    -video_track_timescale 24000 -movie_timescale 48000 "$picture"
ff -f s16le -ar 32000 -ac 1 -i /dev/zero -t 0.5 -c:a pcm_s16le "$wav"
ff -f s16le -ar 48000 -ac 2 -i /dev/zero -t 0.5 -c:a alac -movie_timescale 48000 "$alac"
printf '%s  picture.mp4\n' "$(digest "$picture")" >"$approval"
clip() {
    printf 'track\t%s\t%s\t%s\t%s\t%s\t%s' "$1" "$(digest "$1")" "$2" "$3" "$4" "$5"
}
write_plan() {
    local file=$1 receipt=$2 silence=$3 padding=$4 duration=$5
    shift 5
    {
        printf 'version\t1\nvideo\t%s\t%s\nreceipt\t%s\t%s\n' \
            "$file" "$(digest "$file")" "$receipt" "$(digest "$receipt")"
        printf 'silence\t%s\npadding\t%s\nduration_samples\t%s\n' "$silence" "$padding" "$duration"
        printf '%s\n' "$@"
    } >|"$plan"
}
# Reversed order, 1,222 samples of overlap, and a WAV cut ending exactly
# at the resampled boundary (24,000 samples instead of the native 16,000).
late=$(clip "$alac" 11001 8001 5999 +1.5)
early=$(clip "$wav" 16779 7221 0 -6.75)
standard() { write_plan "$picture" "$approval" allow reject 14000 "$late" "$early"; }
standard
shasum -a 256 "$picture" "$approval" "$wav" "$alac" "$plan" >original.sha256
audio preflight sample "$plan"
[[ ! -e $run && ! -L $run ]] || fail 'Preflight reserved the run'

# Negative media cases have valid file hashes. Each must reach its own guard.
bad_plan() {
    local reason=$1
    shift
    write_plan "$@"
    reject "$reason" audio preflight sample "$plan"
    [[ ! -e $run && ! -L $run ]] || fail 'Rejected plan reserved the run'
}
bad_plan 'Silent mix rejected' "$picture" "$approval" reject reject 14000 "$late" "$early"
reject 'Silent mix rejected' audio prepare sample "$plan"
bad_plan 'Uncovered timeline at sample 5998' "$picture" "$approval" allow reject 14000 \
    "$late" "$(clip "$wav" 100 5998 0 0)"
bad_plan 'extends past its decoded source' "$picture" "$approval" allow reject 14000 \
    "$late" "$(clip "$wav" 16780 7221 0 0)"
bad_plan 'Invalid h264 timeline' "$picture" "$approval" allow allow 14001 "$late" "$early"
ff -copyts -itsoffset 0.125 -i "$picture" -map 0:v -c copy -avoid_negative_ts disabled \
    -movie_timescale 48000 "$source_dir/shifted.mp4"
ff -i "$picture" -i "$alac" -map 0:v -map 1:a -c copy "$source_dir/with-audio.mp4"
for name in shifted with-audio; do
    file=$source_dir/$name.mp4
    printf '%s  %s.mp4\n' "$(digest "$file")" "$name" >"$file.sha256"
    if [[ $name == shifted ]]; then reason='Invalid h264 timeline'; else reason='Unexpected source stream layout'; fi
    bad_plan "$reason" "$file" "$file.sha256" allow reject 14000 "$late" "$early"
done
printf '%s  picture.mp4\n' "$(digest "$wav")" >"$source_dir/wrong.sha256"
cat "$approval" "$approval" >"$source_dir/duplicate.sha256"
for name in wrong duplicate; do
    bad_plan 'not approved by the receipt' "$picture" "$source_dir/$name.sha256" allow reject 14000 "$late" "$early"
done
echo 'PASS silence rejection, sample bounds, coverage, video layout, timing and approval'

# Explicit padding covers leading, internal and trailing gaps.
write_plan "$picture" "$approval" allow allow 14000 \
    "$(clip "$wav" 0 5997 1 0)" "$(clip "$alac" 0 8000 5999 0)"
audio preflight padded "$plan"
audio prepare padded "$plan"
standard
reject 'Invalid run name' audio prepare ../unsafe "$plan"
tamper "$wav" link 'Invalid audio plan' audio preflight sample "$plan"
tamper "$source_dir" link 'Invalid audio plan' audio preflight sample "$plan"
tamper data/output link 'Unsafe directory' audio prepare sample "$plan"
mkdir "$run"
printf 'reserved\n' >"$run/marker"
reject 'Occupied' audio preflight sample "$plan"
reject 'Occupied' audio prepare sample "$plan"
grep -Fxq reserved "$run/marker"
mv "$run" occupied
ln -s missing "$run"
reject 'Occupied' audio prepare sample "$plan"
unlink "$run"

audio prepare sample "$plan"
reject 'Occupied' audio prepare sample "$plan"
tamper "$run" link 'Missing or linked run' audio mux sample "$plan"
tamper "$run/prepared.m4a" edit 'Mismatch in prepared.sha256' audio mux sample "$plan"
tamper "$run/prepared.sha256" edit 'Mismatch in prepared.sha256' audio mux sample "$plan"
tamper "$wav" edit 'Invalid audio plan' audio mux sample "$plan"
tamper "$approval" edit 'Invalid audio plan' audio mux sample "$plan"
write_plan "$picture" "$approval" allow reject 14000 "$early" "$late"
reject 'Inputs or plan changed' audio mux sample "$plan"
standard
ln -s missing "$run/guide.mp4"
reject 'Occupied guide.mp4' audio mux sample "$plan"
unlink "$run/guide.mp4"
audio mux sample "$plan"
reject 'Occupied' audio mux sample "$plan"
tamper "$picture" edit 'Invalid audio plan' audio verify sample "$plan"
tamper "$run/guide.mp4" edit 'Mismatch in mux.sha256' audio verify sample "$plan"
tamper "$run/mux.sha256" edit 'Mismatch in mux.sha256' audio verify sample "$plan"
[[ ! -e $run/checks ]] || fail 'Invalid run gained verification evidence'

# Challenge verification itself, past the file digest guard. Strip the
# encoder's supplemental data from a disposable copy and update only that
# copy's mux receipt. The decoded pictures match but the H.264 bytes differ.
altered=data/output/altered
cp -R "$run" "$altered"
mv "$altered/guide.mp4" before.mp4
ff -copyts -i before.mp4 -map 0 -c copy -bsf:v filter_units=remove_types=6 \
    -copytb 1 -avoid_negative_ts disabled -movie_timescale 48000 "$altered/guide.mp4"
sed "s/^$(digest before.mp4) /$(digest "$altered/guide.mp4") /" "$run/mux.sha256" >|"$altered/mux.sha256"
reject 'Video payload or packet timing changed' audio verify altered "$plan"
[[ ! -e $altered/checks/verified.sha256 ]] || fail 'Accepted changed H.264 stream'

audio verify sample "$plan"
reject 'Occupied checks' audio verify sample "$plan"
shasum -a 256 -c --quiet original.sha256
echo "PASS input, symlink, occupied output and inter-stage guards ($rejected rejections)"

# Independently compare the H.264 byte stream, packet order, decoded frames
# and color tags. Use framecrc instead of the driver's framehash reports.
picture_check() {
    local file=$1 label=$2
    ff -copyts -i "$file" -map 0:v:0 -c copy -f data "$label.h264"
    ff -copyts -i "$file" -map 0:v:0 -c copy -f framecrc "$label.packets"
    ff -v info -copyts -hwaccel none -i "$file" -map 0:v:0 -vf showinfo=checksum=0 \
        -c:v rawvideo -fps_mode passthrough -enc_time_base:v demux -f framecrc "$label.frames" \
        2>"$label.info"
    [[ $(grep -c 'color_range:tv color_space:bt709 color_primaries:bt709 color_trc:bt709' "$label.info") == 7 ]]
}
picture_check "$picture" original
picture_check "$run/guide.mp4" guide
picture_check "$altered/guide.mp4" changed
cmp original.frames changed.frames
if cmp -s original.h264 changed.h264; then fail 'Missing packet mutation'; fi
for ext in h264 packets frames; do cmp "original.$ext" "guide.$ext"; done
grep -Fxq '#codec_id 0: h264' guide.packets
grep -Fxq '#tb 0: 1/24000' guide.packets
awk -F, '/^0,/ {
    if ($4!=1000 || (n && $2!=last+1000)) exit 1
    if (n && $3<prev) reordered=1
    seen[$3+0]++; n++; last=$2; prev=$3
} END {
    if (n!=7 || !reordered) exit 1
    for (i=0;i<7;i++) if (seen[1000*i]!=1) exit 1
}' guide.packets || fail 'Expected seven reordered packets at 24 fps'
awk -F, '/^0,/ {if ($3!=1000*n || $4!=1000) exit 1; n++}
         END {if (n!=7) exit 1}' guide.frames || fail 'Decoded picture timeline'
echo "PASS seven H.264 packets, DTS/PTS, decoded frames and BT.709. Payload $(digest guide.h264)"

# Compare against the known bytes themselves, independent of the stage logs.
# With silence, gain and the audible placement of a cut cannot be distinguished.
dd if=/dev/zero bs=8 count=14000 >expected.pcm 2>dd.log
expected=$(digest expected.pcm)
audio_check() {
    local file=$1 label=$2
    ff -copyts -i "$file" -map 0:a:0 -c copy -f framecrc "$label.alac"
    grep -Fxq '#codec_id 0: alac' "$label.alac"
    grep -Fxq '#tb 0: 1/48000' "$label.alac"
    grep -Fxq '#sample_rate 0: 48000' "$label.alac"
    grep -Fxq '#channel_layout_name 0: stereo' "$label.alac"
    awk -F, '/^0,/ {if ($2!=n || $3!=n || $4<=0) exit 1; n+=$4}
             END {if (n!=14000) exit 1}' "$label.alac" || fail 'ALAC sample timeline'
    ff -i "$file" -map 0:a:0 -c:a pcm_s32le -f s32le "$label.pcm"
    cmp expected.pcm "$label.pcm"
    [[ $(digest "$label.pcm") == "$expected" ]] || fail 'Decoded PCM digest'
}
audio_check data/output/padded/prepared.m4a padded
audio_check "$run/prepared.m4a" prepared
audio_check "$run/guide.mp4" guide
cmp prepared.alac guide.alac
for name in prepared guide; do grep -Fxq "SHA256=$expected" "$run/checks/$name.pcm"; done
grep -Fxq "audio=alac stereo_hz=48000 samples=14000 pcm_s32le=SHA256=$expected" "$run/checks/identity.log"
grep -Fxq 'samples=14000 peak_dbfs=-inf' "$run/levels.log"
grep -Fxq "$late" "$run/inputs.tsv"
grep -Fxq "$early" "$run/inputs.tsv"
echo "PASS exact 14,000 samples, 48 kHz stereo, copied ALAC packets, PCM SHA-256 $expected"

# The archived run must work without the application, plan or source tree.
mv "$run" 'relocated guide'
mv data unavailable
cd -P 'relocated guide'
audio check-accepted
shasum -a 256 -c --quiet checks/verified.sha256
tamper guide.mp4 link 'Missing, linked or empty' audio check-accepted
tamper checks link 'Missing or linked checks' audio check-accepted
tamper checks/verified.sha256 link 'Missing, linked or empty' audio check-accepted
for item in prepared.m4a guide.mp4 inputs.tsv checks/identity.log checks/guide.pcm checks/verified.sha256; do
    tamper "$item" edit 'Mismatch in checks/verified.sha256' audio check-accepted
done
audio check-accepted
echo "PASS portable acceptance and tamper checks. $rejected total rejected cases."
