// SPDX-License-Identifier: GPL-3.0-only
// Modified 2026-12-24. See PROVENANCE.md.
#include <metal_stdlib>
using namespace metal;

#ifndef FT_CUSTOM_COLOR
inline float3 filmColor(texture2d<float,access::read> image,
                        texture2d<float,access::sample>, uint2 q) {
    return saturate(image.read(q).rgb);
}
#endif

float3 ftTransfer(float3 value, bool srgb) {
    if(srgb) return select(1.055f*pow(value,float3(1.f/2.4f))-0.055f,
                           12.92f*value,value<0.0031308f);
    return select(1.099f*pow(value,float3(0.45f))-0.099f,
                  4.5f*value,value<0.018f);
}
// One thread owns four Y samples and a single centered interleaved Cb, Cr pair.
kernel void finishFrame(texture2d<float,access::read> hdr [[texture(0)]],
                        texture2d<float,access::sample> small [[texture(1)]],
                        device uchar* video [[buffer(0)]], device uchar4* still [[buffer(1)]],
                        constant uint& capture [[buffer(2)]], uint2 p [[thread_position_in_grid]]) {
    uint width=hdr.get_width(), height=hdr.get_height();
    float2 chroma=0.f;
    for(uint y=0;y<2;y++) for(uint x=0;x<2;x++){
        uint2 q=2u*p+uint2(x,y);
        float3 display=filmColor(hdr,small,q);
        uint index=q.y*width+q.x;
        if(capture) still[index]=uchar4(uchar3(round(saturate(ftTransfer(display,true))*255.f)),255);
        float3 rgb=saturate(ftTransfer(display,false));
        float Y=dot(rgb,float3(0.2126f,0.7152f,0.0722f));
        video[index]=uchar(round(16.f+219.f*Y));
        chroma+=(rgb.br-Y)/float2(0.9278f,0.7874f);
    }
    uint offset=width*height+p.y*width+2u*p.x;
    float2 codes=round(clamp(128.f+28.f*chroma,16.f,240.f));
    video[offset]=uchar(codes.x);
    video[offset+1]=uchar(codes.y);
}
