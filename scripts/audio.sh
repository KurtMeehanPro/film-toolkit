#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run production stages from the application root, check-accepted from the archive.
set -euo pipefail -C
unset CDPATH
export LC_ALL=C
tool=$(cd -P "$(dirname "$0")/.." && pwd)
stop() { echo "Audio stopped. $*" >&2; exit 2; }
source "$tool/scripts/receipts.sh"

prepared=(inputs.tsv prepared.m4a video.packets prepared.packets levels.log prepare.time)
muxed=(prepared.sha256 guide.mp4 mux.time)
accepted=("${prepared[@]}" "${muxed[@]}" mux.sha256 checks/verify.time checks/identity.log
          checks/guide.packets checks/audio.packets checks/{source,guide}.{frames,color}
          checks/{prepared,guide}.{samples,pcm})
accepted_receipt_check() {
    [[ -d checks && ! -L checks ]] || stop 'Missing or linked checks directory.'
    receipt "$1" checks/verified.sha256 "${accepted[@]}"
}
if [[ $# == 1 && $1 == check-accepted ]]; then
    accepted_receipt_check check
    echo 'PASS archived guide and verification evidence.'
    exit 0
fi

usage='Usage: audio.sh preflight|prepare|mux|verify RUN PLAN, or audio.sh check-accepted'
[[ $# == 3 ]] || stop "$usage"
stage=$1 slug=$2 plan=$3
case "$stage" in preflight|prepare|mux|verify) ;; *) stop "$usage" ;; esac
[[ $slug =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || stop 'Invalid run name.'
run=data/output/$slug
for dir in data data/output; do
    [[ ! -L $dir && ( ! -e $dir || -d $dir ) ]] || stop "Unsafe directory $dir"
done
case "$stage" in
    preflight|prepare) free "$run" ;;
    mux|verify)
        [[ -d $run && ! -L $run ]] || stop 'Missing or linked run.'
        (
            cd -P "$run"
            free checks
            if [[ $stage == mux ]]; then free guide.mp4 mux.time mux.sha256; fi
            receipt check prepared.sha256 "${prepared[@]}"
            if [[ $stage == verify ]]; then receipt check mux.sha256 "${muxed[@]}"; fi
        ) ;;
esac

regular "$tool/scripts/audio-plan.sh" "$tool/scripts/audio-media.sh"
source "$tool/scripts/audio-plan.sh"
source "$tool/scripts/audio-media.sh"
command -v ffmpeg >/dev/null || stop 'FFmpeg required.'

# Input paths from the parser remain application-relative throughout processing.
input_file() {
    local file=$1 part prefix=''
    local -a parts
    [[ $file == data/* && $file != *//* && $file != */ && $file != *$'\n'* ]] ||
        stop "Expected a file under data/"
    IFS=/ read -ra parts <<<"$file"
    for part in "${parts[@]}"; do
        [[ $part != . && $part != .. && ! -L $prefix$part ]] || stop "Unsafe input $file"
        prefix+="$part/"
    done
    regular "$file"
}
digest() { shasum -a 256 <"$1" | awk '{print $1}'; }
# The plan parser verifies all hashes, file components and timeline coverage.
# Repeat after each stage so changed inputs cannot receive a new receipt.
check_inputs() {
    audio_read_plan "$plan" || stop 'Invalid audio plan.'
    local current
    current=$(digest "$plan")
    [[ $current == "$plan_sha" ]] || stop 'Plan changed during processing.'
}

# Trust the supplied receipt hash and require exactly one entry for this video.
# Never follow unrelated paths from a checksum file.
approved_video() {
    local base=${RECEIPT_PATH%/*}
    if [[ ${base##*/} == checks ]]; then base=${base%/*}; fi
    [[ $VIDEO_PATH == "$base/"* && $RECEIPT_PATH != "$VIDEO_PATH" ]] ||
        stop 'Video is outside its receipt root.'
    entry=${VIDEO_PATH#"$base/"} expected=$VIDEO_SHA awk '
        substr($0,67)==ENVIRON["entry"] || substr($0,67)=="./" ENVIRON["entry"] {
            found++
            if (substr($0,1,64)!=ENVIRON["expected"] || substr($0,65,2)!~/^ [ *]$/) bad=1
        }
        END {exit (found!=1 || bad)}' "$RECEIPT_PATH" || stop 'Video is not approved by the receipt.'
}
provenance() {
    local i
    printf 'plan\t%s\t%s\nvideo\t%s\t%s\nreceipt\t%s\t%s\n' \
        "$plan" "$plan_sha" "$VIDEO_PATH" "$VIDEO_SHA" "$RECEIPT_PATH" "$RECEIPT_SHA"
    printf 'duration_samples\t%s\nsilence\t%s\npadding\t%s\n' \
        "$DURATION_SAMPLES" "$SILENCE_POLICY" "$PADDING_POLICY"
    for i in "${!TRACK_PATH[@]}"; do
        printf 'track\t%s\t%s\t%s\t%s\t%s\t%s\n' "${TRACK_PATH[i]}" "${TRACK_SHA[i]}" \
            "${TRACK_START[i]}" "${TRACK_LENGTH[i]}" "${TRACK_OFFSET[i]}" "${TRACK_GAIN[i]}"
    done
}
input_file "$plan"
plan_sha=$(digest "$plan")
check_inputs
approved_video
if [[ $stage == mux || $stage == verify ]]; then
    provenance | cmp - "$run/inputs.tsv" || stop 'Inputs or plan changed since preparation.'
fi

prepare() {
    provenance >"$run/inputs.tsv"
    packets "$VIDEO_PATH" v h264 >"$run/video.packets"
    prepare_track
    layout "$run/prepared.m4a" prepared
    packets "$run/prepared.m4a" a alac >"$run/prepared.packets"
    levels "$run/prepared.m4a" >"$run/levels.log"
}
verify() {
    local out=$run/checks
    layout "$run/guide.mp4" guide
    packets "$run/guide.mp4" v h264 >"$out/guide.packets"
    packets "$run/guide.mp4" a alac >"$out/audio.packets"
    cmp "$run/video.packets" "$out/guide.packets" || stop 'Video payload or packet timing changed.'
    cmp "$run/prepared.packets" "$out/audio.packets" || stop 'ALAC packets or timing changed.'
    decode_picture "$VIDEO_PATH" "$out/source"
    decode_picture "$run/guide.mp4" "$out/guide"
    cmp "$out/source.frames" "$out/guide.frames" || stop 'Decoded video or timing changed.'
    cmp "$out/source.color" "$out/guide.color" || stop 'Video color metadata changed.'
    decode_audio "$run/prepared.m4a" "$out/prepared"
    decode_audio "$run/guide.mp4" "$out/guide"
    cmp "$out/prepared.samples" "$out/guide.samples" || stop 'Audio samples or timing changed.'
    cmp "$out/prepared.pcm" "$out/guide.pcm" || stop 'Decoded audio digest mismatch.'
    {
        printf 'video=h264 frames=%s packets_pts_decode_color=identical\n' "$(grep -c '^0,' "$out/guide.frames")"
        printf 'audio=alac stereo_hz=48000 samples=%s pcm_s32le=' "$DURATION_SAMPLES"
        cat "$out/guide.pcm"
        cat "$run/levels.log"
    } >"$out/identity.log"
}
timed() {
    local file=$1 versions
    shift
    versions=$(processing_versions)
    TIMEFORMAT='wall_seconds=%3R'
    {
        time "$@" 2>&3
        printf '%s\n' "$versions" >&2
    } 3>&2 2>"$file"
    cat "$file"
}

case "$stage" in
    preflight|prepare)
        volume=data
        if [[ -d data/output ]]; then volume=data/output; fi
        [[ -w $volume ]] || stop 'Output parent is not writable.'
        # Allow two stereo PCM-size tracks, one video copy and margin for evidence.
        size=$(wc -c <"$VIDEO_PATH")
        minimum=$(( (size + 16*DURATION_SAMPLES)/1024 + 65536 ))
        df -kP "$volume" | awk -v min="$minimum" 'NR==2 {ok=$4>=min} END {exit !ok}' ||
            stop "Need $minimum KiB on the output volume."
        ffmpeg -hide_banner -encoders | awk '$2=="alac" {ok=1} END {exit !ok}' ||
            stop 'Missing FFmpeg ALAC encoder.'
        layout "$VIDEO_PATH" source
        if [[ $stage == preflight ]]; then packets "$VIDEO_PATH" v h264 >/dev/null; fi
        build_mix
        levels
        if [[ $stage == preflight ]]; then
            check_inputs
            echo "PASS preflight. $run is free."
            exit 0
        fi
        [[ -d data/output ]] || mkdir data/output
        mkdir "$run"
        timed "$run/prepare.time" prepare
        check_inputs
        (cd -P "$run"; receipt record prepared.sha256 "${prepared[@]}") ;;
    mux)
        timed "$run/mux.time" mux_track
        check_inputs
        (cd -P "$run"; receipt check prepared.sha256 "${prepared[@]}"; receipt record mux.sha256 "${muxed[@]}") ;;
    verify)
        mkdir "$run/checks"
        timed "$run/checks/verify.time" verify
        check_inputs
        (
            cd -P "$run"
            receipt check prepared.sha256 "${prepared[@]}"
            receipt check mux.sha256 "${muxed[@]}"
            accepted_receipt_check record
            accepted_receipt_check check
            cat checks/identity.log
        ) ;;
esac
echo "PASS $stage in $run"
