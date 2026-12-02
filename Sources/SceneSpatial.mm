#import "SceneSpatial.hpp"
#import "Game.hpp"
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <atomic>
#include <cmath>
#include <mutex>

@interface GPMSceneInputs : NSObject
@property(nonatomic, strong) id<MTLTexture> color;
@property(nonatomic, strong) id<MTLTexture> easu;
@property(nonatomic, strong) id<MTLTexture> rcas;
@end

@implementation GPMSceneInputs
@end

@interface GPMSceneSwap : NSObject
@property(nonatomic, strong) GPMSceneInputs *inputs;
@property(nonatomic, strong) id<MTLTexture> output;
@property(nonatomic, strong) id<MTLFXSpatialScaler> scaler;
@property(nonatomic, weak) id<MTLRenderPipelineState> pipeline;
@property(nonatomic, weak) id<MTLTexture> texture0;
@property(nonatomic) BOOL drewScene;
@property(nonatomic) BOOL usedSpatial;
@property(nonatomic) BOOL replacedFSR;
@end

@implementation GPMSceneSwap
@end

namespace PadMode {
namespace {

char sourceKey, drawableKey, swapKey;
std::atomic<bool> enabled, failed;
std::atomic<double> lastCompletion;
std::atomic<uint64_t> generation;
std::mutex resourcesLock, statsLock, hooksLock;
SceneSpatialStats stats{};
#if defined(GPM_DEVICE_TESTS)
std::atomic<bool> reportedBindingMismatch, reportedSourceMismatch;
#endif
id<MTLFXSpatialScaler> cachedScaler;
id<MTLTexture> cachedOutput;
__weak id<MTLCommandQueue> cachedQueue;
Class installedClass;
void (*originalTexture)(id, SEL, id<MTLTexture>, NSUInteger);
void (*originalPipeline)(id, SEL, id<MTLRenderPipelineState>);
void (*originalDraw)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger);

bool TextureMatches(id<MTLTexture> texture) {
    return texture && texture.pixelFormat == MTLPixelFormatBGRA8Unorm &&
        texture.textureType == MTLTextureType2D && texture.sampleCount == 1 &&
        texture.storageMode != MTLStorageModeMemoryless && texture.width && texture.height;
}

bool PrepareScaler(id<MTLCommandBuffer> buffer, id<MTLTexture> source, id<MTLTexture> target) {
    if (cachedScaler && cachedQueue == buffer.commandQueue &&
        cachedScaler.inputWidth == source.width && cachedScaler.inputHeight == source.height &&
        cachedScaler.outputWidth == target.width && cachedScaler.outputHeight == target.height) return true;
    auto *descriptor = [MTLFXSpatialScalerDescriptor new];
    descriptor.inputWidth = source.width;
    descriptor.inputHeight = source.height;
    descriptor.outputWidth = target.width;
    descriptor.outputHeight = target.height;
    descriptor.colorTextureFormat = source.pixelFormat;
    descriptor.outputTextureFormat = target.pixelFormat;
    descriptor.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
    id<MTLFXSpatialScaler> scaler = [descriptor newSpatialScalerWithDevice:buffer.device];
    if (!scaler) return false;
    auto *texture = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:target.pixelFormat
        width:target.width height:target.height mipmapped:NO];
    texture.storageMode = MTLStorageModePrivate;
    texture.hazardTrackingMode = MTLHazardTrackingModeTracked;
    texture.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
    id<MTLTexture> output = [buffer.device newTextureWithDescriptor:texture];
    if (!output) return false;
    output.label = sceneSpatialLabel;
    cachedScaler = scaler;
    cachedOutput = output;
    cachedQueue = buffer.commandQueue;
    return true;
}

void SetTexture(id encoder, SEL selector, id<MTLTexture> texture, NSUInteger index) {
    if (index == 0 && enabled.load()) {
        GPMSceneSwap *swap = objc_getAssociatedObject(encoder, &swapKey);
        if (swap && !swap.drewScene) swap.texture0 = texture;
    }
    originalTexture(encoder, selector, texture, index);
}

