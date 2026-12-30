#pragma once
#import <Metal/Metal.h>
namespace PadMode {
void RequestWorldSample(unsigned stage);
void SampleSpatialPass(id<MTLCommandBuffer> buffer,MTLRenderPassDescriptor *pass);
}
