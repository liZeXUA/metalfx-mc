#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <simd/simd.h>
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <algorithm>
#include <atomic>
#include <vector>

// ============================================================================
// Embedded Metal Shaders (compiled once at runtime for zero external deps)
// ============================================================================
static NSString *const kMetalFXShaderSource = @R"(
#include <metal_stdlib>
using namespace metal;

struct QuadOut {
    float4 position [[position]];
    float2 uv;
};

vertex QuadOut fs_quad_vs(uint vid [[vertex_id]]) {
    // Full-screen triangle covering [-1, 1] x [-1, 1]
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    float2 uv[3] = {
        float2(0.0, 1.0),
        float2(2.0, 1.0),
        float2(0.0, -1.0)
    };
    QuadOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

struct BlitParams {
    uint flipY;
    uint linearFilter;
};

fragment float4 blit_copy_fs(
    QuadOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    constant BlitParams &params [[buffer(0)]]
) {
    float2 uv = in.uv;
    if (params.flipY != 0) {
        uv.y = 1.0 - uv.y;
    }
    constexpr sampler sLinear(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler sNearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    if (params.linearFilter != 0) {
        return srcTex.sample(sLinear, uv);
    } else {
        return srcTex.sample(sNearest, uv);
    }
}

struct DepthOut {
    float depth [[depth(any)]];
};

fragment DepthOut flip_depth_fs(
    QuadOut in [[stage_in]],
    depth2d<float> srcDepth [[texture(0)]]
) {
    // Flip Y from bottom-up Vulkan depth texture to top-down Metal depth texture
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    constexpr sampler sNearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    DepthOut out;
    out.depth = srcDepth.sample(sNearest, uv);
    return out;
}

struct MotionParams {
    float4x4 invCurrVP;   // inverse(currUnjitteredProj * currViewRot)
    float4x4 prevVP;      // prevUnjitteredProj * prevViewRot
    float4 deltaCamPos;   // xyz = currCamPos - prevCamPos (computed in double on CPU)
    uint width;
    uint height;
    uint resetHistory;
    uint pad;
};

kernel void compute_motion_cs(
    depth2d<float, access::read> depthTex [[texture(0)]],
    texture2d<half, access::write> motionTex [[texture(1)]],
    constant MotionParams &params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }
    if (params.resetHistory != 0) {
        motionTex.write(half4(0.0h, 0.0h, 0.0h, 0.0h), gid);
        return;
    }

    float w = float(params.width);
    float h = float(params.height);
    float2 currPx = float2(gid) + 0.5;
    float2 uv = currPx / float2(w, h);

    // Top-down Metal pixel -> Minecraft/OpenGL NDC (Y up, X right, Reverse-Z in [0, 1])
    float ndcX = uv.x * 2.0 - 1.0;
    float ndcY = 1.0 - uv.y * 2.0;
    float depth = depthTex.read(gid);

    float4 prevClip;
    if (depth <= 1e-6) {
        // Sky / far plane: pure rotation (no camera translation parallax)
        float4 farClip = float4(ndcX, ndcY, 0.5, 1.0);
        float4 viewRay = params.invCurrVP * farClip;
        float3 dir = viewRay.xyz / max(abs(viewRay.w), 1e-6);
        prevClip = params.prevVP * float4(dir, 0.0);
    } else {
        float4 currClip = float4(ndcX, ndcY, depth, 1.0);
        float4 posRelCurrH = params.invCurrVP * currClip;
        float invW = 1.0 / ((abs(posRelCurrH.w) < 1e-7) ? 1e-7 : posRelCurrH.w);
        float3 posRelCurr = posRelCurrH.xyz * invW;

        // Transform to previous frame's camera-relative coordinate system
        float3 posRelPrev = posRelCurr + params.deltaCamPos.xyz;
        prevClip = params.prevVP * float4(posRelPrev, 1.0);
    }

    float2 mv = float2(0.0, 0.0);
    if (prevClip.w > 1e-5) {
        float2 prevNdc = prevClip.xy / prevClip.w;
        float2 prevPx = float2(
            (prevNdc.x * 0.5 + 0.5) * w,
            (0.5 - prevNdc.y * 0.5) * h
        );
        // MetalFX convention: vector from current pixel to previous pixel position
        mv = prevPx - currPx;
        if (!isfinite(mv.x) || !isfinite(mv.y)) {
            mv = float2(0.0, 0.0);
        } else {
            float maxMv = max(w, h);
            mv = clamp(mv, float2(-maxMv), float2(maxMv));
        }
    }

    motionTex.write(half4(half(mv.x), half(mv.y), 0.0h, 0.0h), gid);
}
)";

// ============================================================================
// Context State
// ============================================================================
struct BlitParamsCPU {
    uint32_t flipY;
    uint32_t linearFilter;
};

struct MotionParamsCPU {
    simd_float4x4 invCurrVP;
    simd_float4x4 prevVP;
    simd_float4 deltaCamPos;
    uint32_t width;
    uint32_t height;
    uint32_t resetHistory;
    uint32_t pad;
};