void SetPipeline(id encoder, SEL selector, id<MTLRenderPipelineState> pipeline) {
    if (enabled.load()) {
        GPMSceneSwap *swap = objc_getAssociatedObject(encoder, &swapKey);
        if (swap && !swap.drewScene) swap.pipeline = pipeline;
    }
    originalPipeline(encoder, selector, pipeline);
}

void Draw(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger count, MTLIndexType indexType,
          id<MTLBuffer> indices, NSUInteger offset, NSUInteger instances) {
    GPMSceneSwap *swap = enabled.load() ? objc_getAssociatedObject(encoder, &swapKey) : nil;
    if (!swap || swap.drewScene) {
        originalDraw(encoder, selector, primitive, count, indexType, indices, offset, instances);
        return;
    }
    swap.drewScene = YES;
    id<MTLTexture> binding = swap.texture0;
    GPMSceneInputs *inputs = swap.inputs;
    const bool useFSR = inputs.easu && inputs.rcas && (binding == inputs.easu || binding == inputs.rcas);
    const bool sceneCopy = primitive == MTLPrimitiveTypeTriangle && count == 3 && instances == 1 &&
        binding && (binding == inputs.color || useFSR) && [swap.pipeline.label isEqualToString:@"Hidden/PostProcessing/Copy"];
#if defined(GPM_DEVICE_TESTS)
    if (!sceneCopy && !reportedBindingMismatch.exchange(true))
        Log(@"spatial copy signature mismatch pipeline=%@ input=%@ indices=%lu instances=%lu",
            swap.pipeline.label ?: @"-", binding.label ?: @"-", count, instances);
#endif
    if (sceneCopy) {
        originalTexture(encoder, @selector(setFragmentTexture:atIndex:), swap.output, 0);
        swap.usedSpatial = YES;
        swap.replacedFSR = useFSR;
    }
    originalDraw(encoder, selector, primitive, count, indexType, indices, offset, instances);
    if (sceneCopy) originalTexture(encoder, @selector(setFragmentTexture:atIndex:), binding, 0);
}

template<typename Function>
void Replace(Class type, SEL selector, Method method, Function replacement, Function &original) {
    original = reinterpret_cast<Function>(method_getImplementation(method));
    class_replaceMethod(type, selector, (IMP)replacement, method_getTypeEncoding(method));
}

}  // namespace

void SetSceneSpatialEnabled(bool value) {
    if (enabled.exchange(value) == value) return;
    ++generation;
    lastCompletion = 0;
    failed = false;
    if (!value) {
        std::lock_guard lock(resourcesLock);
        cachedScaler = nil;
        cachedOutput = nil;
        cachedQueue = nil;
    }
}

bool SceneSpatialActive() {
    const double last = lastCompletion.load();
    return enabled.load() && last > 0 && CACurrentMediaTime() - last < 2;
}

bool SceneSpatialFailed() { return failed.load(); }

SceneSpatialStats ReadSceneSpatialStats() {
    std::lock_guard lock(statsLock);
    return stats;
}

