#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Source from the application root. Leave the caller's shell settings intact.

_audio_plan_file() {
    local rest=$1 parent=
    [[ $rest == data/* && $rest != *[[:cntrl:]]* && $rest != *\\* &&
       /$rest/ != *//* && /$rest/ != */./* && /$rest/ != */../* ]] || return 1
    # Walk from the root so no intermediate link is followed.
    while [[ $rest == */* ]]; do
        parent=$parent${rest%%/*}
        [[ ! -L $parent && -d $parent ]] || return 1
        parent=$parent/
        rest=${rest#*/}
    done
    [[ ! -L $1 && -f $1 && -s $1 && -r $1 ]]
}

_audio_plan_digest() {
    local actual expected
    [[ $2 =~ ^[[:xdigit:]]{64}$ ]] && _audio_plan_file "$1" || return 1
    expected=$(printf '%s' "$2" | tr 'A-F' 'a-f') || return 1
    actual=$(shasum -a 256 < "$1") || return 1
    [[ ${actual%% *} == "$expected" ]] || return 1
    printf '%s' "$expected"
}

_audio_plan_sample() {
    # Validate decimal syntax before arithmetic. Bound even intermediate sums
    # to the exact integer range of downstream double-precision timeline tools.
    [[ $1 =~ ^(0|[1-9][0-9]{0,15})$ && $1 -le 9007199254740991 ]]
}

