# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
BEGIN { frames=0; draws=split(instances,expected,",") }
function fail(why) {
    printf "Render evidence line %d: %s\n", NR, why > "/dev/stderr"
    failed=1
    exit 1
}
function number(field) { return substr(field,index(field,"=")+1)+0 }
NR==1 {
    if ($0 !~ /^device=[^[:space:]=]+( [^[:space:]=]+)* registry=[1-9][0-9]* unified=1$/)
        fail("invalid device record")
    device=$0
    next
}
NR==2 {
    if ($0!=("size=" size " fps=" fps " frames=" total " samples=" samples))
        fail("unexpected scene settings")
    next
}
NR==3 {
    if ($0 !~ /^indices=[1-9][0-9]*(,[1-9][0-9]*)*$/ ||
        split(substr($0,9),counts,",")!=draws) fail("invalid index list")
    for (i=1;i<=draws;i++)
        if (length(counts[i])>10 || counts[i]%3) fail("invalid triangle index counts")
    next
}
NR<=total+3 {
    if ($1!="frame=" frames || $3!="draws=" draws || $4!="instances=" instances ||
        $0 !~ /^frame=[0-9]+ completed=1 draws=[0-9]+ instances=[0-9,]+ start=[0-9]{1,12}\.[0-9]{9} end=[0-9]{1,12}\.[0-9]{9} gpu_ms=[0-9]{1,12}\.[0-9]{6}$/)
        fail("unexpected frame, completion status or draw counts")
    begin=number($5)
    finish=number($6)
    elapsed=number($7)
    error_ms=1000*(finish-begin)-elapsed
    if (begin<=0 || begin<previous || finish<=begin || elapsed<=0 ||
        error_ms < -0.005 || error_ms > 0.005) fail("inconsistent GPU timing")
    previous=finish
    gpu+=elapsed
    frames++
    next
}
{
    if (NR!=total+4 || $2!="frames=" total || $3!="nv12_bytes=" bytes ||
        $4!="stills=" stills || $0 !~ /^PASS frames=[0-9]+ nv12_bytes=[0-9]+ stills=[0-9]+ wall_ms=[0-9]{1,12}\.[0-9]{6}$/)
        fail("unexpected completion record or trailing data")
    wall=number($5)
    if (wall<=0 || wall+0.005<gpu) fail("invalid process wall time")
}
END {
    if (failed) exit 1
    if (NR!=total+4 || frames!=total) fail("incomplete transcript")
    printf "%s frames=%d draws_per_frame=%d instances=%s gpu_sum_ms=%.6f wall_ms=%.6f\n", device,frames,draws,instances,gpu,wall
}
