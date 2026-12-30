#import "../Sources/Game.hpp"
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <atomic>
#include <mutex>

@interface GPMRenderPassInfo : NSObject
@property unsigned index;
@property unsigned bindings;
@property unsigned draws;
@property BOOL inspectDraws;
@property unsigned detailSample;
@property BOOL tree;
@property uint64_t treeDraws, treeInstances, treeElements;
@property(nonatomic, strong) NSString *target;
@property(nonatomic, strong) NSString *pipeline;
@property(nonatomic, strong) NSString *firstTexture;
@end

@implementation GPMRenderPassInfo
@end

namespace PadMode {
namespace {

constexpr unsigned passLimit = 76;
char passKey, shaderKey;
std::atomic<bool> waitingForCamera;
std::atomic<unsigned> detailStage;
std::atomic<unsigned> passNumber{passLimit};
std::mutex methodLock;
Class observedEncoder;
void (*originalPipeline)(id, SEL, id<MTLRenderPipelineState>);
void (*originalTexture)(id, SEL, id<MTLTexture>, NSUInteger);
void (*originalEnd)(id, SEL);
void (*originalDraw)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger);
void (*originalDrawInstanced)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger);
void (*originalDrawIndexed)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger);
void (*originalDrawIndexedCount)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger);
void (*originalDrawIndexedInstanced)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger,
                                     NSUInteger, NSInteger, NSUInteger);

using DeviceFactory = id<MTLRenderPipelineState> __attribute__((ns_returns_retained)) (*)(
    id<MTLDevice>, SEL, MTLRenderPipelineDescriptor *, NSError **);
using DetailedFactory = id<MTLRenderPipelineState> __attribute__((ns_returns_retained)) (*)(
    id<MTLDevice>, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLRenderPipelineReflection **, NSError **);
DeviceFactory originalFactory;
DetailedFactory originalDetailedFactory;

NSString *Describe(id<MTLTexture> texture) {
    if (!texture) return @"nil";
    return [NSString stringWithFormat:@"%p:%@:%lux%lu:f%lu:u%lu",
        texture, texture.label ?: @"-", texture.width, texture.height,
        (unsigned long)texture.pixelFormat, (unsigned long)texture.usage];
}