_audio_plan_gain() {
    # Plain decimal dB, inclusive -96 through +24. At either limit all
    # fractional digits must be zero, even beyond floating point precision.
    local whole=${1%%.*} limit=24
    [[ $1 =~ ^[-+]?(0|[1-9][0-9]?)([.][0-9]+)?$ ]] || return 1
    [[ $1 != -* ]] || limit=96
    whole=${whole#[-+]}
    ((whole < limit)) || { ((whole == limit)) && [[ $1 != *.*[1-9]* ]]; }
}

_audio_plan_utf8() (
    # macOS iconv can replace an out-of-range code point with '?' and
    # report success. Require a byte-identical round trip as well.
    set -o pipefail
    printf '%s' "$1" | iconv -f UTF-8 -t UTF-16BE | iconv -f UTF-16BE -t UTF-8 |
        cmp -s - <(printf '%s' "$1")
)

_audio_plan_parse() {
    local LC_ALL=C bytes text= line number=0 count=0 i j end covered=0 previous
    local version= video= receipt= video_sha= receipt_sha= duration= silence= padding=
    local -a fields paths hashes starts lengths offsets gains

    # Never expose a partially read plan or reuse the last successful one.
    VIDEO_PATH= VIDEO_SHA= RECEIPT_PATH= RECEIPT_SHA= DURATION_SAMPLES=
    SILENCE_POLICY= PADDING_POLICY=
    TRACK_PATH=() TRACK_SHA=() TRACK_START=() TRACK_LENGTH=() TRACK_OFFSET=() TRACK_GAIN=()
    if [[ $# != 1 ]] || ! _audio_plan_file "$1"; then
        echo 'Expected one regular plan file under data/' >&2
        return 1
    fi

    # A plan has at most eleven short records. Read once, stopping on a NUL
    # before Bash can discard it.
    bytes=$(wc -c < "$1") || return 1
    if ((bytes > 65536)) || IFS= read -r -d '' text < "$1" ||
       ((${#text} != bytes)) || ! _audio_plan_utf8 "$text"; then
        echo 'Invalid audio plan text (expected UTF-8, no NUL, at most 64 KiB)' >&2
        return 1
    fi

    # A here-string adds one final LF. Remove at most one existing LF first.
    while IFS= read -r line; do
        number=$((number+1))
        # IFS treats tabs as whitespace and would silently merge empty fields.
        if [[ -z $line || $line == $'\t'* || $line == *$'\t' || $line == *$'\t\t'* ||
              ${line//$'\t'/} == *[[:cntrl:]]* ]]; then
            echo "Empty field or control character on audio plan line $number" >&2
            return 1
        fi
        IFS=$'\t' read -r -a fields <<< "$line" || return 1
        case "${fields[0]}" in
            version)
                [[ ${#fields[@]} == 2 && -z $version && ${fields[1]} == 1 ]] && version=1 ;;
            video)
                [[ ${#fields[@]} == 3 && -z $video ]] &&
                    video=${fields[1]} video_sha=${fields[2]} ;;
            receipt)
                [[ ${#fields[@]} == 3 && -z $receipt ]] &&
                    receipt=${fields[1]} receipt_sha=${fields[2]} ;;
            duration_samples)
                [[ ${#fields[@]} == 2 && -z $duration ]] &&
                    _audio_plan_sample "${fields[1]}" && [[ ${fields[1]} != 0 ]] && duration=${fields[1]} ;;
            silence|padding)
                [[ ${#fields[@]} == 2 && ( ${fields[1]} == allow || ${fields[1]} == reject ) ]] &&
                    if [[ ${fields[0]} == silence ]]; then
                        [[ -z $silence ]] && silence=${fields[1]}
                    else
                        [[ -z $padding ]] && padding=${fields[1]}
                    fi ;;
            track)
                [[ ${#fields[@]} == 7 && $count -lt 4 ]] &&
                    _audio_plan_sample "${fields[3]}" && _audio_plan_sample "${fields[4]}" &&
                    [[ ${fields[4]} != 0 ]] && _audio_plan_sample "${fields[5]}" &&
                    _audio_plan_gain "${fields[6]}" && {
                        paths[count]=${fields[1]} hashes[count]=${fields[2]}
                        starts[count]=${fields[3]} lengths[count]=${fields[4]}
                        offsets[count]=${fields[5]} gains[count]=${fields[6]}
                        count=$((count+1))
                    } ;;
            *) false ;;
        esac || {
            echo "Malformed, duplicate or unknown audio plan record on line $number" >&2
            return 1
        }
    done <<< "${text%$'\n'}"
    if [[ -z $version || -z $video || -z $receipt || -z $duration ||
          -z $silence || -z $padding || $count == 0 ]]; then
        echo 'Incomplete audio plan' >&2
        return 1
    fi

    for ((i=0; i<count; i++)); do
        if ((starts[i] > 9007199254740991-lengths[i] || offsets[i] > duration-lengths[i])); then
            echo "Source or timeline range exceeded for track $((i+1))" >&2
            return 1
        fi
    done
    # Extend the covered prefix without sorting the caller's tracks. Overlap
    # is valid for mixing. An uncovered sample needs explicit padding.
    if [[ $padding == reject ]]; then
        while ((covered < duration)); do
            previous=$covered
            for ((i=0; i<count; i++)); do
                end=$((offsets[i]+lengths[i]))
                if ((offsets[i] <= covered && end > covered)); then covered=$end; fi
            done
            if ((covered == previous)); then
                echo "Uncovered timeline at sample $covered with padding rejected" >&2
                return 1
            fi
        done
    fi

    # The media stage checks receipt membership, codecs and decoded lengths.
    video_sha=$(_audio_plan_digest "$video" "$video_sha") &&
        receipt_sha=$(_audio_plan_digest "$receipt" "$receipt_sha") &&
        [[ ! $video -ef $receipt ]] || {
            echo 'Invalid video or receipt path or SHA-256' >&2
            return 1
        }
    for ((i=0; i<count; i++)); do
        hashes[i]=$(_audio_plan_digest "${paths[i]}" "${hashes[i]}") &&
            [[ ! ${paths[i]} -ef $video && ! ${paths[i]} -ef $receipt ]] || {
                echo "Invalid path or SHA-256 for track $((i+1))" >&2
                return 1
            }
        # Reusing a source for different edits is valid. Do not mix a clip
        # with itself at the same offset, even via an alias or different gain.
        for ((j=0; j<i; j++)); do
            if [[ ${paths[i]} -ef ${paths[j]} ]] &&
               ((starts[i] == starts[j] && lengths[i] == lengths[j] && offsets[i] == offsets[j])); then
                echo "Duplicate clip on track $((i+1))" >&2
                return 1
            fi
        done
    done

    VIDEO_PATH=$video VIDEO_SHA=$video_sha RECEIPT_PATH=$receipt RECEIPT_SHA=$receipt_sha
    DURATION_SAMPLES=$duration SILENCE_POLICY=$silence PADDING_POLICY=$padding
    TRACK_PATH=("${paths[@]}") TRACK_SHA=("${hashes[@]}") TRACK_START=("${starts[@]}")
    TRACK_LENGTH=("${lengths[@]}") TRACK_OFFSET=("${offsets[@]}") TRACK_GAIN=("${gains[@]}")
}

audio_read_plan() {
    # Record names, policy values and the data/ prefix are case-sensitive
    # even when the application enables case-insensitive pattern matching.
    local restore=0 status=0
    if shopt -q nocasematch; then
        restore=1
        shopt -u nocasematch
    fi
    _audio_plan_parse "$@" || status=$?
    if ((restore)); then shopt -s nocasematch; fi
    return "$status"
}
