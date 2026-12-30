// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SubsurfaceMaterials.h.
#import <Metal/Metal.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef id<MTLRenderCommandEncoder> (^MFXMaskEncoderFactory)(MTLRenderPassDescriptor *);
typedef void (^MFXMaskFinished)(id<MTLTexture>);
BOOL MFXSubsurfacePrepare(id<MTLLibrary> library);
BOOL MFXSubsurfaceCandidate(MTLRenderPipelineDescriptor *descriptor);
void MFXSubsurfaceReflect(id<MTLRenderPipelineState> pipeline, MTLRenderPipelineDescriptor *descriptor,
                          MTLRenderPipelineReflection *reflection);
id<MTLRenderCommandEncoder> MFXSubsurfaceRecord(id<MTLRenderCommandEncoder> encoder, id<MTLTexture> depth,
                                                MFXMaskEncoderFactory makeEncoder, MFXMaskFinished finish);

#ifdef __cplusplus
}
#endif
