// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/FrameContext.h.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#ifdef __cplusplus
extern "C" {
#endif

NS_ASSUME_NONNULL_BEGIN

// Records only work observed on the same Metal command buffer. A matching
// size, format, or label is never treated as proof that a texture is current.
@interface GPMWorldFrameContext : NSObject
@property (nonatomic, readonly) uint64_t identifier;
@property (nonatomic, readonly, weak, nullable) id<MTLCommandBuffer> commandBuffer;

- (void)beginRenderEncoder:(id<MTLRenderCommandEncoder>)encoder
               descriptor:(MTLRenderPassDescriptor *)descriptor;
- (void)endRenderEncoder:(id<MTLRenderCommandEncoder>)encoder;
- (void)setColorStoreAction:(MTLStoreAction)action
                    atIndex:(NSUInteger)index
                    encoder:(id<MTLRenderCommandEncoder>)encoder;
- (void)setDepthStoreAction:(MTLStoreAction)action encoder:(id<MTLRenderCommandEncoder>)encoder;
- (void)setStencilStoreAction:(MTLStoreAction)action encoder:(id<MTLRenderCommandEncoder>)encoder;
// Validates the most recent use of a base color attachment, including the
// attachment's final store action. Pass the optional MRT pair to check both.
- (BOOL)hasStoredColor:(id<MTLTexture>)color alongside:(nullable id<MTLTexture>)secondary;
- (BOOL)hasStoredNormals:(id<MTLTexture>)normals
                  albedo:(id<MTLTexture>)albedo
                specular:(id<MTLTexture>)specular;
- (BOOL)hasStoredDepthAtBoundary:(id<MTLTexture>)depth reason:(NSString * _Nullable * _Nullable)reason;
@end

GPMWorldFrameContext *MFXContextForCommandBuffer(id<MTLCommandBuffer> commandBuffer);
GPMWorldFrameContext * _Nullable MFXExistingContextForCommandBuffer(id<MTLCommandBuffer> commandBuffer);
GPMWorldFrameContext * _Nullable MFXContextForEncoder(id<MTLRenderCommandEncoder> encoder);
void MFXAttachEncoder(id<MTLRenderCommandEncoder> encoder,
                      GPMWorldFrameContext * _Nullable context);

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
