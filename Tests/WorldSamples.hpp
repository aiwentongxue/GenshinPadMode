#pragma once
#import <Metal/Metal.h>
namespace PadMode {
void RequestWorldSample(unsigned stage);
void RecordWorldSample(id<MTLCommandBuffer> buffer,id<MTLTexture> color);
}