static simd_float4x4 makeMatrixFromFloatArray(const float *m) {
    // JOML stores column-major float[16], identical to simd_float4x4 columns
    return simd_matrix(
        simd_make_float4(m[0],  m[1],  m[2],  m[3]),
        simd_make_float4(m[4],  m[5],  m[6],  m[7]),
        simd_make_float4(m[8],  m[9],  m[10], m[11]),
        simd_make_float4(m[12], m[13], m[14], m[15])
    );
}

struct MetalFXContext {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLSharedEvent> sharedEvent = nil;
    CAMetalLayer *metalLayer = nil;

    // Compiled pipelines
    id<MTLRenderPipelineState> blitToRGBA8Pipeline = nil;
    id<MTLRenderPipelineState> blitToBGRA8Pipeline = nil;
    id<MTLRenderPipelineState> flipDepthPipeline = nil;
    id<MTLComputePipelineState> motionComputePipeline = nil;

    // MetalFX objects
    id<MTLFXSpatialScaler> spatialScaler = nil;
    id<MTLFXTemporalScaler> temporalScaler = nil;
    id<MTLFXFrameInterpolator> fiCoupled = nil;
    id<MTLFXFrameInterpolator> fiStandalone = nil;

    // Capabilities
    bool spatialSupported = false;
    bool temporalSupported = false;
    bool frameInterpSupported = false;

    // Dimensions of current allocated MetalFX resources
    uint32_t inW = 0, inH = 0;
    uint32_t outW = 0, outH = 0;
    bool displaySync = true;

    // Private textures
    id<MTLTexture> worldColorTopDown = nil;
    id<MTLTexture> worldDepthTopDown = nil;
    id<MTLTexture> motionTopDown = nil;
    id<MTLTexture> upscaledWorldTopDown[2] = {nil, nil};
    id<MTLTexture> compositedTopDown = nil;
    id<MTLTexture> interpOutputTopDown = nil;

    int currSlot = 0;
    bool hasPrevWorld = false;
    bool lastUsedTemporal = false;
    int lastUpscaleMode = 0;

    // Pacing & Telemetry
    double lastRealFrameTime = 0.0;
    double lastPresentEndTime = 0.0;
    double smoothedRenderWorkDt = 1.0 / 60.0;
    double displayRefreshPeriod = 1.0 / 60.0;
    double fpsWindowStart = 0.0;
    uint32_t presentedInWindow = 0;
    uint32_t realInWindow = 0;
    float measuredPresentedFps = 0.0f;
    float measuredRealFps = 0.0f;
    uint64_t totalInterpolatedFrames = 0;
    bool lastFrameInterpolated = false;

    void releaseScalersAndTextures() {
        spatialScaler = nil;
        temporalScaler = nil;
        fiCoupled = nil;
        fiStandalone = nil;
        worldColorTopDown = nil;
        worldDepthTopDown = nil;
        motionTopDown = nil;
        upscaledWorldTopDown[0] = nil;
        upscaledWorldTopDown[1] = nil;
        compositedTopDown = nil;
        interpOutputTopDown = nil;
        inW = inH = outW = outH = 0;
        hasPrevWorld = false;
        currSlot = 0;
    }

    bool initPipelines() {
        NSError *err = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:kMetalFXShaderSource options:nil error:&err];
        if (!lib) {
            NSLog(@"[MetalFX-MC] Failed to compile Metal shaders: %@", err);
            return false;
        }
        id<MTLFunction> vs = [lib newFunctionWithName:@"fs_quad_vs"];
        id<MTLFunction> blitFs = [lib newFunctionWithName:@"blit_copy_fs"];
        id<MTLFunction> depthFs = [lib newFunctionWithName:@"flip_depth_fs"];
        id<MTLFunction> motionCs = [lib newFunctionWithName:@"compute_motion_cs"];

        MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
        rpd.vertexFunction = vs;
        rpd.fragmentFunction = blitFs;
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        blitToRGBA8Pipeline = [device newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!blitToRGBA8Pipeline) {
            NSLog(@"[MetalFX-MC] blitToRGBA8Pipeline failed: %@", err);
            return false;
        }

        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        blitToBGRA8Pipeline = [device newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!blitToBGRA8Pipeline) {
            NSLog(@"[MetalFX-MC] blitToBGRA8Pipeline failed: %@", err);
            return false;
        }

        MTLRenderPipelineDescriptor *dpd = [MTLRenderPipelineDescriptor new];
        dpd.vertexFunction = vs;
        dpd.fragmentFunction = depthFs;
        dpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        flipDepthPipeline = [device newRenderPipelineStateWithDescriptor:dpd error:&err];
        if (!flipDepthPipeline) {
            NSLog(@"[MetalFX-MC] flipDepthPipeline failed: %@", err);
            return false;
        }

        motionComputePipeline = [device newComputePipelineStateWithFunction:motionCs error:&err];
        if (!motionComputePipeline) {
            NSLog(@"[MetalFX-MC] motionComputePipeline failed: %@", err);
            return false;
        }

        spatialSupported = [MTLFXSpatialScalerDescriptor supportsDevice:device];
        temporalSupported = [MTLFXTemporalScalerDescriptor supportsDevice:device];
        if (@available(macOS 26.0, *)) {
            frameInterpSupported = [MTLFXFrameInterpolatorDescriptor supportsDevice:device];
        }

