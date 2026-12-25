#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Metadata fixtures only. No actual media inputs, decoders or encoders.
set -euo pipefail -C
unset CDPATH
export LC_ALL=C
cd -P "$(dirname "$0")/.."
source scripts/audio-plan.sh
fail() { echo "FAIL $*" >&2; exit 1; }
for dir in data data/tmp; do
    [[ ! -L $dir ]] || fail "Linked $dir"
    [[ -d $dir ]] || mkdir "$dir"
done
export TMPDIR="$PWD/data/tmp"
tmp=$(mktemp -d "$TMPDIR/audio-plan.XXXXXXXX")
cleanup() {
    [[ $tmp == "$TMPDIR"/audio-plan.???????? && ! -L $tmp && -d $tmp ]] || return 1
    cd -P "$TMPDIR"
    rm -r "$tmp"
}
trap cleanup EXIT
cd -P "$tmp"
mkdir -p 'data/output/silent take/checks' 'data/source files' data/plans
plan='data/plans/sample plan.tsv'
picture='data/output/silent take/picture.mp4'
proof='data/output/silent take/checks/verified.sha256'
first='data/source files/café [1] *.wav'
second='data/source files/literal $(printf name).m4a'
digest() { shasum -a 256 < "$1" | cut -d ' ' -f 1; }
printf 'picture metadata\n' >"$picture"
vhash=$(digest "$picture")
printf '%s  picture.mp4\n' "$vhash" >"$proof"
rhash=$(digest "$proof")
printf 'first metadata\n' >"$first"
printf 'second metadata\n' >"$second"
ahash=$(digest "$first")
bhash=$(digest "$second")

