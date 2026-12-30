#pragma once
#import "MetalBindings.hpp"
#import "Options.hpp"
#import "Lighting/Runtime.h"
namespace PadMode {
void StartLighting(id<MTLDevice> device);
bool LightingReady(Option option);
bool SetLighting(Option option,int value);
void LightingScene(bool world);
MTLRenderPassDescriptor *PrepareLighting(id<MTLCommandBuffer> buffer,MTLRenderPassDescriptor *pass,bool world);
id<MTLRenderCommandEncoder> BindLighting(id<MTLCommandBuffer> buffer,id<MTLRenderCommandEncoder> encoder,
                                         MTLRenderPassDescriptor *pass,IMP create);
}
