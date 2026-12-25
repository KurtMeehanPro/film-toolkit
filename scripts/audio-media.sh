#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Sourced by audio.sh. No capture, synthesis, playback or picture encoder.
ff=(ffmpeg -nostdin -nostats -hide_banner -xerror -n)
local_input=(-protocol_whitelist file -format_whitelist mov,wav,caf -err_detect explode)
movie_input=(-protocol_whitelist file -format_whitelist mov -err_detect explode)
convert='aresample=48000:osf=dblp:ochl=stereo'

# Inspect every stream before selecting individual tracks. No FFprobe required.
layout() {
    local file=$1 role=$2
    "${ff[@]}" -v error "${local_input[@]}" -i "$file" -map 0 -t 0 -c copy -f framehash - |
    awk -v role="$role" '
        /^#media_type / {types[++nt]=$3}
        /^#codec_id / {codecs[++nc]=$3}
        /^#sample_rate / {rate=$3}
        /^#channel_layout_name / {layout=$3}
        END {
            if (nt!=nc || nt!=(role=="guide"?2:1)) exit 1
            if (role=="track") {
                if (types[1]!="audio" || codecs[1]!~/^(alac|pcm_[suf][0-9]+(le|be)?)$/) exit 1
                print codecs[1]; exit
            }
            if (role!="prepared" && (types[1]!="video" || codecs[1]!="h264")) exit 1
            if (role!="source" && (types[nt]!="audio" || codecs[nt]!="alac" ||
                rate!=48000 || layout!="stereo")) exit 1
        }' || stop "Unexpected $role stream layout in $file"
}

# SHA-256 per packet or decoded frame. H.264 packets may arrive out of PTS order.
# Walk the duration chain from zero, rejecting gaps, overlaps and duplicate PTS.
timeline() {
    awk -F, -v kind="$1" -v expected="$DURATION_SAMPLES" '
        BEGIN { audio=(kind=="alac" || kind=="pcm_s32le") }
        function fail() { bad=1; exit 1 }
        /^#tb / {
            if (++tb!=1 || $0!~/^#tb 0: [1-9][0-9]*\/[1-9][0-9]*$/) fail()
            split(substr($0,8),r,"/")
            if (audio && $0!="#tb 0: 1/48000") fail()
        }
        /^#codec_id / { if (++codecs!=1 || $0!="#codec_id 0: " kind) fail() }
        /^#/ {print; next}
        {
            if (!tb || NF<6 || $1!~/^ *0$/ || $2!~/^ *-?[0-9]+$/ ||
                $3!~/^ *[0-9]+$/ || $4!~/^ *[1-9][0-9]*$/ ||
                $5!~/^ *[1-9][0-9]*$/ || $6!~/^ *[0-9a-f]{64}$/) fail()
            if (n && $2+0<=last) fail()
            last=$2+0
            if (kind!="h264" && ($2+0!=pos || $3+0!=pos)) fail()
            if (kind=="pcm_s32le" && $5!=8*$4) fail()
            if (($3+0) in durations) fail()
            durations[$3+0]=$4+0
            pos+=$4; n++
            print
        }
        END {
            if (bad || !n || !tb || !codecs) exit 1
            p=0
            for (i=0;i<n;i++) {
                if (!(p in durations)) exit 1
                p+=durations[p]
            }
            if (p*r[1]*48000!=expected*r[2]) exit 1
        }' || stop "Invalid $1 timeline or sample count"
}
packets() {
    "${ff[@]}" -v error -copyts "${movie_input[@]}" -i "$1" \
        -map "0:$2:0" -c copy -f framehash -hash sha256 - | timeline "$3"
}

# All source cuts are after stereo conversion and resampling, in samples per channel.
build_mix() {
    local i file codec bytes start end offset gain labels=''
    inputs=()
    graph=''
    for i in "${!TRACK_PATH[@]}"; do
        file=${TRACK_PATH[i]}
        codec=$(layout "$file" track)
        if [[ $codec == pcm_* ]]; then
            [[ $(od -An -j8 -N4 -tx1 "$file" | tr -d ' ') == 57415645 ]] ||
                stop 'PCM input must be a WAV file.'
        fi
        start=${TRACK_START[i]}
        end=$((start+TRACK_LENGTH[i]))
        offset=${TRACK_OFFSET[i]}
        gain=${TRACK_GAIN[i]}
        bytes=$("${ff[@]}" -v error "${local_input[@]}" -i "$file" -map 0:a:0 \
            -af "$convert" -c:a pcm_f64le -f f64le - | wc -c)
        ((bytes%16==0 && end<=bytes/16)) || stop "Track $i extends past its decoded source."
        ((offset+TRACK_LENGTH[i]<=DURATION_SAMPLES)) || stop "Track $i extends past the video."
        inputs+=("${local_input[@]}" -i "$file")
        graph+="[$i:a:0]$convert,atrim=start_sample=$start:end_sample=$end,asettb=1/48000,asetpts=N,"
        graph+="volume=${gain}dB:precision=double,adelay=${offset}S:all=1[t$i];"
        labels+="[t$i]"
    done
    graph+="${labels}amix=inputs=${#TRACK_PATH[@]}:duration=longest:normalize=0:dropout_transition=0"
    if [[ $PADDING_POLICY == allow ]]; then graph+=",apad=whole_len=$DURATION_SAMPLES"; fi
    graph+=',asettb=1/48000,asetpts=N'
}