        NSLog(@"[MetalFX-MC] Initialized on GPU '%@' | Spatial=%d Temporal=%d FrameInterp=%d",
              device.name, spatialSupported, temporalSupported, frameInterpSupported);
        return true;
    }

    bool ensureResources(uint32_t newInW, uint32_t newInH, uint32_t newOutW, uint32_t newOutH) {
        if (newInW < 16 || newInH < 16 || newOutW < 16 || newOutH < 16) return false;
        if (inW == newInW && inH == newInH && outW == newOutW && outH == newOutH &&
            worldColorTopDown != nil && upscaledWorldTopDown[0] != nil) {
            return true;
        }

        releaseScalersAndTextures();
        inW = newInW;
        inH = newInH;
        outW = newOutW;
        outH = newOutH;

        auto makeTex = [&](MTLPixelFormat fmt, uint32_t w, uint32_t h, MTLTextureUsage usage) -> id<MTLTexture> {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = usage;
            return [device newTextureWithDescriptor:d];
        };

        MTLTextureUsage rwRT = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
        worldColorTopDown       = makeTex(MTLPixelFormatRGBA8Unorm,  inW,  inH,  MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
        worldDepthTopDown       = makeTex(MTLPixelFormatDepth32Float, inW, inH,  MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
        motionTopDown           = makeTex(MTLPixelFormatRG16Float,   inW,  inH,  MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        upscaledWorldTopDown[0] = makeTex(MTLPixelFormatRGBA8Unorm,  outW, outH, rwRT);
        upscaledWorldTopDown[1] = makeTex(MTLPixelFormatRGBA8Unorm,  outW, outH, rwRT);
        compositedTopDown       = makeTex(MTLPixelFormatRGBA8Unorm,  outW, outH, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
        interpOutputTopDown     = makeTex(MTLPixelFormatRGBA8Unorm,  outW, outH, rwRT);

        // Spatial Scaler (valid when out >= in)
        if (spatialSupported && outW >= inW && outH >= inH) {
            MTLFXSpatialScalerDescriptor *sd = [MTLFXSpatialScalerDescriptor new];
            sd.colorTextureFormat = MTLPixelFormatRGBA8Unorm;
            sd.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
            sd.inputWidth = inW;
            sd.inputHeight = inH;
            sd.outputWidth = outW;
            sd.outputHeight = outH;
            sd.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            spatialScaler = [sd newSpatialScalerWithDevice:device];
        }

        // Temporal Scaler (supports 1.0x to 3.0x on M1)
        if (temporalSupported && outW >= inW && outH >= inH) {
            float maxScale = [MTLFXTemporalScalerDescriptor supportedInputContentMaxScaleForDevice:device];
            float sx = (float)outW / (float)inW;
            float sy = (float)outH / (float)inH;
            if (sx <= maxScale && sy <= maxScale) {
                MTLFXTemporalScalerDescriptor *td = [MTLFXTemporalScalerDescriptor new];
                td.colorTextureFormat = MTLPixelFormatRGBA8Unorm;
                td.depthTextureFormat = MTLPixelFormatDepth32Float;
                td.motionTextureFormat = MTLPixelFormatRG16Float;
                td.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
                td.inputWidth = inW;
                td.inputHeight = inH;
                td.outputWidth = outW;
                td.outputHeight = outH;
                td.autoExposureEnabled = NO;
                temporalScaler = [td newTemporalScalerWithDevice:device];
            }
        }

        // Frame Interpolators (macOS 26.0+)
        if (@available(macOS 26.0, *)) {
            if (frameInterpSupported) {
                if (temporalScaler != nil) {
                    MTLFXFrameInterpolatorDescriptor *fid = [MTLFXFrameInterpolatorDescriptor new];
                    fid.colorTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.depthTextureFormat = MTLPixelFormatDepth32Float;
                    fid.motionTextureFormat = MTLPixelFormatRG16Float;
                    fid.uiTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.inputWidth = inW;
                    fid.inputHeight = inH;
                    fid.outputWidth = outW;
                    fid.outputHeight = outH;
                    fid.scaler = temporalScaler;
                    fiCoupled = [fid newFrameInterpolatorWithDevice:device];
                }
                {
                    MTLFXFrameInterpolatorDescriptor *fid = [MTLFXFrameInterpolatorDescriptor new];
                    fid.colorTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.depthTextureFormat = MTLPixelFormatDepth32Float;
                    fid.motionTextureFormat = MTLPixelFormatRG16Float;
                    fid.uiTextureFormat = MTLPixelFormatRGBA8Unorm;
                    fid.inputWidth = inW;
                    fid.inputHeight = inH;
                    fid.outputWidth = outW;
                    fid.outputHeight = outH;
                    fiStandalone = [fid newFrameInterpolatorWithDevice:device];
                }
            }
        }

        NSLog(@"[MetalFX-MC] Allocated resources %ux%u -> %ux%u | spatial=%d temporal=%d fiCoupled=%d fiStandalone=%d",
              inW, inH, outW, outH,
              spatialScaler != nil, temporalScaler != nil,
              fiCoupled != nil, fiStandalone != nil);
        return true;
    }

    void encodeBlit(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst, bool flipY, bool linear, bool dstIsBGRA) {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = dst;
        rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:(dstIsBGRA ? blitToBGRA8Pipeline : blitToRGBA8Pipeline)];
        [enc setFragmentTexture:src atIndex:0];
        BlitParamsCPU p = { flipY ? 1u : 0u, linear ? 1u : 0u };
        [enc setFragmentBytes:&p length:sizeof(p) atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
    }

    void encodeDepthFlip(id<MTLCommandBuffer> cb, id<MTLTexture> srcDepth, id<MTLTexture> dstDepth) {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.depthAttachment.texture = dstDepth;
        rp.depthAttachment.loadAction = MTLLoadActionDontCare;
        rp.depthAttachment.storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:flipDepthPipeline];
        [enc setFragmentTexture:srcDepth atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
    }

    // Debug-only helper: saves a Private RGBA8Unorm Metal texture to PNG when METALFX_CAPTURE_DIR is set
    void saveTextureToPNG(id<MTLTexture> tex, NSString *filePath) {
        if (!tex || tex.pixelFormat != MTLPixelFormatRGBA8Unorm) return;
        NSUInteger w = tex.width, h = tex.height;
        NSUInteger bytesPerRow = w * 4;
        id<MTLBuffer> readback = [device newBufferWithLength:bytesPerRow * h options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:tex
                  sourceSlice:0 sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(w, h, 1)
                     toBuffer:readback
            destinationOffset:0
       destinationBytesPerRow:bytesPerRow
     destinationBytesPerImage:bytesPerRow * h];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];

        // Force alpha=255 for clean PNG viewing
        std::vector<uint8_t> pixels(bytesPerRow * h);
        memcpy(pixels.data(), readback.contents, pixels.size());
        for (size_t i = 3; i < pixels.size(); i += 4) pixels[i] = 255;

        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(pixels.data(), w, h, 8, bytesPerRow, cs,
                                                 (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
        CGImageRef img = CGBitmapContextCreateImage(ctx);
        NSURL *url = [NSURL fileURLWithPath:filePath];
        CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                     (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
        if (dest && img) {
            CGImageDestinationAddImage(dest, img, NULL);
            CGImageDestinationFinalize(dest);
        }
        if (dest) CFRelease(dest);
        if (img) CGImageRelease(img);
        if (ctx) CGContextRelease(ctx);
        if (cs) CGColorSpaceRelease(cs);
    }
};

static MetalFXContext *gCtx = nullptr;

// ============================================================================
// JNI Entry Points (com.metalfx.mc.MetalFXNative)
// ============================================================================
extern "C" {

JNIEXPORT jboolean JNICALL Java_com_metalfx_mc_MetalFXNative_nativeInit(
    JNIEnv *env, jclass cls,
    jlong mtlDevicePtr, jlong mtlQueuePtr, jlong mtlSharedEventPtr
) {
    @autoreleasepool {
        if (gCtx) {
            gCtx->releaseScalersAndTextures();
            delete gCtx;
            gCtx = nullptr;
        }
        if (mtlDevicePtr == 0 || mtlQueuePtr == 0) {
            NSLog(@"[MetalFX-MC] nativeInit called with null Metal device or queue");
            return JNI_FALSE;
        }
        gCtx = new MetalFXContext();
        gCtx->device = (__bridge id<MTLDevice>)(void *)mtlDevicePtr;
        gCtx->queue = (__bridge id<MTLCommandQueue>)(void *)mtlQueuePtr;
        if (mtlSharedEventPtr != 0) {
            gCtx->sharedEvent = (__bridge id<MTLSharedEvent>)(void *)mtlSharedEventPtr;
        }
        if (!gCtx->initPipelines()) {
            delete gCtx;
            gCtx = nullptr;
            return JNI_FALSE;
        }
        return JNI_TRUE;
    }
}

JNIEXPORT void JNICALL Java_com_metalfx_mc_MetalFXNative_nativeShutdown(JNIEnv *env, jclass cls) {
    @autoreleasepool {
        if (gCtx) {
            gCtx->releaseScalersAndTextures();
            gCtx->metalLayer = nil;
            gCtx->sharedEvent = nil;
            gCtx->queue = nil;
            gCtx->device = nil;
            delete gCtx;
            gCtx = nullptr;
        }
    }
}

JNIEXPORT jint JNICALL Java_com_metalfx_mc_MetalFXNative_nativeGetCapabilities(JNIEnv *env, jclass cls) {
    if (!gCtx) return 0;
    int caps = 0;
    if (gCtx->spatialSupported) caps |= 1;
    if (gCtx->temporalSupported) caps |= 2;
    if (gCtx->frameInterpSupported) caps |= 4;
    return caps;
}

JNIEXPORT jstring JNICALL Java_com_metalfx_mc_MetalFXNative_nativeGetDeviceName(JNIEnv *env, jclass cls) {
    @autoreleasepool {
        if (!gCtx || !gCtx->device) return env->NewStringUTF("Unknown");
        return env->NewStringUTF([gCtx->device.name UTF8String]);
    }
}

JNIEXPORT jboolean JNICALL Java_com_metalfx_mc_MetalFXNative_nativeConfigureSurface(
    JNIEnv *env, jclass cls,
    jlong caMetalLayerPtr, jint width, jint height, jboolean vsync
) {
    @autoreleasepool {
        if (!gCtx || !gCtx->device || caMetalLayerPtr == 0 || width <= 0 || height <= 0) {
            return JNI_FALSE;
        }
        CAMetalLayer *layer = (__bridge CAMetalLayer *)(void *)caMetalLayerPtr;
        gCtx->metalLayer = layer;
        gCtx->displaySync = (vsync == JNI_TRUE);

        void (^configureBlock)(void) = ^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            layer.device = gCtx->device;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly = YES;
            layer.drawableSize = CGSizeMake((CGFloat)width, (CGFloat)height);
            layer.maximumDrawableCount = 3;
            layer.allowsNextDrawableTimeout = YES;
            layer.displaySyncEnabled = (vsync == JNI_TRUE);
            [CATransaction commit];
        };

        if ([NSThread isMainThread]) {
            configureBlock();
        } else {
            dispatch_sync(dispatch_get_main_queue(), configureBlock);
        }

        // Query display refresh period cleanly on configure
        CGDirectDisplayID mainDisp = CGMainDisplayID();
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(mainDisp);
        if (mode) {
            double hz = CGDisplayModeGetRefreshRate(mode);
            CGDisplayModeRelease(mode);
            gCtx->displayRefreshPeriod = (hz >= 24.0 && hz <= 480.0) ? (1.0 / hz) : (1.0 / 60.0);
        }

        // History invalidation on resize
        if (gCtx->outW != (uint32_t)width || gCtx->outH != (uint32_t)height) {
            gCtx->hasPrevWorld = false;
        }
        return JNI_TRUE;
    }
}

// Upscale modes: 0 = OFF (bilinear), 1 = SPATIAL, 2 = TEMPORAL
JNIEXPORT jboolean JNICALL Java_com_metalfx_mc_MetalFXNative_nativeUpscaleWorld(
    JNIEnv *env, jclass cls,
    jlong vkWorldColorTexPtr,
    jlong vkWorldDepthTexPtr,
    jlong vkMainColorTexPtr,
    jint inW, jint inH,
    jint outW, jint outH,
    jint upscaleMode,
    jboolean needMotionForFG,
    jfloat jitterX, jfloat jitterY,
    jboolean resetHistory,
    jfloatArray invCurrVPArr,
    jfloatArray prevVPArr,
    jfloat deltaCamX, jfloat deltaCamY, jfloat deltaCamZ,
    jlong waitEventValue,
    jlong signalEventValue
) {
    @autoreleasepool {
        if (!gCtx || !gCtx->queue || vkWorldColorTexPtr == 0 || vkMainColorTexPtr == 0) {
            return JNI_FALSE;
        }

        id<MTLTexture> vkWorldColor = (__bridge id<MTLTexture>)(void *)vkWorldColorTexPtr;
        id<MTLTexture> vkWorldDepth = (vkWorldDepthTexPtr != 0) ? (__bridge id<MTLTexture>)(void *)vkWorldDepthTexPtr : nil;
        id<MTLTexture> vkMainColor  = (__bridge id<MTLTexture>)(void *)vkMainColorTexPtr;

        uint32_t actualInW  = (uint32_t)vkWorldColor.width;
        uint32_t actualInH  = (uint32_t)vkWorldColor.height;
        uint32_t actualOutW = (uint32_t)vkMainColor.width;
        uint32_t actualOutH = (uint32_t)vkMainColor.height;

        if (!gCtx->ensureResources(actualInW, actualInH, actualOutW, actualOutH)) {
            return JNI_FALSE;
        }

        id<MTLCommandBuffer> cb = [gCtx->queue commandBuffer];
        cb.label = @"MetalFX_UpscaleWorld";

        if (gCtx->sharedEvent != nil && waitEventValue > 0) {
            [cb encodeWaitForEvent:gCtx->sharedEvent value:(uint64_t)waitEventValue];
        }

        // 1. Flip Vulkan bottom-up world color -> top-down Metal color
        gCtx->encodeBlit(cb, vkWorldColor, gCtx->worldColorTopDown, true, false, false);

        bool runTemporal = (upscaleMode == 2 && gCtx->temporalScaler != nil && vkWorldDepth != nil);
        bool runSpatial  = (upscaleMode == 1 && gCtx->spatialScaler != nil);
        bool needDepthAndMotion = (runTemporal || (needMotionForFG == JNI_TRUE && gCtx->frameInterpSupported)) && (vkWorldDepth != nil);

        // 2. Flip depth & compute camera motion vectors if needed by Temporal Scaler or Frame Interpolator
        if (needDepthAndMotion) {
            gCtx->encodeDepthFlip(cb, vkWorldDepth, gCtx->worldDepthTopDown);

            MotionParamsCPU mp;
            memset(&mp, 0, sizeof(mp));
            bool validMats = (invCurrVPArr != nullptr && prevVPArr != nullptr);
            if (validMats) {
                jfloat invM[16], prevM[16];
                env->GetFloatArrayRegion(invCurrVPArr, 0, 16, invM);
                env->GetFloatArrayRegion(prevVPArr, 0, 16, prevM);
                mp.invCurrVP = makeMatrixFromFloatArray(invM);
                mp.prevVP    = makeMatrixFromFloatArray(prevM);
            } else {
                mp.invCurrVP = matrix_identity_float4x4;
                mp.prevVP    = matrix_identity_float4x4;
            }
            mp.deltaCamPos = simd_make_float4(deltaCamX, deltaCamY, deltaCamZ, 0.0f);
            mp.width = actualInW;
            mp.height = actualInH;
            mp.resetHistory = (resetHistory == JNI_TRUE || !gCtx->hasPrevWorld || !validMats) ? 1u : 0u;

            id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
            [ce setComputePipelineState:gCtx->motionComputePipeline];
            [ce setTexture:gCtx->worldDepthTopDown atIndex:0];
            [ce setTexture:gCtx->motionTopDown atIndex:1];
            [ce setBytes:&mp length:sizeof(mp) atIndex:0];
            MTLSize tg = MTLSizeMake(16, 16, 1);
            MTLSize grid = MTLSizeMake(actualInW, actualInH, 1);
            [ce dispatchThreads:grid threadsPerThreadgroup:tg];
            [ce endEncoding];
        }

        // 3. Encode Upscaler -> upscaledWorldTopDown[currSlot]
        id<MTLTexture> dstUpscaled = gCtx->upscaledWorldTopDown[gCtx->currSlot];
        bool modeChanged = (gCtx->lastUpscaleMode != upscaleMode);
        gCtx->lastUpscaleMode = upscaleMode;

        if (runTemporal) {
            id<MTLFXTemporalScaler> ts = gCtx->temporalScaler;
            ts.colorTexture = gCtx->worldColorTopDown;
            ts.depthTexture = gCtx->worldDepthTopDown;
            ts.motionTexture = gCtx->motionTopDown;
            ts.outputTexture = dstUpscaled;
            ts.inputContentWidth = actualInW;
            ts.inputContentHeight = actualInH;
            ts.jitterOffsetX = jitterX;
            ts.jitterOffsetY = jitterY;
            ts.motionVectorScaleX = 1.0f;
            ts.motionVectorScaleY = 1.0f;
            ts.depthReversed = YES;
            ts.reset = (resetHistory == JNI_TRUE || modeChanged || !gCtx->hasPrevWorld);
            [ts encodeToCommandBuffer:cb];
            gCtx->lastUsedTemporal = true;
        } else if (runSpatial && (actualOutW > actualInW || actualOutH > actualInH)) {
            id<MTLFXSpatialScaler> ss = gCtx->spatialScaler;
            ss.colorTexture = gCtx->worldColorTopDown;
            ss.outputTexture = dstUpscaled;
            ss.inputContentWidth = actualInW;
            ss.inputContentHeight = actualInH;
            [ss encodeToCommandBuffer:cb];
            gCtx->lastUsedTemporal = false;
        } else {
            // Native 1:1 or fallback bilinear copy
            gCtx->encodeBlit(cb, gCtx->worldColorTopDown, dstUpscaled, false, true, false);
            gCtx->lastUsedTemporal = false;
        }

        // 4. Write upscaled world back into Minecraft's mainRenderTarget (bottom-up) so GuiRenderer draws crisp HUD on top
        gCtx->encodeBlit(cb, dstUpscaled, vkMainColor, true, false, false);

        if (gCtx->sharedEvent != nil && signalEventValue > 0) {
            [cb encodeSignalEvent:gCtx->sharedEvent value:(uint64_t)signalEventValue];
        }

        [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            if (completed.error != nil) {
                NSLog(@"[MetalFX-MC] GPU Upscale error: %@", completed.error);
            }
        }];
        [cb commit];
        return JNI_TRUE;
    }
}

JNIEXPORT jboolean JNICALL Java_com_metalfx_mc_MetalFXNative_nativePresentFrame(
    JNIEnv *env, jclass cls,
    jlong vkMainColorTexPtr,
    jboolean worldRenderedThisFrame,
    jboolean frameGenEnabled,
    jboolean resetHistory,
    jfloat jitterX, jfloat jitterY,
    jfloat nearPlane, jfloat farPlane,
    jfloat fovDeg, jfloat aspectRatio,
    jlong waitEventValue
) {
    @autoreleasepool {
        if (!gCtx || !gCtx->queue || !gCtx->metalLayer || vkMainColorTexPtr == 0) {
            return JNI_FALSE;
        }

        id<MTLTexture> vkMainColor = (__bridge id<MTLTexture>)(void *)vkMainColorTexPtr;
        uint32_t outW = (uint32_t)vkMainColor.width;
        uint32_t outH = (uint32_t)vkMainColor.height;

        // Track actual render work duration (EXCLUDING nextDrawable/VSync waits to prevent pacing feedback lock!)
        double now = CACurrentMediaTime();
        double rawDt = (gCtx->lastRealFrameTime > 0.0) ? (now - gCtx->lastRealFrameTime) : (1.0 / 60.0);
        if (gCtx->lastPresentEndTime > 0.0) {
            double workDt = now - gCtx->lastPresentEndTime;
            if (workDt > 0.0005 && workDt < 0.25) {
                gCtx->smoothedRenderWorkDt = gCtx->smoothedRenderWorkDt * 0.85 + workDt * 0.15;
            }
        }
        gCtx->lastRealFrameTime = now;

        if (gCtx->fpsWindowStart <= 0.0) {
            gCtx->fpsWindowStart = now;
        }
        gCtx->realInWindow++;

        // Ensure compositedTopDown matches current mainRenderTarget size
        if (gCtx->compositedTopDown == nil ||
            gCtx->compositedTopDown.width != outW ||
            gCtx->compositedTopDown.height != outH) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:outW height:outH mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            gCtx->compositedTopDown = [gCtx->device newTextureWithDescriptor:d];
            gCtx->hasPrevWorld = false;
        }

        bool canInterpolate = false;
        if (@available(macOS 26.0, *)) {
            if (frameGenEnabled == JNI_TRUE &&
                worldRenderedThisFrame == JNI_TRUE &&
                resetHistory == JNI_FALSE &&
                gCtx->frameInterpSupported &&
                gCtx->hasPrevWorld &&
                gCtx->outW == outW && gCtx->outH == outH &&
                gCtx->worldDepthTopDown != nil &&
                gCtx->motionTopDown != nil &&
                gCtx->upscaledWorldTopDown[0] != nil &&
                gCtx->upscaledWorldTopDown[1] != nil &&
                gCtx->interpOutputTopDown != nil) {
                id<MTLFXFrameInterpolator> fi = gCtx->lastUsedTemporal ? gCtx->fiCoupled : gCtx->fiStandalone;
                if (!fi) fi = gCtx->fiStandalone;
                canInterpolate = (fi != nil);
            }
        }

        // First command buffer: wait on Vulkan GUI finish, flip composited frame to top-down
        id<MTLCommandBuffer> cb1 = [gCtx->queue commandBuffer];
        cb1.label = @"MetalFX_Present_1";
        if (gCtx->sharedEvent != nil && waitEventValue > 0) {
            [cb1 encodeWaitForEvent:gCtx->sharedEvent value:(uint64_t)waitEventValue];
        }
        gCtx->encodeBlit(cb1, vkMainColor, gCtx->compositedTopDown, true, false, false);

        gCtx->lastFrameInterpolated = false;

        if (canInterpolate) {
            if (@available(macOS 26.0, *)) {
                id<MTLFXFrameInterpolator> fi = gCtx->lastUsedTemporal ? gCtx->fiCoupled : gCtx->fiStandalone;
                if (!fi) fi = gCtx->fiStandalone;

                int currSlot = gCtx->currSlot;
                int prevSlot = currSlot ^ 1;

                fi.colorTexture = gCtx->upscaledWorldTopDown[currSlot];
                fi.prevColorTexture = gCtx->upscaledWorldTopDown[prevSlot];
                fi.depthTexture = gCtx->worldDepthTopDown;
                fi.motionTexture = gCtx->motionTopDown;
                fi.uiTexture = gCtx->compositedTopDown;
                fi.uiTextureComposited = YES;
                fi.outputTexture = gCtx->interpOutputTopDown;
                fi.motionVectorScaleX = 1.0f;
                fi.motionVectorScaleY = 1.0f;
                fi.jitterOffsetX = gCtx->lastUsedTemporal ? jitterX : 0.0f;
                fi.jitterOffsetY = gCtx->lastUsedTemporal ? jitterY : 0.0f;
                fi.deltaTime = (float)std::clamp(rawDt, 0.002, 0.1);
                fi.nearPlane = (nearPlane > 0.001f) ? nearPlane : 0.05f;
                fi.farPlane = (farPlane > 1.0f) ? farPlane : 256.0f;
                fi.fieldOfView = (fovDeg > 5.0f && fovDeg < 175.0f) ? fovDeg : 70.0f;
                fi.aspectRatio = (aspectRatio > 0.1f) ? aspectRatio : ((float)outW / (float)outH);
                fi.depthReversed = YES;
                fi.shouldResetHistory = NO;

                [fi encodeToCommandBuffer:cb1];

                // 1) Present interpolated frame immediately
                id<CAMetalDrawable> drawableInterp = [gCtx->metalLayer nextDrawable];
                if (drawableInterp != nil) {
                    gCtx->encodeBlit(cb1, gCtx->interpOutputTopDown, drawableInterp.texture, false, false, true);
                    [cb1 presentDrawable:drawableInterp];
                    gCtx->presentedInWindow++;
                    gCtx->totalInterpolatedFrames++;
                    gCtx->lastFrameInterpolated = true;
                }
                [cb1 addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                    if (completed.error != nil) {
                        NSLog(@"[MetalFX-MC] GPU FrameInterp error: %@", completed.error);
                    }
                }];
                [cb1 commit];

                // 2) Present real frame asynchronously after half the real frame duration
                id<CAMetalDrawable> drawableReal = [gCtx->metalLayer nextDrawable];
                if (drawableReal != nil) {
                    id<MTLCommandBuffer> cb2 = [gCtx->queue commandBuffer];
                    cb2.label = @"MetalFX_Present_Real";
                    gCtx->encodeBlit(cb2, gCtx->compositedTopDown, drawableReal.texture, false, false, true);

                    // Feedback-free pacing:
                    // When VSync is ON and actual render work fits inside 2 VSync slots (e.g. <= 33ms on 60Hz),
                    // presentDrawable: naturally places interp on VSync k and real on VSync k+1 (full 60 FPS lock!).
                    // Only apply afterMinimumDuration when render work genuinely exceeds 2.2 VSync periods.
                    double vsyncT = gCtx->displayRefreshPeriod;
                    if (gCtx->displaySync) {
                        if (gCtx->smoothedRenderWorkDt > vsyncT * 2.2) {
                            double halfDur = std::clamp(gCtx->smoothedRenderWorkDt * 0.45, vsyncT * 0.9, 0.055);
                            [cb2 presentDrawable:drawableReal afterMinimumDuration:halfDur];
                        } else {
                            [cb2 presentDrawable:drawableReal];
                        }
                    } else {
                        double halfDur = std::clamp(gCtx->smoothedRenderWorkDt * 0.45, 0.001, 0.045);
                        [cb2 presentDrawable:drawableReal afterMinimumDuration:halfDur];
                    }
                    [cb2 addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                        if (completed.error != nil) {
                            NSLog(@"[MetalFX-MC] GPU PresentReal error: %@", completed.error);
                        }
                    }];
                    [cb2 commit];
                    gCtx->presentedInWindow++;
                }

                // Optional debug visual capture (only when METALFX_CAPTURE_DIR env var is set)
                const char *capDir = getenv("METALFX_CAPTURE_DIR");
                if (capDir && capDir[0] != '\0' && gCtx->totalInterpolatedFrames == 25) {
                    NSString *dir = [NSString stringWithUTF8String:capDir];
                    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
                    gCtx->saveTextureToPNG(gCtx->worldColorTopDown, [dir stringByAppendingPathComponent:@"01_world_input.png"]);
                    gCtx->saveTextureToPNG(gCtx->upscaledWorldTopDown[currSlot], [dir stringByAppendingPathComponent:@"02_upscaled_world.png"]);
                    gCtx->saveTextureToPNG(gCtx->compositedTopDown, [dir stringByAppendingPathComponent:@"03_composited_real.png"]);
                    gCtx->saveTextureToPNG(gCtx->interpOutputTopDown, [dir stringByAppendingPathComponent:@"04_interpolated.png"]);
                    NSLog(@"[MetalFX-MC] Saved visual verification frames to %@", dir);
                }
            }
        } else {
            // Single frame presentation (FG off / menu / first frame)
            id<CAMetalDrawable> drawableReal = [gCtx->metalLayer nextDrawable];
            if (drawableReal != nil) {
                gCtx->encodeBlit(cb1, gCtx->compositedTopDown, drawableReal.texture, false, false, true);
                [cb1 presentDrawable:drawableReal];
                gCtx->presentedInWindow++;
            }
            [cb1 addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                if (completed.error != nil) {
                    NSLog(@"[MetalFX-MC] GPU PresentSingle error: %@", completed.error);
                }
            }];
            [cb1 commit];
        }

        gCtx->lastPresentEndTime = CACurrentMediaTime();

        // Advance ping-pong slot for next frame's prevColorTexture
        if (worldRenderedThisFrame == JNI_TRUE && gCtx->outW == outW && gCtx->outH == outH) {
            gCtx->hasPrevWorld = true;
            gCtx->currSlot ^= 1;
        } else {
            gCtx->hasPrevWorld = false;
        }

        // Update 0.5-second FPS telemetry
        double elapsed = now - gCtx->fpsWindowStart;
        if (elapsed >= 0.5) {
            gCtx->measuredRealFps = (float)(gCtx->realInWindow / elapsed);
            gCtx->measuredPresentedFps = (float)(gCtx->presentedInWindow / elapsed);
            static int telemetryLogCount = 0;
            const char *benchEnv = getenv("METALFX_BENCH");
            bool benchMode = (benchEnv != nullptr && benchEnv[0] == '1');
            if (benchMode || (gCtx->lastFrameInterpolated && telemetryLogCount < 3)) {
                telemetryLogCount++;
                NSLog(@"[MetalFX-MC] Telemetry #%d: %ux%u -> %ux%u | Real=%.1f FPS -> Presented=%.1f FPS | Interp=%d TotalInterp=%llu",
                      telemetryLogCount, gCtx->inW, gCtx->inH, gCtx->outW, gCtx->outH,
                      gCtx->measuredRealFps, gCtx->measuredPresentedFps,
                      gCtx->lastFrameInterpolated ? 1 : 0, gCtx->totalInterpolatedFrames);
            }
            gCtx->realInWindow = 0;
            gCtx->presentedInWindow = 0;
            gCtx->fpsWindowStart = now;
        }

        return JNI_TRUE;
    }
}

JNIEXPORT jfloat JNICALL Java_com_metalfx_mc_MetalFXNative_nativeGetRealFps(JNIEnv *env, jclass cls) {
    return gCtx ? gCtx->measuredRealFps : 0.0f;
}

JNIEXPORT jfloat JNICALL Java_com_metalfx_mc_MetalFXNative_nativeGetPresentedFps(JNIEnv *env, jclass cls) {
    return gCtx ? gCtx->measuredPresentedFps : 0.0f;
}

JNIEXPORT jboolean JNICALL Java_com_metalfx_mc_MetalFXNative_nativeWasLastFrameInterpolated(JNIEnv *env, jclass cls) {
    return (gCtx && gCtx->lastFrameInterpolated) ? JNI_TRUE : JNI_FALSE;
}

} // extern "C"
