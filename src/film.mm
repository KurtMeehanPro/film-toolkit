// SPDX-License-Identifier: GPL-3.0-only
// Modified 2026-12-24. See PROVENANCE.md.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#include <film_toolkit/film.hpp>
#include <cmath>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <fcntl.h>
#include <unistd.h>

namespace film_toolkit {
static void require(bool ok,const std::string& reason) {
    if (!ok) throw std::runtime_error(reason);
}

void validate(const Job& job,const std::string& runName) {
    constexpr const char* alnum="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    require(!runName.empty() && runName.size()<=64 && runName.find_first_of(alnum)==0 &&
            runName.find_first_not_of(std::string(alnum)+"_-")==std::string::npos,"Unsafe run name");
    const auto& f=job.format;
    require(f.width>0 && f.width<=8192 && f.height>0 && f.height<=8192 &&
            f.width%2==0 && f.height%2==0 && f.frames>=1 && f.frames<=999999 &&
            f.fps>=1 && f.fps<=240 && (f.samples==1 || f.samples==2 || f.samples==4),"Invalid format");
    require(!job.prepareColor || (f.width%4==0 && f.height%4==0),"Expected full 4x4 tiles");
    int last=-1;
    for (int n:f.stills) {
        require(n>last && n<f.frames,"Invalid still sequence");
        last=n;
    }
    require(!job.shader.empty() && !job.draws.empty(),"Missing shader or batches");
    require(job.uniforms.data && job.uniforms.size && job.uniforms.size%f.frames==0 &&
            job.uniforms.size/f.frames<=4096,"Invalid per-frame uniforms");
    for(const auto& b:job.draws) {
        require(b.vertices.data && b.vertices.size && b.indices.data && b.indices.size &&
                b.indices.size%(3*sizeof(uint32_t))==0 && b.instances.data && b.count &&
                b.count<=UINT32_MAX && b.instances.size && b.instances.size%b.count==0,
                "Invalid indexed batch");
    }
}

using Clock = std::chrono::steady_clock;
using Buffer = id<MTLBuffer>;
using Texture = id<MTLTexture>;
using Raster = id<MTLRenderPipelineState>;
using Compute = id<MTLComputePipelineState>;
using Command = id<MTLCommandBuffer>;

static std::string errorText(NSError *error) {
    return error ? error.localizedDescription.UTF8String : "no diagnostic";
}

// The shell reserves this one take, then we open each component without following links.
struct Take {
    int fd;
    explicit Take(const std::string& run) {
        int parent=AT_FDCWD;
        for (const char* part: {"data","output",run.c_str()}) {
            int next=openat(parent,part,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
            if(parent!=AT_FDCWD) close(parent);
            require(next>=0,std::string("Missing or linked directory ")+part);
            parent=next;
        }
        fd=parent;
    }
    ~Take(){close(fd);}
    Take(const Take&)=delete;
};

class Output {
    FILE *stream=nullptr;
public:
    Output(int dir,const char* name) {
        int fd=openat(dir,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0,std::string("Cannot exclusively create ")+name);
        stream=fdopen(fd,"wb");
        if(!stream) {close(fd); throw std::runtime_error("Cannot open output stream");}
    }
    Output(const Output&)=delete;
    ~Output(){if(stream) fclose(stream);}
    void append(const void* data,size_t count) {
        require(data && fwrite(data,1,count,stream)==count,"Short output write");
    }
    void finish(){
        int rc=fclose(stream);
        stream=nullptr;
        require(rc==0,"Output close failed");
    }
};

static void saveStill(int dir,int n,Buffer pixels,const Format& f) {
    // ImageIO only compresses the GPU's display-ready RGBA pixels.
    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    require(space!=nullptr,"Missing sRGB color space");
    CGDataProviderRef provider=CGDataProviderCreateWithData(nullptr,pixels.contents,pixels.length,nullptr);
    require(provider!=nullptr,"Missing GPU still data");
    CGImageRef image=CGImageCreate(f.width,f.height,8,32,f.width*4,space,
        kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast,provider,nullptr,false,kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    require(image!=nullptr,"Could not wrap RGBA still");
    NSMutableData *png=[NSMutableData data];
    CGImageDestinationRef dest=CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)png,CFSTR("public.png"),1,nullptr);
    require(dest!=nullptr,"PNG writer unavailable");
    CGImageDestinationAddImage(dest,image,nullptr);
    bool complete=CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    require(complete && png.length>0,"Still compression failed");
    char name[32];
    std::snprintf(name,sizeof name,"frame-%03d.png",n);
    Output out(dir,name);
    out.append(png.bytes,png.length);
    out.finish();
}

