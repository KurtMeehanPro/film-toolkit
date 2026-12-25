#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
set -euo pipefail -C
unset CDPATH
export LC_ALL=C
root=$PWD
tool=$(cd -P "$(dirname "$0")/.." && pwd)
stop() { echo "Stopped. $*" >&2; exit 2; }
source "$tool/scripts/receipts.sh"
[[ $# == 11 ]] || stop 'Expected stage, run, movie, width, height, fps, frames, samples, instances, stills, audio.'
stage=$1 slug=$2 movie=$3 width=$4 height=$5 fps=$6 total=$7 samples=$8 instances=$9 captures=${10} audio=${11}
bounded() { [[ $1 =~ ^[1-9][0-9]{0,5}$ && $1 -le $2 ]]; }
[[ $slug =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$ &&
   $movie =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}[.]mp4$ ]] || stop 'Invalid output name'
bounded "$width" 8192 && bounded "$height" 8192 && ((width%2==0 && height%2==0)) &&
    bounded "$fps" 240 && bounded "$total" 999999 && [[ $samples =~ ^[124]$ ]] || stop 'Invalid format'
[[ $instances =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || stop 'Invalid instance counts'
[[ $captures =~ ^(0|[1-9][0-9]{0,5})(,[1-9][0-9]{0,5})*$ ]] || stop 'Invalid stills'
IFS=, read -ra numbers <<<"$captures"
stills=()
last=-1
for n in "${numbers[@]}"; do
    ((n>last && n<total)) || stop 'Invalid still sequence'
    stills+=("$(printf 'frame-%03d.png' "$n")")
    last=$n
done
case "$audio" in
    silent) tracks=(-map 0:v:0 -an) ;;
    copy-alac)
        ((48000*total%fps==0)) || stop 'Non-integral audio sample count'
        tracks=(-i audio.m4a -map 0:v:0 -map 1:a:0 -c:a copy) ;;
    *) stop 'Unknown audio policy' ;;
esac
run=data/output/$slug
size=${width}x${height}
bytes=$((width*height*3/2*total))
settings="$movie $size $fps $total $samples $instances $captures $audio"
raw=(frames.nv12 "${stills[@]}" render.log render.time render.summary products.sha256 settings.txt)
encoded=("$movie" render.sha256 encode.log encode.time)
case "$stage" in
    check-render|check-accepted)
        # The current directory can be a relocated archive with no build tree.
        regular settings.txt
        printf '%s\n' "$settings" | cmp - settings.txt
        if [[ $stage == check-render ]]; then render_receipt check; else accepted_receipt check; fi
        echo "PASS $stage"
        exit 0 ;;
    preflight|render|encode|verify) ;;
    *) stop 'Unknown stage' ;;
esac
proof() {
    awk -v size="$size" -v fps="$fps" -v total="$total" -v samples="$samples" \
        -v instances="$instances" -v stills="${#stills[@]}" -v bytes="$bytes" \
        -f "$tool/scripts/proof.awk" render.log
}
space() {
    df -kP "$1" | awk -v minimum="$2" 'NR==2 && $4>=minimum {ok=1} END{exit !ok}' ||
        stop "Need $2 KiB free on the output volume."
}
features() {
    local option=$1
    shift
    ffmpeg -hide_banner "$option" | awk -v names="$*" '
        {seen[$2]=1}
        END{n=split(names,a," "); for(i=1;i<=n;i++) if(!seen[a[i]]){print "Missing FFmpeg",a[i];bad=1}
            exit bad}' || stop 'Check FFmpeg features.'
}
volume=.
for part in data data/output; do
    [[ ! -L $part && ( ! -e $part || -d $part ) ]] || stop "Unsafe directory $part"
    [[ ! -d $part ]] || volume=$part
done
case "$stage" in
    preflight|render)
        free "$run"
        [[ -w $volume ]] || stop 'Output parent not writable.'
        space "$volume" "$(( (bytes*2+width*height*4*${#stills[@]})/1024 + 393216 ))" ;;
    encode|verify)
        [[ ! -L $run && -d $run ]] || stop "No valid $run"
        cd -P "$run"
        regular "${raw[@]}" render.sha256
        if [[ $stage == encode ]]; then
            free "$movie" encode.log encode.time checks encoded.sha256
            space . "$((bytes/1024+196608))"
            if [[ $audio == copy-alac ]]; then regular audio.m4a; fi
        else
            regular "$movie" encode.log encode.time encoded.sha256
            free checks
        fi
        cd -P "$root" ;;
