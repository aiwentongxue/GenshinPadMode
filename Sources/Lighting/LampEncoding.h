// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/LampEncoding.h.
#pragma once

#import <Metal/Metal.h>
#import "SceneLightingConstants.h"

static inline id<MTLTexture> MFXNewLampField(id<MTLDevice> device) {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor new];
    desc.textureType = MTLTextureType3D;
    desc.pixelFormat = MTLPixelFormatRGBA16Float;
    desc.width = MFXLampFieldWidth;
    desc.height = MFXLampFieldHeight;
    desc.depth = MFXLampFieldDepth;
    desc.storageMode = MTLStorageModePrivate;
    desc.hazardTrackingMode = MTLHazardTrackingModeTracked;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> field = [device newTextureWithDescriptor:desc];
    field.label = @"Paimonia Emissive Fog";
    return field;
}

// Continue in the same serial encoder as measureFogLamps. Camera and
// measured patches remain bound at 0 and 2. One partition group owns the
// entire list. Each integration thread needs its own column in local memory.
static inline void MFXEncodeLampVolumes(id<MTLComputeCommandEncoder> compute,
                                        id<MTLComputePipelineState> resolve,
                                        id<MTLComputePipelineState> partition,
                                        id<MTLComputePipelineState> integrate,
                                        id<MTLBuffer> volumes, id<MTLTexture> field) {
    [compute setComputePipelineState:resolve];
    [compute setBuffer:volumes offset:0 atIndex:3];
    [compute dispatchThreads:MTLSizeMake(MFXLampCount, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [compute setComputePipelineState:partition];
    [compute dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(MFXLampWorkers, 1, 1)];
    [compute setComputePipelineState:integrate];
    [compute setTexture:field atIndex:5];
    [compute dispatchThreads:MTLSizeMake(MFXLampFieldWidth, MFXLampFieldHeight, 1)
           threadsPerThreadgroup:MTLSizeMake(MFXLampGroupWidth, MFXLampGroupHeight, 1)];
}

static inline void MFXDrawLampVolumes(id<MTLRenderCommandEncoder> render, id<MTLBuffer> volumes,
                                     id<MTLTexture> field) {
    [render setVertexBuffer:volumes offset:0 atIndex:1];
    [render setFragmentTexture:field atIndex:5];
    // The last instance composites the field only when count is nonzero.
    [render drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:MFXLampCount + 1];
}