void MarkSceneDrawable(id<MTLTexture> texture) {
    if (enabled.load() && texture) objc_setAssociatedObject(texture, &drawableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

id PrepareSceneSpatial(id<MTLCommandBuffer> buffer, MTLRenderPassDescriptor *pass, bool world) {
    if (!world || !enabled.load() || failed.load()) return nil;
    auto *attachment = pass.colorAttachments[0];
    id<MTLTexture> target = attachment.texture;
    if (!TextureMatches(target)) return nil;
    NSString *label = target.label;
    const bool stored = attachment.storeAction == MTLStoreActionStore;
    if (stored && [label isEqualToString:@"Context Medium Buffer 2"]) {
        auto *inputs = [GPMSceneInputs new];
        inputs.color = target;
        objc_setAssociatedObject(buffer, &sourceKey, inputs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return nil;
    }
    GPMSceneInputs *inputs = objc_getAssociatedObject(buffer, &sourceKey);
    if (stored && inputs && [label isEqualToString:@"EASU RT"] &&
        target.width >= inputs.color.width && target.height >= inputs.color.height) {
        inputs.easu = target;
        return nil;
    }
    if (stored && inputs.easu && [label isEqualToString:@"RCAS RT"] &&
        target.width == inputs.easu.width && target.height == inputs.easu.height) {
        inputs.rcas = target;
        return nil;
    }
    if (attachment.loadAction != MTLLoadActionClear || !objc_getAssociatedObject(target, &drawableKey)) return nil;
    id<MTLTexture> source = inputs.color;
    if (!source || source == target || source.width >= target.width || source.height >= target.height ||
        source.hazardTrackingMode == MTLHazardTrackingModeUntracked ||
        std::fabs((double)source.width / target.width - (double)source.height / target.height) > .015) {
#if defined(GPM_DEVICE_TESTS)
        if (!reportedSourceMismatch.exchange(true))
            Log(@"spatial source unavailable source=%lux%lu drawable=%lux%lu hazards=%lu", source.width, source.height,
                target.width, target.height, (unsigned long)source.hazardTrackingMode);
#endif
        return nil;
    }
    objc_setAssociatedObject(buffer, &sourceKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    std::lock_guard lock(resourcesLock);
    if (!PrepareScaler(buffer, source, target) || (source.usage & cachedScaler.colorTextureUsage) != cachedScaler.colorTextureUsage) {
        if (!failed.exchange(true)) Log(@"spatial scene scaler unavailable, using game composition");
        return nil;
    }
    auto *swap = [GPMSceneSwap new];
    swap.inputs = inputs;
    swap.output = cachedOutput;
    swap.scaler = cachedScaler;
    cachedScaler.colorTexture = source;
    cachedScaler.inputContentWidth = source.width;
    cachedScaler.inputContentHeight = source.height;
    cachedScaler.outputTexture = cachedOutput;
    [cachedScaler encodeToCommandBuffer:buffer];
    const uint64_t request = generation.load();
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        if (!enabled.load() || generation.load() != request) return;
        if (completed.status != MTLCommandBufferStatusCompleted) {
            if (!failed.exchange(true)) Log(@"spatial scene command failed, using game composition code=%ld", (long)completed.error.code);
            return;
        }
        if (!swap.usedSpatial) return;
        const double prior = lastCompletion.exchange(CACurrentMediaTime());
        if (prior == 0)
            Log(@"spatial game composition input=%lux%lu output=%lux%lu before_hud=1 source=%s", swap.inputs.color.width,
                swap.inputs.color.height, swap.output.width, swap.output.height, swap.replacedFSR ? "fsr_scene" : "scene_copy");
        std::lock_guard statsGuard(statsLock);
        ++stats.frames;
        const double elapsed = completed.GPUEndTime - completed.GPUStartTime;
        if (elapsed > 0 && elapsed < .2) {
            ++stats.gpuSamples;
            stats.commandGPUSeconds += elapsed;
        }
    }];
    return swap;
}

void AttachSceneSpatial(id<MTLRenderCommandEncoder> encoder, id prepared) {
    if (!encoder || !prepared) return;
    Class type = object_getClass(encoder);
    std::lock_guard lock(hooksLock);
    if (!installedClass) {
        SEL texture = @selector(setFragmentTexture:atIndex:);
        SEL pipeline = @selector(setRenderPipelineState:);
        SEL draw = @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:);
        Method textureMethod = class_getInstanceMethod(type, texture);
        Method pipelineMethod = class_getInstanceMethod(type, pipeline);
        Method drawMethod = class_getInstanceMethod(type, draw);
        if (!textureMethod || !pipelineMethod || !drawMethod) return;
        Replace(type, texture, textureMethod, SetTexture, originalTexture);
        Replace(type, pipeline, pipelineMethod, SetPipeline, originalPipeline);
        Replace(type, draw, drawMethod, Draw, originalDraw);
        installedClass = type;
    }
    if (type == installedClass) objc_setAssociatedObject(encoder, &swapKey, prepared, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

}  // namespace PadMode