struct Resident {
    Buffer vertices,indices,instances;
    NSUInteger indexCount,instanceCount;
};
struct Renderer {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLDepthStencilState> depthTest;
    Raster background,surface;
    Compute prepare,finishFrame;
    Texture color,depth,hdr,small;
    Buffer nv12,rgba;
    const Format& f;
    std::vector<Resident> batches;
    std::string counts;

    Buffer buffer(size_t bytes,const void* data=nullptr) {
        require(bytes<=device.maxBufferLength,"Buffer too large");
        Buffer b=data ? [device newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared]
                      : [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        require(b!=nil,"Metal buffer allocation failed");
        return b;
    }
    Texture texture(MTLPixelFormat format,NSUInteger count,MTLTextureUsage usage,unsigned reduction=1) {
        auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
             width:f.width/reduction height:f.height/reduction mipmapped:NO];
        d.storageMode=MTLStorageModePrivate;
        d.usage=usage;
        if (count>1) d.textureType=MTLTextureType2DMultisample;
        d.sampleCount=count;
        Texture t=[device newTextureWithDescriptor:d];
        require(t!=nil,"Metal texture allocation failed");
        return t;
    }
    explicit Renderer(const Job& job):f(job.format) {
        auto source=[NSString stringWithUTF8String:job.shader.c_str()];
        require(source!=nil,"Invalid shader encoding");
        int samples=f.samples;
        device=MTLCreateSystemDefaultDevice();
        require(device!=nil,"No visible Metal GPU. No frames produced.");
        require(device.hasUnifiedMemory && device.registryID!=0,"Expected an identifiable unified-memory Metal GPU");
        require([device supportsTextureSampleCount:samples],"Requested sample count unavailable");
        printf("device=%s registry=%llu unified=1\n",device.name.UTF8String,
               static_cast<unsigned long long>(device.registryID));
        printf("size=%dx%d fps=%d frames=%d samples=%d\n",
               f.width,f.height,f.fps,f.frames,samples);
        queue=[device newCommandQueue];
        require(queue!=nil,"Metal command queue unavailable");
        NSError *err=nil;
        auto library=[device newLibraryWithSource:source options:nil error:&err];
        require(library!=nil,"Shader compilation: "+errorText(err));
        auto function=[&](NSString* name) {
            auto fn=[library newFunctionWithName:name];
            require(fn!=nil,std::string("Missing shader ")+name.UTF8String);
            return fn;
        };
        auto raster=[&](NSString* vertex,NSString* fragment){
            auto p=[MTLRenderPipelineDescriptor new];
            p.vertexFunction=function(vertex);
            p.fragmentFunction=function(fragment);
            p.rasterSampleCount=samples;
            p.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;
            p.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
            NSError *error=nil;
            Raster state=[device newRenderPipelineStateWithDescriptor:p error:&error];
            require(state!=nil,"Raster pipeline: "+errorText(error));
            return state;
        };
        auto compute=[&](NSString* name) {
            NSError *error=nil;
            Compute state=[device newComputePipelineStateWithFunction:function(name) error:&error];
            require(state!=nil,"Post pipeline: "+errorText(error));
            return state;
        };
        background=job.background ? raster(@"backgroundVertex",@"backgroundFragment") : nil;
        surface=raster(@"meshVertex",@"meshFragment");
        prepare=job.prepareColor ? compute(@"prepareColor") : nil;
        finishFrame=compute(@"finishFrame");
        auto test=[MTLDepthStencilDescriptor new];
        test.depthCompareFunction=MTLCompareFunctionGreater;
        test.depthWriteEnabled=YES;
        depthTest=[device newDepthStencilStateWithDescriptor:test];
        require(depthTest!=nil,"Depth state unavailable");

        std::string indices;
        for (const auto& b:job.draws) {
            auto upload=[&](Bytes bytes){return buffer(bytes.size,bytes.data);};
            batches.push_back({upload(b.vertices),upload(b.indices),upload(b.instances),
                               b.indices.size/sizeof(uint32_t),b.count});
            if(!counts.empty()) {counts+=","; indices+=",";}
            counts+=std::to_string(b.count);
            indices+=std::to_string(batches.back().indexCount);
        }
        printf("indices=%s\n",indices.c_str());
        depth=texture(MTLPixelFormatDepth32Float,samples,MTLTextureUsageRenderTarget);
        hdr=texture(MTLPixelFormatRGBA16Float,1,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
        color=samples>1 ? texture(MTLPixelFormatRGBA16Float,samples,MTLTextureUsageRenderTarget) : hdr;
        small=prepare ? texture(MTLPixelFormatRGBA16Float,1,MTLTextureUsageShaderWrite|MTLTextureUsageShaderRead,4) : hdr;
        nv12=buffer(f.frameBytes());
        rgba=buffer(size_t(f.width)*f.height*4);
    }

    void frame(const void* uniforms,size_t stride,int n,bool capture) {
        Command cb=[queue commandBuffer];
        require(cb!=nil,"No Metal command buffer");
        cb.label=[NSString stringWithFormat:@"Frame %d",n];
        auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
        auto attachment=pass.colorAttachments[0];
        attachment.texture=color;
        if (f.samples>1) attachment.resolveTexture=hdr;
        attachment.loadAction=MTLLoadActionClear;
        attachment.storeAction=f.samples>1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
        pass.depthAttachment.texture=depth;
        pass.depthAttachment.loadAction=MTLLoadActionClear;
        pass.depthAttachment.storeAction=MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth=0.0;
        auto enc=[cb renderCommandEncoderWithDescriptor:pass];
        require(enc!=nil,"Render encoder unavailable");
        [enc setVertexBytes:uniforms length:stride atIndex:0];
        if(background) {
            [enc setRenderPipelineState:background];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [enc setRenderPipelineState:surface];
        [enc setDepthStencilState:depthTest];
        size_t draws=0;
        for(const auto& b:batches) {
            [enc setVertexBuffer:b.vertices offset:0 atIndex:1];
            [enc setVertexBuffer:b.instances offset:0 atIndex:2];
            [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:b.indexCount
                indexType:MTLIndexTypeUInt32 indexBuffer:b.indices indexBufferOffset:0
                instanceCount:b.instanceCount];
            ++draws;
        }
        [enc endEncoding];

        if(prepare) {
            auto pre=[cb computeCommandEncoder];
            require(pre!=nil,"Preparation encoder unavailable");
            [pre setComputePipelineState:prepare];
            [pre setTexture:hdr atIndex:0];
            [pre setTexture:small atIndex:1];
            [pre dispatchThreads:MTLSizeMake(f.width/4,f.height/4,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
            [pre endEncoding];
        }
        auto post=[cb computeCommandEncoder];
        require(post!=nil,"Color encoder unavailable");
        [post setComputePipelineState:finishFrame];
        [post setTexture:hdr atIndex:0];
        [post setTexture:small atIndex:1];
        [post setBuffer:nv12 offset:0 atIndex:0];
        [post setBuffer:rgba offset:0 atIndex:1];
        const uint32_t save=capture;
        [post setBytes:&save length:sizeof(save) atIndex:2];
        [post dispatchThreads:MTLSizeMake(f.width/2,f.height/2,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
        [post endEncoding];

        [cb commit];
        [cb waitUntilCompleted];
        require(cb.status==MTLCommandBufferStatusCompleted,"GPU execution: "+errorText(cb.error));
        double start=cb.GPUStartTime, end=cb.GPUEndTime;
        require(std::isfinite(start) && std::isfinite(end) && start>0 && end>start,"Invalid GPU timestamps");
        printf("frame=%d completed=1 draws=%zu instances=%s start=%.9f end=%.9f gpu_ms=%.6f\n",
               n,draws,counts.c_str(),start,end,(end-start)*1000.);
    }
};

void render(const Job& job,const std::string& runName) { @autoreleasepool {
    auto begin=Clock::now();
    validate(job,runName);
    Take take(runName);
    Renderer gpu(job);
    const auto& f=job.format;
    Output raw(take.fd,"frames.nv12");
    size_t stride=job.uniforms.size/f.frames;
    int stills=0;
    for(int n=0;n<f.frames;++n) @autoreleasepool {
        bool save=std::binary_search(f.stills.begin(),f.stills.end(),n);
        gpu.frame(static_cast<const uint8_t*>(job.uniforms.data)+stride*n,stride,n,save);
        raw.append(gpu.nv12.contents,f.frameBytes());
        if(save) {saveStill(take.fd,n,gpu.rgba,f); ++stills;}
    }
    raw.finish();
    double ms=std::chrono::duration<double,std::milli>(Clock::now()-begin).count();
    printf("PASS frames=%d nv12_bytes=%zu stills=%d wall_ms=%.6f\n",
           f.frames,f.frameBytes()*f.frames,stills,ms);
}}
} // namespace film_toolkit