void RememberPipeline(id<MTLRenderPipelineState> pipeline, MTLRenderPipelineDescriptor *descriptor) {
    if (!pipeline || !descriptor.fragmentFunction.name) return;
    NSString *description = [NSString stringWithFormat:@"%@ (%@/%@)", descriptor.label ?: @"-",
        descriptor.vertexFunction.name ?: @"-", descriptor.fragmentFunction.name];
    objc_setAssociatedObject(pipeline, &shaderKey, description, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

id<MTLRenderPipelineState> __attribute__((ns_returns_retained)) MakePipeline(
    id<MTLDevice> device, SEL selector, MTLRenderPipelineDescriptor *descriptor, NSError **error) {
    id<MTLRenderPipelineState> pipeline = originalFactory(device, selector, descriptor, error);
    RememberPipeline(pipeline, descriptor);
    return pipeline;
}

id<MTLRenderPipelineState> __attribute__((ns_returns_retained)) MakeDetailedPipeline(
    id<MTLDevice> device, SEL selector, MTLRenderPipelineDescriptor *descriptor, MTLPipelineOption options,
    MTLRenderPipelineReflection **reflection, NSError **error) {
    id<MTLRenderPipelineState> pipeline = originalDetailedFactory(device, selector, descriptor, options, reflection, error);
    RememberPipeline(pipeline, descriptor);
    return pipeline;
}

void SetPipeline(id encoder, SEL selector, id<MTLRenderPipelineState> pipeline) {
    GPMRenderPassInfo *pass = objc_getAssociatedObject(encoder, &passKey);
    if (pass && (!pass.pipeline || pass.inspectDraws))
        pass.pipeline = objc_getAssociatedObject(pipeline, &shaderKey) ?: pipeline.label ?: @"-";
    if (pass.detailSample)
        pass.tree = [pass.pipeline hasPrefix:@"Nature/"] && [pass.pipeline localizedCaseInsensitiveContainsString:@"tree"];
    originalPipeline(encoder, selector, pipeline);
}

void SetTexture(id encoder, SEL selector, id<MTLTexture> texture, NSUInteger slot) {
    GPMRenderPassInfo *pass = objc_getAssociatedObject(encoder, &passKey);
    if (pass && !pass.detailSample && pass.inspectDraws && slot == 0) pass.firstTexture = Describe(texture);
    if (pass && !pass.detailSample && texture && pass.bindings++ < 6)
        Log(@"graph texture pass=%u slot=%lu input=%@", pass.index, (unsigned long)slot, Describe(texture));
    originalTexture(encoder, selector, texture, slot);
}

void LogDraw(id encoder, MTLPrimitiveType primitive, NSUInteger count, NSUInteger instances, bool indexed) {
    GPMRenderPassInfo *pass = objc_getAssociatedObject(encoder, &passKey);
    if (!pass.inspectDraws) return;
    if (pass.detailSample) {
        ++pass.draws;
        if (pass.tree) {
            ++pass.treeDraws;
            pass.treeInstances+=instances;
            pass.treeElements+=uint64_t(count)*instances;
        }
        return;
    }
    if (pass.draws++ >= 24) return;
    Log(@"graph draw pass=%u number=%u indexed=%d primitive=%lu count=%lu instances=%lu source0=%@ pipeline=%@",
        pass.index, pass.draws, indexed, (unsigned long)primitive, (unsigned long)count, (unsigned long)instances,
        pass.firstTexture ?: @"-", pass.pipeline ?: @"-");
}

void Draw(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger start, NSUInteger count) {
    LogDraw(encoder, primitive, count, 1, false);
    originalDraw(encoder, selector, primitive, start, count);
}

void DrawInstanced(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger start, NSUInteger count,
                   NSUInteger instances) {
    LogDraw(encoder, primitive, count, instances, false);
    originalDrawInstanced(encoder, selector, primitive, start, count, instances);
}

void DrawIndexed(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger count, MTLIndexType indexType,
                 id<MTLBuffer> buffer, NSUInteger offset) {
    LogDraw(encoder, primitive, count, 1, true);
    originalDrawIndexed(encoder, selector, primitive, count, indexType, buffer, offset);
}

void DrawIndexedCount(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger count, MTLIndexType indexType,
                      id<MTLBuffer> buffer, NSUInteger offset, NSUInteger instances) {
    LogDraw(encoder, primitive, count, instances, true);
    originalDrawIndexedCount(encoder, selector, primitive, count, indexType, buffer, offset, instances);
}

void DrawIndexedInstanced(id encoder, SEL selector, MTLPrimitiveType primitive, NSUInteger count,
                          MTLIndexType indexType, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger instances,
                          NSInteger vertex, NSUInteger instance) {
    LogDraw(encoder, primitive, count, instances, true);
    originalDrawIndexedInstanced(encoder, selector, primitive, count, indexType, buffer, offset, instances,
                                 vertex, instance);
}

void EndPass(id encoder, SEL selector) {
    GPMRenderPassInfo *pass = objc_getAssociatedObject(encoder, &passKey);
    if (pass) {
        if (pass.detailSample) {
            Log(@"qa trees sample=%u total=%u draws=%llu instances=%llu elements=%llu",
                pass.detailSample,pass.draws,pass.treeDraws,pass.treeInstances,pass.treeElements);
        } else Log(@"graph pass=%u output=%@ fragment=%@", pass.index, pass.target, pass.pipeline ?: @"-");
        objc_setAssociatedObject(encoder, &passKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    originalEnd(encoder, selector);
}

template<class Function>
void Replace(Class type, SEL selector, Function replacement, Function &original) {
    Method method = class_getInstanceMethod(type, selector);
    if (!method) return;
    original = reinterpret_cast<Function>(method_getImplementation(method));
    class_replaceMethod(type, selector, (IMP)replacement, method_getTypeEncoding(method));
}

}  // namespace

void InstallDeviceRenderGraph(id<MTLDevice> device) {
    Class type = object_getClass(device);
    Replace(type, @selector(newRenderPipelineStateWithDescriptor:error:), MakePipeline, originalFactory);
    Replace(type, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:),
            MakeDetailedPipeline, originalDetailedFactory);
}

void RequestDeviceRenderGraph() {
    waitingForCamera = true;
}

// Compare only direct tree geometry submitted to the main camera G-buffer.
// Counts exclude shadows, reflections, HUD, and any indirect draws.
void MeasureTreeDraws(unsigned stage) {
    detailStage=stage>=101 && stage<=105 ? stage : 0;
}

void TrackDeviceRenderPass(id<MTLRenderCommandEncoder> encoder, MTLRenderPassDescriptor *descriptor) {
    if (!encoder || (passNumber >= passLimit && !waitingForCamera && !detailStage)) return;
    id<MTLTexture> color = descriptor.colorAttachments[0].texture;
    unsigned sample=0;
    if (detailStage && color.pixelFormat==MTLPixelFormatBGRA8Unorm &&
        descriptor.colorAttachments[1].texture.pixelFormat==MTLPixelFormatBGRA8Unorm_sRGB &&
        descriptor.colorAttachments[2].texture.pixelFormat==MTLPixelFormatBGRA8Unorm_sRGB &&
        color.width>=600 && [descriptor.depthAttachment.texture.label containsString:@"MainCamera"]) {
        sample=detailStage.exchange(0);
    }
    if ([color.label isEqualToString:@"InnerTarget of MainCamera(Clone)"] && waitingForCamera.exchange(false)) {
        passNumber = 0;
        Log(@"graph begin");
    }
    if (!sample && passNumber >= passLimit) return;
    unsigned index = sample ? 0 : passNumber++;
    Class type = object_getClass(encoder);
    {
        std::lock_guard guard(methodLock);
        if (!observedEncoder) {
            observedEncoder = type;
            Replace(type, @selector(setRenderPipelineState:), SetPipeline, originalPipeline);
            Replace(type, @selector(setFragmentTexture:atIndex:), SetTexture, originalTexture);
            Replace(type, @selector(endEncoding), EndPass, originalEnd);
            Replace(type, @selector(drawPrimitives:vertexStart:vertexCount:), Draw, originalDraw);
            Replace(type, @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:), DrawInstanced, originalDrawInstanced);
            Replace(type, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:),
                    DrawIndexed, originalDrawIndexed);
            Replace(type, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:),
                    DrawIndexedCount, originalDrawIndexedCount);
            Replace(type, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:),
                    DrawIndexedInstanced, originalDrawIndexedInstanced);
        }
        if (type != observedEncoder || !originalEnd) return;
    }
    GPMRenderPassInfo *info = [GPMRenderPassInfo new];
    info.index = index;
    info.detailSample=sample;
    info.inspectDraws = sample || [color.label isEqualToString:@"CAMetalLayer Display Drawable"] ||
        [color.label isEqualToString:@"Context Medium Buffer 2"] ||
        [color.label isEqualToString:@"EASU RT"] || [color.label isEqualToString:@"RCAS RT"];
    info.target = [NSString stringWithFormat:@"%@ load=%lu store=%lu",
                   Describe(color), (unsigned long)descriptor.colorAttachments[0].loadAction,
                   (unsigned long)descriptor.colorAttachments[0].storeAction];
    objc_setAssociatedObject(encoder, &passKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (index + 1 == passLimit) Log(@"graph reached pass limit");
}

}  // namespace PadMode
