#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Text records only. No media, device or codec sessions.
set -euo pipefail
unset CDPATH
export LC_ALL=C
cd -P "$(dirname "$0")/.."
tool=$PWD
source scripts/audio-media.sh
stop() { echo "$*" >&2; exit 2; }
DURATION_SAMPLES=48000
SILENCE_POLICY=reject
peak='Peak level dB: -6.250000'
samples='Number of samples: 48000'
nan='Number of NaNs: 0'
inf='Number of Infs: 0'
records() { printf '[Parsed_astats_1 @ 0xabcd] %s\n' "Overall" "$@"; }
rejected=0
reject() {
    local parser=$1
    shift
    if records "$@" | "$parser" >/dev/null 2>&1; then
        stop "Accepted bad evidence: $*"
    fi
    rejected=$((rejected+1))
}
expected='samples=48000 peak_dbfs=-6.250000'
[[ $(records "$peak" "$samples" "$nan" "$inf" | check_levels) == "$expected" ]]
[[ $(records "$inf.000000" "$samples" "$nan.000000" "$peak" | read_astats) == "$expected" ]]

# Two equal counters must never substitute for one of each kind.
reject check_levels "$peak" "$samples" "$nan" "$nan"
reject check_levels "$peak" "$samples" "$inf" "$inf"
reject check_levels "$peak" "$samples" "$nan"
reject check_levels "$peak" "$samples" "$inf"
reject check_levels "$peak" "$samples" "$nan" "$inf" "$nan"
reject check_levels "$peak" "$samples" "$nan" "$inf" "$inf"
reject check_levels "$samples" "$nan" "$inf"
reject check_levels "$peak" "$nan" "$inf"
reject check_levels "$peak" "$peak" "$samples" "$nan" "$inf"
reject check_levels "$peak" "$samples" "$samples" "$nan" "$inf"

# Never coerce text to zero or add exception counters together.
reject check_levels "$peak" "$samples" 'Number of NaNs: -1' 'Number of Infs: 1'
reject check_levels "$peak" "$samples" 'Number of NaNs: 1' 'Number of Infs: -1'
for value in '' invalid 1 +0 -0 0.0 0.000000 0e0 'bad 0' '0 extra'; do
    reject check_levels "$peak" "$samples" "Number of NaNs: $value" "$inf"
    reject check_levels "$peak" "$samples" "$nan" "Number of Infs: $value"
done
reject read_astats "$peak" "$samples" "$nan.000000" "$inf.000001"
reject read_astats "$peak" "$samples" "$nan.000000" "$nan.000000"
for value in '' invalid 47999 48001 48000.0 48e3 +48000 -48000 048000 'bad 48000'; do
    reject check_levels "$peak" "Number of samples: $value" "$nan" "$inf"
done
for value in '' unknown 'bad -6.250000' -inf inf nan -0.000000 0.000000 1.500000 -6e0; do
    reject check_levels "Peak level dB: $value" "$samples" "$nan" "$inf"
done
overflow=$(printf '%0400d' 1 | tr 0 9)
reject check_levels "Peak level dB: -$overflow.000000" "$samples" "$nan" "$inf"
SILENCE_POLICY=allow
[[ $(records 'Peak level dB: -inf' "$samples" "$nan" "$inf" | check_levels) == 'samples=48000 peak_dbfs=-inf' ]]
reject check_levels 'Peak level dB: -inf' "$samples" "$nan" 'Number of Infs: 1'
echo "PASS level evidence including $rejected rejected transcripts"

# A release label can contain a vendor suffix. Never retain the whole banner.
ffmpeg() { printf 'ffmpeg version %s\nconfiguration: local options\n' "$banner"; }
banner='9.1-vendor/release'
[[ $(processing_versions) == "$(printf 'toolkit_version=%s\nffmpeg_version=9.1' "$(<VERSION)")" ]]
banner='vendor/local'
[[ $(processing_versions) == *'ffmpeg_version=unavailable' ]]
echo 'PASS version evidence excludes banner details'
