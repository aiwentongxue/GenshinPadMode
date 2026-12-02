#pragma once

#import <Metal/Metal.h>
#include <cstdint>

namespace PadMode {

inline NSString *const sceneSpatialLabel = @"GenshinPadMode Spatial Output";

struct SceneSpatialStats {
    uint64_t frames;
    uint64_t gpuSamples;
    double commandGPUSeconds;
};

void SetSceneSpatialEnabled(bool enabled);
bool SceneSpatialActive();
bool SceneSpatialFailed();
SceneSpatialStats ReadSceneSpatialStats();
void MarkSceneDrawable(id<MTLTexture> texture);
id PrepareSceneSpatial(id<MTLCommandBuffer> buffer, MTLRenderPassDescriptor *pass, bool world);
void AttachSceneSpatial(id<MTLRenderCommandEncoder> encoder, id prepared);

}  // namespace PadMode
