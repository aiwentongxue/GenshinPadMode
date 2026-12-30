#import "WorldSamples.hpp"
#import "LightingSample.h"
#import "../Sources/Game.hpp"
#include <atomic>
#import <objc/runtime.h>

namespace PadMode {
namespace {
std::atomic<unsigned> pendingSample;
}
void RequestWorldSample(unsigned stage) {
    GPMMeasureLighting(stage);
    MeasureTreeDraws(stage);
    if (pendingSample.exchange(stage) && !stage) Log(@"qa world sample missed");
}

// A test request captures one native Spatial result before HUD composition.
// No screen capture, video stream, player text, menu or account data is needed.
static void RecordWorldSample(id<MTLCommandBuffer> buffer,id<MTLTexture> color) {
    if (!pendingSample || ![color.label isEqualToString:@"MetalFX_Upscaled"] ||
        color.pixelFormat!=MTLPixelFormatBGRA8Unorm || color.textureType!=MTLTextureType2D ||
        color.sampleCount!=1 || color.framebufferOnly || !color.width || !color.height ||
        color.width>4096 || color.height>3072) return;
    auto stage=pendingSample.exchange(0);
    if (!stage) return;
    NSUInteger width=color.width, height=color.height, stride=(width*4+255)&~NSUInteger(255);
    auto bytes=[buffer.device newBufferWithLength:stride*height options:MTLResourceStorageModeShared];
    if (!bytes) return;
    auto copy=[buffer blitCommandEncoder];
    if (!copy) return;
    [copy copyFromTexture:color sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
               sourceSize:MTLSizeMake(width,height,1) toBuffer:bytes destinationOffset:0
        destinationBytesPerRow:stride destinationBytesPerImage:stride*height];
    [copy endEncoding];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status!=MTLCommandBufferStatusCompleted) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            @autoreleasepool {
                CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                CGContextRef context=CGBitmapContextCreate(bytes.contents,width,height,8,stride,space,
                    CGBitmapInfo(kCGBitmapByteOrder32Little)|CGBitmapInfo(kCGImageAlphaNoneSkipFirst));
                CGColorSpaceRelease(space);
                if (!context) return;
                CGImageRef frame=CGBitmapContextCreateImage(context);
                CGContextRelease(context);
                if (!frame) return;
                NSData *png=UIImagePNGRepresentation([UIImage imageWithCGImage:frame]);
                CGImageRelease(frame);
                NSString *name=[NSString stringWithFormat:@"Library/Caches/GPM-World-%u.png",stage];
                BOOL ok=[png writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:name] atomically:YES];
                Log(@"qa world sample=%u saved=%d pixels=%lux%lu",stage,ok,width,height);
            }
        });
    }];
}

void SampleSpatialPass(id<MTLCommandBuffer> buffer,MTLRenderPassDescriptor *pass) {
    static char key;
    if (!pendingSample || !pass || !buffer) return;
    // The scaler itself outputs to the display. Save the transient texture
    // produced by its scale pass, right before the sharpen encoder begins.
    id<MTLTexture> previous=objc_getAssociatedObject(buffer,&key);
    if (previous) {
        objc_setAssociatedObject(buffer,&key,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        RecordWorldSample(buffer,previous);
        return;
    }
    auto out=pass.colorAttachments[0];
    if (out.storeAction==MTLStoreActionStore && [out.texture.label isEqualToString:@"MetalFX_Upscaled"])
        objc_setAssociatedObject(buffer,&key,out.texture,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
}
