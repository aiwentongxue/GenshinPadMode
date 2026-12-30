// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SceneLighting.h.
#import <Metal/Metal.h>
#import "FrameContext.h"

#ifdef __cplusplus
extern "C" {
#endif

BOOL MFXSceneLightingConfigure(NSString *root, id<MTLDevice> device);
BOOL MFXSceneLightingNeedsFrameTracking(void);
id<MTLRenderCommandEncoder> MFXSceneLightingObservePass(GPMWorldFrameContext *frame, id<MTLRenderCommandEncoder> encoder,
                                 MTLRenderPassDescriptor *pass, IMP newRenderEncoder);
void MFXSceneLightingObservePipeline(id<MTLRenderCommandEncoder> encoder, id<MTLRenderPipelineState> state);
void MFXSceneLightingReflectDeferred(id<MTLRenderPipelineState> state, MTLRenderPipelineReflection *reflection);
BOOL MFXSceneLightingTracksMaterialBindings(void);
void MFXSceneLightingObserveFragmentTexture(id<MTLRenderCommandEncoder> encoder, id<MTLTexture> texture, NSUInteger index);
MTLRenderPassDescriptor *MFXSceneLightingPreparePass(GPMWorldFrameContext *frame, MTLRenderPassDescriptor *pass);
BOOL MFXSceneLightingRetainsAttachments(id<MTLRenderCommandEncoder> encoder);
void MFXSceneLightingFinish(GPMWorldFrameContext *frame, id<MTLRenderCommandEncoder> encoder, IMP newRenderEncoder);

#ifdef __cplusplus
}
#endif
