# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
# FFmpeg framecrc fields are stream, DTS, PTS, duration, bytes and checksum.
# The packet presentation order can differ from decode order for H.264.
BEGIN {
    FS=","; decoded=(mode=="decode"); codec=decoded?"rawvideo":"h264"
    sound=(audio=="copy-alac")
    split(size,dims,"x"); frameBytes=dims[1]*dims[2]*3/2
}
function fail(message) {
    print mode ": " message " at line " NR > "/dev/stderr"
    bad=1
    exit 1
}
/^#tb 1: / {
    if (!sound || ++atb!=1 || $0!="#tb 1: 1/48000") fail("invalid audio time base")
    next
}
/^#media_type 1: / {
    if (!sound || ++astream!=1 || $0!="#media_type 1: audio") fail("unexpected track")
    next
}
/^#codec_id 1: / {
    if (!sound || ++acodec!=1 || $0!="#codec_id 1: " (decoded?"pcm_s16le":"alac"))
        fail("wrong audio codec")
    next
}
/^#tb / {
    if (++timebases!=1 || $0 !~ /^#tb 0: [1-9][0-9]*\/[1-9][0-9]*$/) fail("invalid time base")
    split(substr($0,8),ratio,"/")
    tick=fps*ratio[1]; den=ratio[2]+0
}
/^#media_type / { if (++streams!=1 || $0!="#media_type 0: video") fail("expected video only") }
/^#codec_id / { if (++codecs!=1 || $0!=("#codec_id 0: " codec)) fail("wrong codec") }
/^#dimensions / { if (++sizes!=1 || $0!="#dimensions 0: " size) fail("wrong size") }
/^#/ {next}
$1~/^ *1$/ {
    if (!sound || !atb || NF<6 || $2!~/^ *[0-9]+$/ || $3!~/^ *[0-9]+$/ ||
        $4!~/^ *[1-9][0-9]*$/ || $5!~/^ *[1-9][0-9]*$/ || $6!~/^ *0x[0-9A-Fa-f]+$/ ||
        $2+0!=samples || $3+0!=samples) fail("audio gap or invalid packet")
    samples+=$4
    next
}
{
    if (!tick || NF<6 || $1!~/^ *0$/ || $2!~/^ *-?[0-9]+$/ || $3!~/^ *[0-9]+$/ ||
        $4!~/^ *[0-9]+$/ || $5!~/^ *[1-9][0-9]*$/ || $6!~/^ *0x[0-9A-Fa-f]+$/)
        fail("invalid frame record")
    if ($4*tick!=den || $3*tick>=total*den || ($3*tick)%den || seen[$3+0]++)
        fail("expected one presentation at each frame time")
    if (decoded && ($2*tick!=n*den || $3*tick!=n*den || $5!=frameBytes))
        fail("unexpected decoded order or pixel count")
    crc[$6]=1
    n++
}
END {
    if (bad) exit 1
    if ((mode!="packets" && !decoded) || !streams || !codecs || !sizes || n!=total)
        fail("missing header or incomplete timeline")
    if (sound && (!atb || !astream || !acodec || samples*fps!=48000*total))
        fail("missing or incomplete audio")
    for (x in crc) unique++
    if (decoded && total>1 && unique < 2) fail("all decoded frames identical")
    printf "%s audio=%s codec=%s size=%s frames=%d fps=%d seconds=%.6f unique_crc=%d\n",mode,audio,codec,size,n,fps,n/fps,unique
}