esac
[[ ! -L build && -x build/film ]] || stop 'Run bash scripts/build.sh first.'
regular build/film build/products.sha256 "$tool/shaders/color.metal"
shasum -a 256 -c --quiet build/products.sha256
features -encoders h264_videotoolbox rawvideo
features -decoders h264 png rawvideo
features -muxers mp4 framecrc
if [[ $audio == copy-alac ]]; then features -decoders alac; fi

if [[ $stage == preflight || $stage == render ]]; then
    build/film check "$slug" "$tool/shaders/color.metal" "$settings"
    if [[ $stage == preflight ]]; then
        echo "PASS host preflight. $run is free. No device or encoder session opened."
        exit 0
    fi
    for part in data data/output; do
        [[ ! -L $part ]] || stop "Linked directory $part"
        [[ -d $part ]] || mkdir "$part"
    done
    mkdir "$run"
    cat build/products.sha256 >"$run/products.sha256"
    printf '%s\n' "$settings" >"$run/settings.txt"
    TIMEFORMAT='render_seconds=%3R'
    if { time build/film render "$slug" "$tool/shaders/color.metal" "$settings" >"$run/render.log" 2>&1; } 2>"$run/render.time"; then
        cat "$run/render.time"
    else
        rc=$?
        tail -n 12 "$run/render.log" >&2 || true
        echo 'Metal render failed. No retry or fallback.' >&2
        exit "$rc"
    fi
    cd -P "$run"
    free render.summary
    proof | tee render.summary
    regular "${raw[@]}"
    [[ $(stat -f %z frames.nv12) == "$bytes" ]] || stop 'Unexpected NV12 size.'
    for png in "${stills[@]}"; do
        ffmpeg -nostdin -v error -xerror -hwaccel none -i "$png" -map 0 -c:v rawvideo -f framecrc - |
            awk -v size="$size" '$0=="#dimensions 0: " size {ok=1} /^0,/{frames++} END{exit !(ok && frames==1)}' ||
            stop "Check $png"
    done
    render_receipt record
    echo "PASS validated GPU frames and stills in $run"
    exit 0
fi

cd -P "$run"
cmp products.sha256 "$root/build/products.sha256"
printf '%s\n' "$settings" | cmp - settings.txt
render_receipt check
proof | cmp - render.summary
[[ $(stat -f %z frames.nv12) == "$bytes" ]] || stop 'Unexpected NV12 size.'
if [[ $stage == encode ]]; then
    TIMEFORMAT='encode_seconds=%3R'
    if { time ffmpeg -hide_banner -nostdin -n -xerror -noauto_conversion_filters \
        -f rawvideo -pixel_format nv12 -video_size "$size" -framerate "$fps" \
        -color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
        -chroma_sample_location center -i frames.nv12 "${tracks[@]}" -sn -dn \
        -map_metadata -1 -map_chapters -1 -fps_mode:v passthrough \
        -c:v h264_videotoolbox -allow_sw 0 -require_sw 0 -realtime 0 -profile:v high \
        -q:v 90 -g "$((2*fps))" -pix_fmt +nv12 -color_range tv -colorspace bt709 \
        -color_primaries bt709 -color_trc bt709 -chroma_sample_location center \
        -movflags +faststart "$movie" >encode.log 2>&1; } 2>encode.time; then
        cat encode.time
    else
        rc=$?
        tail -n 12 encode.log >&2 || true
        echo 'VideoToolbox failed. No retry or software fallback.' >&2
        exit "$rc"
    fi
    encoded_receipt record
    echo 'Encoded once. Run verify separately.'
    exit 0
fi

encoded_receipt check
/bin/bash "$tool/scripts/verify.sh" "$movie" "$size" "$fps" "$total" "$audio"
accepted_receipt record
accepted_receipt check
cat render.time render.summary encode.time
stat -f 'bytes=%z' "$movie"
echo "Verified $run/$movie. Visual review pending."