# Inspect the floating-point mix BEFORE integer conversion. Require headroom below full scale.
# Repeat on decoded ALAC to catch silence after quantization.
levels() {
    local analysis='astats=measure_perchannel=none:measure_overall=Peak_level+Number_of_samples+Number_of_NaNs+Number_of_Infs'
    local args
    if [[ $# == 0 ]]; then
        args=("${inputs[@]}" -filter_complex "$graph,$analysis[m]" -map '[m]')
    else
        args=("${movie_input[@]}" -i "$1" -map 0:a:0 -af "aformat=sample_fmts=dblp,$analysis")
    fi
    "${ff[@]}" -v info "${args[@]}" -c:a pcm_f64le -f null - 2>&1 | read_astats
}
# FFmpeg 9.1 prints zero exception counts as 0.000000. Canonicalize only
# that exact representation at the capture boundary, before integer validation.
read_astats() {
    sed -E '/^\[Parsed_astats_[^]]+\] Number of (NaNs|Infs): 0[.]000000$/s/[.]000000$//' |
        check_levels
}

check_levels() {
    awk -v n="$DURATION_SAMPLES" -v policy="$SILENCE_POLICY" '
        /^\[Parsed_astats_[^]]+\] / {
            sub(/^\[Parsed_astats_[^]]+\] /,"")
            if (/^Peak level dB:/) {
                ++peaks; sub(/^Peak level dB: /,""); peak=$0
            } else if (/^Number of samples:/) {
                ++totals; sub(/^Number of samples: /,""); samples=$0
            } else if (/^Number of NaNs:/) {
                ++nans; if ($0!="Number of NaNs: 0") bad=1
            } else if (/^Number of Infs:/) {
                ++infs; if ($0!="Number of Infs: 0") bad=1
            }
        }
        END {
            if (bad || peaks!=1 || totals!=1 || nans!=1 || infs!=1) exit 1
            # Compare exact decimal strings. AWK numeric conversion can round large counts.
            if (samples!~/^[1-9][0-9]*$/ || ("s" samples)!=("s" n)) exit 1
            if (peak=="-inf") {
                if (policy!="allow") {print "Silent mix rejected" >"/dev/stderr"; exit 1}
            } else if (peak!~/^-(0|[1-9][0-9]*)[.][0-9]+$/ ||
                       peak+0>=0 || peak+0 < -1.7976931348623157e308) {
                # Even a decimal string can overflow a double to negative infinity.
                print "Invalid or clipping mix" >"/dev/stderr"; exit 1
            }
            print "samples=" samples " peak_dbfs=" peak
        }' || stop 'Audio level or duration check failed.'
}

# Record release identifiers only. Omit vendor URLs, build paths and configuration.
processing_versions() {
    local toolkit_version
    [[ -f $tool/VERSION && ! -L $tool/VERSION ]] || stop 'Missing or linked toolkit version.'
    IFS= read -r toolkit_version <"$tool/VERSION" || stop 'Missing toolkit version.'
    [[ $toolkit_version =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || stop 'Invalid toolkit version.'
    printf 'toolkit_version=%s\n' "$toolkit_version"
    ffmpeg -version | awk '
        NR==1 && $1=="ffmpeg" && $2=="version" {
            if (match($3,/^(n?[0-9]+([.][0-9]+)+|N-[0-9]+-g[0-9a-f]+)/))
                release=substr($3,1,RLENGTH)
        }
        END {print "ffmpeg_version=" (release!="" ? release : "unavailable")}'
}

prepare_track() {
    "${ff[@]}" -v error "${inputs[@]}" -filter_complex "$graph[m]" -map '[m]' \
        -map_metadata -1 -map_chapters -1 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 \
        -movie_timescale 48000 "$run/prepared.m4a"
}

mux_track() {
    "${ff[@]}" -v error -copyts "${movie_input[@]}" -i "$VIDEO_PATH" \
        "${movie_input[@]}" -i "$run/prepared.m4a" -map 0:v:0 -map 1:a:0 \
        -map_metadata -1 -map_chapters -1 -c copy -copytb 1 -avoid_negative_ts disabled \
        -movie_timescale 48000 -movflags +faststart "$run/guide.mp4"
}

# Keep the frame hashes separate from diagnostics. Retain only decoded color metadata.
decode_picture() {
    local file=$1 prefix=$2
    {
        "${ff[@]}" -v info -copyts -hwaccel none -noautorotate "${movie_input[@]}" -i "$file" \
            -map 0:v:0 -vf showinfo=checksum=0 -c:v rawvideo -pix_fmt + -fps_mode:v passthrough \
            -enc_time_base:v demux -f framehash -hash sha256 - 2>&1 1>&3 |
        awk '/^\[Parsed_showinfo_.*\] color_range:/ {
                 sub(/^.*\] /,""); print; n++
             } END {exit !n}' >"$prefix.color"
    } 3>"$prefix.frames"
    timeline rawvideo <"$prefix.frames" >/dev/null
    [[ $(grep -c '^0,' "$prefix.frames") == "$(wc -l <"$prefix.color" | tr -d ' ')" ]] ||
        stop 'Missing color evidence.'
}

decode_audio() {
    local file=$1 prefix=$2
    "${ff[@]}" -v error -copyts "${movie_input[@]}" -i "$file" -map 0:a:0 \
        -c:a pcm_s32le -enc_time_base:a demux -f framehash -hash sha256 - |
        timeline pcm_s32le >"$prefix.samples"
    "${ff[@]}" -v error "${movie_input[@]}" -i "$file" -map 0:a:0 \
        -c:a pcm_s32le -f hash -hash sha256 - >"$prefix.pcm"
    grep -Eq '^SHA256=[a-f0-9]{64}$' "$prefix.pcm" || stop 'Missing decoded audio hash.'
}
