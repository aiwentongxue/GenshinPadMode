#import "LightingSample.h"
static atomic_uint measurementStage;
void GPMMeasureLighting(unsigned stage) {
    unsigned next=(stage>=202 && stage<=205) || stage==505 ? stage : 0;
    unsigned old=atomic_exchange(&measurementStage,next);
    if (old) GPMWorldLog(@"qa lighting sample=%u no composite",old);
}

static id<MTLBuffer> ReadStoredLighting(id<MTLCommandBuffer> buffer,id<MTLTexture> scene,NSUInteger stride) {
    if (!scene || scene.pixelFormat!=MTLPixelFormatRG11B10Float || scene.sampleCount!=1 ||
        scene.textureType!=MTLTextureType2D || scene.framebufferOnly || scene.storageMode==MTLStorageModeMemoryless ||
        !scene.width || scene.width>4096 || !scene.height || scene.height>3072) return nil;
    id<MTLBuffer> data=[buffer.device newBufferWithLength:stride*scene.height options:MTLResourceStorageModeShared];
    if (!data) return nil;
    id<MTLBlitCommandEncoder> blit=[buffer blitCommandEncoder];
    if (!blit) return nil;
    [blit copyFromTexture:scene sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
              sourceSize:MTLSizeMake(scene.width,scene.height,1) toBuffer:data destinationOffset:0
              destinationBytesPerRow:stride destinationBytesPerImage:stride*scene.height];
    [blit endEncoding];
    return data;
}
static void CompareLighting(id<MTLCommandBuffer> buffer,id<MTLTexture> scene,id<MTLBuffer> before,
                            NSUInteger stride,unsigned stage,unsigned effects) {
    id<MTLBuffer> after=before ? ReadStoredLighting(buffer,scene,stride) : nil;
    if (!after) { GPMWorldLog(@"qa lighting sample=%u no readback",stage); return; }
    NSUInteger width=scene.width,height=scene.height;
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status!=MTLCommandBufferStatusCompleted) {
            GPMWorldLog(@"qa lighting sample=%u GPU failed",stage);
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            NSUInteger changed=0,minX=width,minY=height,maxX=0,maxY=0;
            NSUInteger columns[8]={0};
            for (NSUInteger y=0;y<height;++y) {
                const uint32_t *a=(const uint32_t *)((const uint8_t *)before.contents+y*stride);
                const uint32_t *b=(const uint32_t *)((const uint8_t *)after.contents+y*stride);
                for (NSUInteger x=0;x<width;++x) {
                    if (a[x]==b[x]) continue;
                    ++changed;
                    ++columns[8*x/width];
                    minX=MIN(minX,x); minY=MIN(minY,y);
                    maxX=MAX(maxX,x); maxY=MAX(maxY,y);
                }
            }
            GPMWorldLog(@"qa lighting sample=%u flags=%u changed=%lu pixels=%lu",stage,effects,
                        (unsigned long)changed,(unsigned long)(width*height));
            if (changed && (stage==205 || stage==505))
                GPMWorldLog(@"qa scatter bounds=%lu,%lu..%lu,%lu size=%lux%lu columns=%lu/%lu/%lu/%lu/%lu/%lu/%lu/%lu",
                    minX,minY,maxX,maxY,width,height,columns[0],columns[1],columns[2],columns[3],
                    columns[4],columns[5],columns[6],columns[7]);
        });
    }];
}