# Arguments are literal TSV fields, never interpreted as format strings.
row() { local IFS=$'\t'; printf '%s' "$*"; }
write_plan() { printf '%s\n' "$@" >|"$plan"; }
version=$(row version 1)
video_row=$(row video "$picture" "$vhash")
receipt_row=$(row receipt "$proof" "$rhash")
duration_row=$(row duration_samples 48000)
silence_row=$(row silence allow)
padding_row=$(row padding reject)
header=("$version" "$video_row" "$receipt_row" "$duration_row" "$silence_row" "$padding_row")
clip() { row track "$first" "$ahash" "$@"; }
full=$(clip 0 48000 0 0)
valid=("${header[@]}" "$full")
rejections=0
reject() {
    if audio_read_plan "$@" 2>|errors; then fail "Accepted invalid case $((rejections+1))"; fi
    [[ -z $VIDEO_PATH && -z $VIDEO_SHA && -z $RECEIPT_PATH && -z $RECEIPT_SHA &&
       -z $DURATION_SAMPLES && -z $SILENCE_POLICY && -z $PADDING_POLICY &&
       ${#TRACK_PATH[@]} == 0 && ${#TRACK_SHA[@]} == 0 && ${#TRACK_START[@]} == 0 &&
       ${#TRACK_LENGTH[@]} == 0 && ${#TRACK_OFFSET[@]} == 0 && ${#TRACK_GAIN[@]} == 0 ]] ||
        fail 'Stale outputs after rejection'
    rejections=$((rejections+1))
}
invalid() { write_plan "$@"; reject "$plan"; }
bad_track() { invalid "${header[@]}" "$@"; }

# Reverse timeline order with overlap, a reused asset and the gain endpoints.
t1=$(row track "$second" "$bhash" 24000 12000 36000 +24.0)
t2=$(clip 0 12001 24000 -96)
t3=$(row track "$second" "$bhash" 0 12000 12000 -3.25)
t4=$(clip 12000 12000 0 0)
write_plan "$t1" "$t2" "${header[@]}" "$t3" "$t4"
audio_read_plan "$plan"
[[ $VIDEO_PATH == "$picture" && $VIDEO_SHA == "$vhash" &&
   $RECEIPT_PATH == "$proof" && $RECEIPT_SHA == "$rhash" &&
   $DURATION_SAMPLES == 48000 && $SILENCE_POLICY == allow && $PADDING_POLICY == reject &&
   ${#TRACK_PATH[@]} == 4 && ${TRACK_PATH[0]} == "$second" && ${TRACK_PATH[1]} == "$first" &&
   ${TRACK_PATH[2]} == "$second" && ${TRACK_PATH[3]} == "$first" &&
   ${TRACK_SHA[*]} == "$bhash $ahash $bhash $ahash" && ${TRACK_START[*]} == '24000 0 0 12000' &&
   ${TRACK_LENGTH[*]} == '12000 12001 12000 12000' && ${TRACK_OFFSET[*]} == '36000 24000 12000 0' &&
   ${TRACK_GAIN[*]} == '+24.0 -96 -3.25 0' ]] || fail 'Incorrect plan fields or order'
bad_track "$full" "$full"
# A final LF is optional. One-sample excerpt with explicit silence padding.
upper=$(printf '%s' "$ahash" | tr 'a-f' 'A-F')
write_plan "${header[@]:0:4}" "$(row padding allow)" "$(row silence reject)"
printf '%s' "$(row track "$first" "$upper" 9007199254740990 1 47999 +0.5)" >>"$plan"
audio_read_plan "$plan"
[[ $SILENCE_POLICY == reject && $PADDING_POLICY == allow && ${#TRACK_PATH[@]} == 1 &&
   ${TRACK_SHA[0]} == "$ahash" && ${TRACK_OFFSET[0]} == 47999 ]] || fail 'Padded plan'
echo 'PASS literal UTF-8 paths, exact fields, unsorted coverage, overlap, padding and reuse'

shopt -s nocasematch
audio_read_plan "$plan"
shopt -q nocasematch || fail 'Changed caller options on success'
invalid "$(row VERSION 1)" "${valid[@]:1}"
invalid "${header[@]:0:4}" "$(row silence Allow)" "$padding_row" "$full"
shopt -q nocasematch || fail 'Changed caller options on failure'
shopt -u nocasematch
reject
reject "$plan" "$plan"
invalid "${valid[@]}" ''
for ((n=0; n<${#valid[@]}; n++)); do
    invalid "${valid[@]:0:n}" "${valid[@]:n+1}"
    invalid "${valid[@]}" "${valid[n]}"
    invalid "${valid[@]:0:n}" "${valid[n]}"$'\textra' "${valid[@]:n+1}"
done
for bad in '' ' ' '#comment' 'unknown' 'VERSION' $'unknown\t1' $'version 1' $'version\t2' \
           $'version\t\t1' $'\tversion\t1' $'version\t1\t' $'version\t1\r' $'version\t1 '; do
    invalid "$bad" "${valid[@]:1}"
done
for bad in 'Allow' 'reject ' 'loop' 'yes' ''; do
    invalid "${header[@]:0:4}" "$(row silence "$bad")" "$padding_row" "$full"
    invalid "${header[@]:0:5}" "$(row padding "$bad")" "$full"
done
for prefix in 'ver\000sion' 'ver\001sion' 'ver\377sion' 'ver\364\220\200\200sion'; do
    printf '%b\t1\n' "$prefix" >|"$plan"
    printf '%s\n' "${valid[@]:1}" >>"$plan"
    reject "$plan"
    grep -Eq 'Invalid audio plan text|control character' errors || fail 'Encoding went unchecked'
done
: >|"$plan"
reject "$plan"
printf '%65537s' 'x' >|"$plan"
reject "$plan"
echo 'PASS record counts, exact TSV fields, encoding and policy checks'

bad_track "$t1" "$t2" "$t3" "$t4" "$full"
bad_track "$(clip 0 47999 0 0)"
bad_track "$(clip 0 47999 1 0)"
bad_track "$(clip 0 24000 0 0)" "$(clip 24001 23999 24001 0)"
bad_track "$(clip 0 48000 1 0)"
bad_track "$(clip 0 0 0 0)"
bad_track "$(row track "$first" "$ahash" 0 '' 48000 0 0)"
bad_track "$(clip 9007199254740991 48000 0 0)"
bad_track "$(clip 0 48000 9007199254740991 0)"
invalid "${header[@]:0:3}" "$(row duration_samples 0)" "${valid[@]:4}"
for bad in -1 +1 01 08 1.0 1e3 '1+1' 'x[0]' '$(printf 1)' 9007199254740992 18446744073709551617; do
    invalid "${header[@]:0:3}" "$(row duration_samples "$bad")" "${valid[@]:4}"
    bad_track "$(clip "$bad" 48000 0 0)"
    bad_track "$(clip 0 "$bad" 0 0)"
    bad_track "$(clip 0 48000 "$bad" 0)"
done
for bad in -96.01 +24.00000000000000001 100 -200 Inf NaN 1e2 - + 1. '0,5' '1;2' '$(printf 0)'; do
    bad_track "$(clip 0 48000 0 "$bad")"
done
echo 'PASS sample arithmetic, finite gain, overflow, gaps, track limits and duplicates'

# Paths that resolve to matching bytes must still fail on links or traversal.
write_plan "${valid[@]}"
ln -s 'sample plan.tsv' data/plans/link
ln -s plans data/alias
ln -s 'source files' data/sources
ln -s 'output/silent take/picture.mp4' data/picture
ln -s 'output/silent take/checks/verified.sha256' data/proof
ln -s 'source files/café [1] *.wav' data/linked
ln "$first" data/same
cp "$first" outside
: >data/empty
reject data/plans/link
reject 'data/alias/sample plan.tsv'
reject "$PWD/$plan"
reject data/plans
reject data/missing
reject data/empty
for bad in "$PWD/$first" 'outside' 'data/../outside' "data/./${first#data/}" "data//${first#data/}" \
           "data/sources/${first##*/}" data/linked data/empty data/missing data/plans; do
    bad_track "$(row track "$bad" "$ahash" 0 48000 0 0)"
done
bad_track "$full" "$(row track data/same "$ahash" 0 48000 0 -6)"
invalid "$version" "$(row video data/picture "$vhash")" "${valid[@]:2}"
invalid "$version" "$video_row" "$(row receipt data/proof "$rhash")" "${valid[@]:3}"
invalid "$version" "$video_row" "$(row receipt "$picture" "$vhash")" "${valid[@]:3}"
bad_track "$(row track "$proof" "$rhash" 0 48000 0 0)"
for bad in "${ahash:1}" "${ahash}0" "x${ahash:1}" "$bhash"; do
    bad_track "$(row track "$first" "$bad" 0 48000 0 0)"
done
invalid "$version" "$(row video "$picture" "$rhash")" "${valid[@]:2}"
invalid "$version" "$video_row" "$(row receipt "$proof" "$vhash")" "${valid[@]:3}"
write_plan "${valid[@]}"
audio_read_plan "$plan"
mv data real-data
ln -s real-data data
reject "$plan"
unlink data
mv real-data data
printf 'altered\n' >>"$first"
reject "$plan"
echo "PASS safe paths, SHA-256 and failure reset. Rejected $rejections invalid plans."
