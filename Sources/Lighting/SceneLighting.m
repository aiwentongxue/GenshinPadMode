// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SceneLighting.m.
#import "SceneLighting.h"
#import "SceneLightingConstants.h"
#import "FogVisibility.h"
#import "LampEncoding.h"
#import "SubsurfaceMaterials.h"

#import "Runtime.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>
#import <stdatomic.h>
#if defined(GPM_DEVICE_TESTS)
#include "../../Tests/LightingSample.inc"
#endif

typedef struct {
    simd_float4x4 projection, inverseProjection, view, inverseView;
    simd_float4 probeVolumes[MFXProbeLevelCount];
    uint32_t effects;
    uint32_t materialInputs;
    uint32_t visibilityAvailable;
    uint64_t viewIdentity;
} LightingCamera;

typedef struct {
    simd_float4x4 view, viewProjection;
    simd_float4 probeVolumes[MFXProbeLevelCount];
    uint32_t ageMilliseconds;
    uint32_t hasVisibility;
} LightingHistory;

static atomic_uint materialEncoders;

@interface MFXLightingGeometry : NSObject
@property (strong) id<MTLTexture> normals;
@property (strong) id<MTLTexture> depth;
@property (strong) id<MTLTexture> scene;
@property (strong) id<MTLTexture> diffuse;
@property (strong) id<MTLTexture> diffusionMask;
@property (strong) id<MTLTexture> secondGBuffer, thirdGBuffer;
@property (strong) id<MTLTexture> boundNormals, boundAlbedo, boundSpecular, boundDepth;
@property (strong) id<MTLTexture> albedo, specular;
@property BOOL deferred;
@property BOOL tracksMaterialBindings, materialLayout;
@end
@implementation MFXLightingGeometry
- (void)dealloc {
    if (_tracksMaterialBindings) atomic_fetch_sub_explicit(&materialEncoders, 1, memory_order_relaxed);
}
@end

@interface MFXLightingTargets : NSObject
@property (weak) id<MTLCommandBuffer> owner;
@property (weak) id<MTLCommandQueue> historyQueue;
@property (strong) id<MTLBuffer> probes;
@property (strong) id<MTLBuffer> resolvedProbes;
@property (strong) id<MTLBuffer> visibility;
@property (strong) id<MTLTexture> lighting;
@property (strong) id<MTLTexture> horizontal;
@property (strong) id<MTLTexture> scattering;
@property (strong) id<MTLTexture> fog;
@property (strong) id<MTLBuffer> lamps;
@property (strong) id<MTLBuffer> lampVolumes;
@property (strong) id<MTLTexture> lampField;
@property (strong) id<MTLTexture> stabilized;
@property (strong) id<MTLTexture> historyColor;
@property LightingCamera historyCamera;
@property CFTimeInterval historyTime;
@property uint64_t historySequence;
@property unsigned historyRevision;
@property (strong) NSHashTable<id<MTLCommandBuffer>> *readers;
@property BOOL historyReady;
@end
@implementation MFXLightingTargets
@end

static BOOL configured;
enum { SceneAnalysisEffects = MFXLightingIndirect | MFXLightingReflection };
static id<MTLComputePipelineState> analysis[SceneAnalysisEffects + 1];
static id<MTLComputePipelineState> probeCapture, probeCarry, probeResolve, visibilityUpdate, stabilize, scatter;
static id<MTLComputePipelineState> integrateFog, measureLamps, resolveLamps, partitionLamps, integrateLamps;
static id<MTLRenderPipelineState> scatterLamps;
static id<MTLRenderPipelineState> composite;
static id<MTLTexture> emptyMask, emptyEffect;
static id<MTLBuffer> emptyFog;
static NSMutableArray<MFXLightingTargets *> *targetPool;
static BOOL supportsSubsurface;
// Store the choice and the effect bits in a single atomic snapshot. This
// policy bit is private to the CPU and must never enter a Metal effect mask.
enum { ReflectionOff = 0, ReflectionSmart = 1, ReflectionAlways = 2 };
enum { UnrestrictedReflection = 1u << 16 };
static unsigned ReflectionBits(int32_t mode) {
    if (mode == ReflectionAlways) return MFXLightingReflection | UnrestrictedReflection;
    return mode == ReflectionSmart ? MFXLightingReflection : 0;
}
static int32_t ReflectionMode(unsigned flags) {
    if (!(flags & MFXLightingReflection)) return ReflectionOff;
    return flags & UnrestrictedReflection ? ReflectionAlways : ReflectionSmart;
}
static atomic_uint selection;
static atomic_uint selectionRevision;
static _Atomic(CFTimeInterval) reflectionValidUntil;
static atomic_bool observedBoundary;
static atomic_uint loggedSelection;
static atomic_uint reported;
static NSLock *cameraLock;
static LightingCamera camera;
static CFTimeInterval cameraTime;
static MFXLightingEnvironment sceneEnvironment;
static MFXFogLights sceneLights;
static CFTimeInterval lightsTime;
static uintptr_t lightsView;
static simd_float3 lightsPosition;
static CFTimeInterval environmentTime;
static uintptr_t environmentView;
static simd_float3 environmentPosition;
static char geometryKey, lightingKey, materialLayoutKey, deferredKey;

static BOOL ReportOnce(unsigned flag) {
    return GPM_LIGHTING_DIAGNOSTICS &&
        !(atomic_fetch_or_explicit(&reported, flag, memory_order_relaxed) & flag);
}

static BOOL ValidTexture(id<MTLTexture> texture, MTLPixelFormat format) {
    return texture && texture.pixelFormat == format && texture.textureType == MTLTextureType2D &&
        texture.sampleCount == 1 && texture.storageMode != MTLStorageModeMemoryless &&
        !texture.parentTexture && (texture.usage & MTLTextureUsageShaderRead);
}

static BOOL SameSize(id<MTLTexture> a, id<MTLTexture> b) { return a.width == b.width && a.height == b.height; }

static id<MTLTexture> LightingTarget(id<MTLTexture> current, id<MTLDevice> device,
                                   MTLPixelFormat format, NSUInteger width, NSUInteger height, NSString *label) {
    if (current.device == device && current.width == width && current.height == height) return current;
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                         width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    descriptor.storageMode = MTLStorageModePrivate;
    descriptor.hazardTrackingMode = MTLHazardTrackingModeTracked;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
    texture.label = label;
    return texture;
}

static BOOL CanFollow(id<MTLCommandBuffer> buffer, id<MTLCommandBuffer> previous) {
    if (!previous) return YES;
    const MTLCommandBufferStatus status = previous.status;
    if (status >= MTLCommandBufferStatusCompleted) return YES;
    // Metal orders tracked GPU resources within the queue. An already-enqueued
    // buffer may have reserved an earlier position, so require completion there.
    return status >= MTLCommandBufferStatusCommitted && previous.commandQueue == buffer.commandQueue &&
        buffer.status == MTLCommandBufferStatusNotEnqueued;
}

static BOOL CanReuse(MFXLightingTargets *candidate, id<MTLCommandBuffer> buffer) {
    if (!CanFollow(buffer, candidate.owner)) return NO;
    for (id<MTLCommandBuffer> reader in candidate.readers)
        if (!CanFollow(buffer, reader)) return NO;
    return YES;
}

static BOOL ScreenHistoryMatches(MFXLightingTargets *candidate, NSUInteger width, NSUInteger height,
                                 const LightingCamera *current) {
    if (!candidate || candidate.historyColor.width != width || candidate.historyColor.height != height) return NO;
    const LightingCamera old = candidate.historyCamera;
    return simd_dot(old.inverseView.columns[2].xyz, current->inverseView.columns[2].xyz) > 0.90f &&
        fabsf(old.projection.columns[0].x - current->projection.columns[0].x) < 0.05f &&
        fabsf(old.projection.columns[1].y - current->projection.columns[1].y) < 0.05f;
}

static BOOL HistoryMatches(MFXLightingTargets *candidate, id<MTLCommandBuffer> buffer, NSUInteger width,
                           NSUInteger height, const LightingCamera *current, unsigned revision, CFTimeInterval now) {
    if (!candidate.historyColor || candidate.historyQueue != buffer.commandQueue || candidate.historyRevision != revision ||
        now - candidate.historyTime > 0.15) return NO;
    id<MTLCommandBuffer> producer = candidate.owner;
    if (!candidate.historyReady && (!producer || producer.status == MTLCommandBufferStatusError ||
        !CanFollow(buffer, producer))) return NO;
    const LightingCamera old = candidate.historyCamera;
    const uint32_t analysisEffects = MFXLightingIndirect | MFXLightingReflection;
    if ((old.effects & analysisEffects) != (current->effects & analysisEffects) ||
        old.viewIdentity != current->viewIdentity || old.materialInputs != current->materialInputs ||
        simd_distance(old.inverseView.columns[3].xyz, current->inverseView.columns[3].xyz) >= 3.0f) return NO;
    // World-space history can follow a camera turn or a change in render resolution.
    return ((old.effects & MFXLightingIndirect) && old.visibilityAvailable) ||
        ScreenHistoryMatches(candidate, width, height, current);
}

static MFXLightingTargets *AcquireLightingTargets(id<MTLCommandBuffer> buffer, NSUInteger width, NSUInteger height,
                                                   const LightingCamera *camera, unsigned revision, MFXLightingTargets **previous) {
    @synchronized (targetPool) {
        MFXLightingTargets *history = nil;
        if (camera->effects & (MFXLightingIndirect | MFXLightingReflection)) {
            const CFTimeInterval now = CACurrentMediaTime();
            for (MFXLightingTargets *candidate in targetPool) {
                if (candidate.historySequence > history.historySequence &&
                    HistoryMatches(candidate, buffer, width, height, camera, revision, now)) history = candidate;
            }
        }
        MFXLightingTargets *targets = nil;
        for (MFXLightingTargets *candidate in targetPool) {
            if (candidate != history && CanReuse(candidate, buffer)) {
                targets = candidate;
                break;
            }
        }
        if (!targets) {
            // A frame already enqueued can precede another frame still using
            // these textures. Reserve an independent slot for that burst.
            const NSUInteger textureCount = (camera->effects & MFXLightingSubsurface) ? 4 : 2;
            const NSUInteger fogBudget = (camera->effects & MFXLightingFog) ? MFXFogMaxWidth * MFXFogMaxWidth * 8 +
                MFXLampCount * sizeof(MFXFogLamp) + sizeof(MFXLampSet) +
                MFXLampFieldWidth * MFXLampFieldHeight * MFXLampFieldDepth * 8 : 0;
            const NSUInteger slotCost = width * height * 8 * textureCount + fogBudget + 8 * 1024 * 1024;
            const NSUInteger budget = buffer.device.recommendedMaxWorkingSetSize / 32;
            const NSUInteger capacity = MIN(7, MAX(3, budget / slotCost));
            if (targetPool.count < capacity) {
                targets = [MFXLightingTargets new];
                targets.readers = [NSHashTable weakObjectsHashTable];
                [targetPool addObject:targets];
            } else if (history && CanReuse(history, buffer)) {
                targets = history;
                history = nil;
            } else {
                return nil;
            }
        }
        [history.readers addObject:buffer];
        *previous = history;
        targets.historyReady = NO;
        targets.historyColor = nil;
        targets.owner = buffer;
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> complete) {
            @synchronized (targetPool) {
                [history.readers removeObject:complete];
                if (targets.owner == complete) {
                    targets.historyReady = targets.historyColor && complete.status == MTLCommandBufferStatusCompleted;
                    targets.owner = nil;
                }
            }
        }];
        return targets;
    }
}

static void RetainLightingResources(id<MTLCommandBuffer> buffer, MFXLightingTargets *targets,
                                    MFXLightingTargets *previous, MFXLightingGeometry *geometry) {
    if (buffer.retainedReferences) return;
    id resources[] = {geometry, targets.probes, targets.resolvedProbes, targets.visibility, targets.lighting,
        targets.horizontal, targets.scattering, targets.fog, targets.lamps, targets.lampVolumes, targets.lampField,
        targets.stabilized, previous.probes, previous.visibility, previous.historyColor};
    NSMutableArray *retained = [NSMutableArray arrayWithCapacity:sizeof(resources) / sizeof(resources[0])];
    for (NSUInteger i = 0; i < sizeof(resources) / sizeof(resources[0]); ++i)
        if (resources[i]) [retained addObject:resources[i]];
    [buffer addCompletedHandler:^(__unused id<MTLCommandBuffer> complete) { (void)retained.count; }];
}

BOOL MFXSceneLightingConfigure(NSString *root, id<MTLDevice> device) {
    if (!root.isAbsolutePath || !device || ![device supportsFamily:MTLGPUFamilyApple7]) return NO;
    NSURL *file=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"World.metallib"]];
    NSError *error=nil;
    id<MTLLibrary> library=[device newLibraryWithURL:file error:&error];
    if (!library) { GPMWorldLog(@"lighting library unavailable %@",error.localizedDescription); return NO; }
    id<MTLFunction> vertex = [library newFunctionWithName:@"lightingQuad"];
    id<MTLFunction> fragment = [library newFunctionWithName:@"compositeLighting"];
    if (!vertex || !fragment) return NO;
    for (uint32_t effects = MFXLightingIndirect; effects <= SceneAnalysisEffects; ++effects) {
        MTLFunctionConstantValues *constants = [MTLFunctionConstantValues new];
        [constants setConstantValue:&effects type:MTLDataTypeUInt atIndex:0];
        id<MTLFunction> function = [library newFunctionWithName:@"enhanceLighting" constantValues:constants error:&error];
        if (function) analysis[effects] = [device newComputePipelineStateWithFunction:function error:&error];
        if (!analysis[effects]) {
            GPMWorldLog(@"Could not prepare scene lighting for effects %u: %@", effects, error.localizedDescription);
            return NO;
        }
    }
    probeCapture = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"captureLightingProbes"] error:&error];
    probeCarry = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"carryLightingProbes"] error:&error];
    probeResolve = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"resolveLightingProbes"] error:&error];
    visibilityUpdate = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"updateLightingVisibility"] error:&error];
    stabilize = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"stabilizeLighting"] error:&error];
    scatter = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"diffuseScattering"] error:&error];
    id<MTLFunction> fog = [library newFunctionWithName:@"integrateVolumetricFog"];
    integrateFog = fog ? [device newComputePipelineStateWithFunction:fog error:&error] : nil;
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.label = @"Paimonia Scene Lighting";
    descriptor.vertexFunction = vertex;
    descriptor.fragmentFunction = fragment;
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRG11B10Float;
    composite = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    id<MTLFunction> measure = [library newFunctionWithName:@"measureFogLamps"];
    id<MTLFunction> resolve = [library newFunctionWithName:@"resolveFogLamps"];
    id<MTLFunction> partition = [library newFunctionWithName:@"partitionFogLamps"];
    id<MTLFunction> integrate = [library newFunctionWithName:@"integrateFogLamps"];
    id<MTLFunction> lampQuad = [library newFunctionWithName:@"fogLampQuad"];
    id<MTLFunction> lampFragment = [library newFunctionWithName:@"scatterFogLamp"];
    if (measure && resolve && partition && integrate && lampQuad && lampFragment) {
        measureLamps = [device newComputePipelineStateWithFunction:measure error:&error];
        resolveLamps = [device newComputePipelineStateWithFunction:resolve error:&error];
        partitionLamps = [device newComputePipelineStateWithFunction:partition error:&error];
        integrateLamps = [device newComputePipelineStateWithFunction:integrate error:&error];
        descriptor.label = @"Paimonia Emissive Volumes";
        descriptor.vertexFunction = lampQuad;
        descriptor.fragmentFunction = lampFragment;
        descriptor.colorAttachments[0].blendingEnabled = YES;
        descriptor.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
        scatterLamps = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    }
    if (!scatterLamps || measureLamps.maxTotalThreadsPerThreadgroup < 64 || measureLamps.threadExecutionWidth < 8 ||
        resolveLamps.maxTotalThreadsPerThreadgroup < 64 || partitionLamps.maxTotalThreadsPerThreadgroup < MFXLampWorkers ||
        integrateLamps.maxTotalThreadsPerThreadgroup < MFXLampGroupWidth * MFXLampGroupHeight ||
        integrateLamps.staticThreadgroupMemoryLength > device.maxThreadgroupMemoryLength) {
        GPMWorldLog(@"Could not prepare emissive fog: %@", error.localizedDescription ?: @"unsupported threadgroup");
        integrateFog = nil;
    }
    if (!probeCapture || !probeCarry || !probeResolve || !stabilize || !scatter || !composite) {
        GPMWorldLog(@"Could not prepare scene lighting: %@", error.localizedDescription);
        return NO;
    }

    MTLTextureDescriptor *mask = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
        width:1 height:1 mipmapped:NO];
    mask.storageMode = MTLStorageModeShared;
    mask.usage = MTLTextureUsageShaderRead;
    emptyMask = [device newTextureWithDescriptor:mask];
    if (!emptyMask) return NO;
    const uint8_t zero = 0;
    [emptyMask replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zero bytesPerRow:1];
    mask.pixelFormat = MTLPixelFormatRGBA16Float;
    emptyEffect = [device newTextureWithDescriptor:mask];
    emptyFog = [device newBufferWithLength:sizeof(MFXFogFrame) options:MTLResourceStorageModeShared];
    if (!emptyEffect || !emptyFog) return NO;
    const uint64_t zeroEffect = 0;
    [emptyEffect replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zeroEffect bytesPerRow:8];
    supportsSubsurface = MFXSubsurfacePrepare(library);

    targetPool = [NSMutableArray new];
    cameraLock = [NSLock new];
    configured=YES;
    atomic_store(&selection,0);
    return YES;
}

static int32_t EffectState(unsigned flag) {
    if (!configured || (flag == 4 && !supportsSubsurface) || (flag == MFXLightingFog && !integrateFog)) return -2;
    if (!atomic_load(&observedBoundary)) return -1;
    const unsigned flags = atomic_load(&selection);
    return flag == MFXLightingReflection ? ReflectionMode(flags) : (flags & flag) != 0;
}

// Match the current room, never its entrance, region, or a shared script.
static bool SmartReflectionRoom(uint32_t scene) {
    switch (scene) {
        case 1008: // 西风大教堂
        case 1033: // 璃月 · 北国银行
        case 1057: // 群玉阁
        case 1073: // 智慧宫
        case 1083: // 沫芒宫
        case 1084: // 德波大饭店
        case 1085: // 欧庇克莱歌剧院
        case 1157: // 至冬 · 议事厅
        case 1159: // 至冬 · 剧院
        case 1162: // 至冬宫
        case 1163: // 至冬 · 北国银行
        case 1164: // 皇家轨道运输局
        case 1205: // 二层「秘闻馆」
            return true;
        default:
            return false;
    }
}

bool PaimoniaPublishReflectionScene(uint32_t scene) {
    if (!NSThread.isMainThread) return false;
    static uint32_t activeScene;
    if (ReflectionMode(atomic_load(&selection)) != ReflectionSmart || !SmartReflectionRoom(scene)) scene = 0;
    if (scene != activeScene) {
        activeScene = scene;
        atomic_fetch_add(&selectionRevision, 1);
    }
    // Scene callbacks can stop during loading or when the UI goes away.
    atomic_store(&reflectionValidUntil, scene ? CACurrentMediaTime() + 0.5 : 0);
    return scene != 0;
}

static unsigned EffectiveEffects(void) {
    const unsigned requested = atomic_load_explicit(&selection, memory_order_relaxed);
    if (ReflectionMode(requested) != ReflectionSmart) return requested & ~UnrestrictedReflection;
    const CFTimeInterval until = atomic_load_explicit(&reflectionValidUntil, memory_order_relaxed);
    if (until > 0 && CACurrentMediaTime() < until) return requested;
    return requested & ~MFXLightingReflection;
}

bool PaimoniaReflectionsSuspended(void) {
    return EffectState(MFXLightingReflection) == ReflectionSmart && !(EffectiveEffects() & MFXLightingReflection);
}

static bool SetEffect(unsigned flag, int32_t value) {
    if (!NSThread.isMainThread || EffectState(flag) < 0 ||
        value < 0 || value > (flag == MFXLightingReflection ? ReflectionAlways : 1)) return false;
    unsigned next = atomic_load(&selection);
    if (flag == MFXLightingReflection) {
        if (value == ReflectionMode(next)) return true;
        next = (next & ~(MFXLightingReflection | UnrestrictedReflection)) | ReflectionBits(value);
    } else if (value) next |= flag;
    else next &= ~flag;
    if (flag == MFXLightingReflection) PaimoniaPublishReflectionScene(0);
    atomic_fetch_add(&selectionRevision, 1);
    atomic_store(&selection, next);
    return true;
}

int32_t PaimoniaGlobalIlluminationState(void) { return EffectState(1); }
int32_t PaimoniaReflectionsState(void) { return EffectState(MFXLightingReflection); }
bool PaimoniaSetGlobalIllumination(int32_t enabled) { return SetEffect(1, enabled); }
bool PaimoniaSetReflections(int32_t mode) { return SetEffect(MFXLightingReflection, mode); }

int32_t PaimoniaSubsurfaceScatteringState(void) { return EffectState(4); }
bool PaimoniaSetSubsurfaceScattering(int32_t enabled) { return SetEffect(4, enabled); }
int32_t PaimoniaVolumetricFogState(void) { return EffectState(MFXLightingFog); }
bool PaimoniaSetVolumetricFog(int32_t enabled) { return SetEffect(MFXLightingFog, enabled); }

bool PaimoniaSubsurfaceNeedsMaterials(void) {
    return (atomic_load_explicit(&selection, memory_order_relaxed) & 4) != 0;
}

bool PaimoniaSceneLightingNeedsCamera(void) {
    return EffectiveEffects() != 0;
}

BOOL MFXSceneLightingNeedsFrameTracking(void) {
    return PaimoniaSceneLightingNeedsCamera() || !atomic_load_explicit(&observedBoundary, memory_order_relaxed);
}

void PaimoniaPublishLightingCameraForView(const float *projection, const float *view,
                                                                               const void *viewIdentity) {
    LightingCamera next = {};
    memcpy(&next.projection, projection, sizeof(next.projection));
    memcpy(&next.view, view, sizeof(next.view));
    const float determinant = simd_determinant(next.projection);
    const float viewDeterminant = simd_determinant(next.view);
    if (!isfinite(determinant) || fabsf(determinant) < 0.00001f ||
        !isfinite(viewDeterminant) || fabsf(viewDeterminant) < 0.00001f) return;
    next.inverseProjection = simd_inverse(next.projection);
    next.inverseView = simd_inverse(next.view);
    next.viewIdentity = (uintptr_t)viewIdentity;
    const simd_float3 eye = next.inverseView.columns[3].xyz;
    float cellSize = 1.5f;
    for (NSUInteger level = 0; level < MFXProbeLevelCount; ++level) {
        const simd_float3 corner = eye / cellSize - (float)(MFXProbeGridSize / 2);
        const simd_float3 origin = simd_make_float3(floorf(corner.x), floorf(corner.y), floorf(corner.z)) * cellSize;
        next.probeVolumes[level] = simd_make_float4(origin, cellSize);
        cellSize *= MFXProbeCoarseScale;
    }
    [cameraLock lock];
    camera = next;
    cameraTime = CACurrentMediaTime();
    [cameraLock unlock];
}

void PaimoniaPublishLightingCamera(const float *projection, const float *view) {
    PaimoniaPublishLightingCameraForView(projection, view, NULL);
}

static simd_float4 ValidatedLight(simd_float4 light) {
    if (!isfinite(light.x) || !isfinite(light.y) || !isfinite(light.z) || !isfinite(light.w) ||
        light.w <= 0 || simd_reduce_min(light.xyz) < 0 || simd_reduce_max(light.xyz) > 8) return (simd_float4){};
    for (NSUInteger i = 0; i < 3; ++i) {
        const float channel = fminf(light[i], 1);
        const float linear = channel < 0.04045f ? channel / 12.92f : powf((channel + 0.055f) / 1.055f, 2.4f);
        light[i] = fminf(linear + (light[i] - channel), 2);
    }
    return light;
}

void PaimoniaPublishLightingEnvironment(const MFXLightingEnvironment *source,
                                                                               const void *viewIdentity) {
    if (!source || !cameraLock) return;
    MFXLightingEnvironment next = {
        .sky = ValidatedLight(source->sky),
        .ground = ValidatedLight(source->ground),
        .sunlight = ValidatedLight(source->sunlight)
    };
    const simd_float3 direction = source->sunDirection.xyz;
    const float length = simd_length(direction);
    if (isfinite(length) && length >= 0.8f && length <= 1.2f) {
        next.sunDirection = simd_make_float4(direction / length, 0);
        next.sunlight.w = fminf(next.sunlight.w, 4);
    } else {
        next.sunlight = (simd_float4){};
    }
    [cameraLock lock];
    if (camera.viewIdentity == (uintptr_t)viewIdentity) {
        sceneEnvironment = next;
        environmentTime = CACurrentMediaTime();
        environmentView = camera.viewIdentity;
        environmentPosition = camera.inverseView.columns[3].xyz;
    }
    [cameraLock unlock];
}

void PaimoniaPublishFogLightsV2(const MFXFogLights *source, const void *viewIdentity) {
    if (!source || !cameraLock || !(atomic_load(&selection) & MFXLightingFog)) return;
    MFXFogLights next = {};
    unsigned count = 0;
    for (unsigned i = 0; i < MFXFogCandidateCount; ++i) {
        MFXFogLight light = source->sources[i];
        const simd_float4 origin = light.positionRange;
        if (!origin.w) break;
        if (!isfinite(simd_length(origin.xyz)) || !(origin.w >= 1 && origin.w <= 100)) continue;
        light.colorIntensity = ValidatedLight(light.colorIntensity);
        if (!light.colorIntensity.w || simd_reduce_max(light.colorIntensity.xyz) < 0.001f) continue;
        light.colorIntensity.w = fminf(light.colorIntensity.w, 12);
        if (light.directionCone.w != -1) {
            const float length = simd_length(light.directionCone.xyz);
            if (!(light.directionCone.w > 0 && light.directionCone.w < 1 && length > 0.8f && length < 1.2f)) continue;
            light.directionCone.xyz /= length;
        } else {
            light.directionCone.xyz = 0;
        }
        next.sources[count++] = light;
    }
    [cameraLock lock];
    if (camera.viewIdentity == (uintptr_t)viewIdentity) {
        sceneLights = next;
        lightsTime = CACurrentMediaTime();
        lightsView = camera.viewIdentity;
        lightsPosition = camera.inverseView.columns[3].xyz;
    }
    [cameraLock unlock];
}

static BOOL IsBaseAttachment(MTLRenderPassAttachmentDescriptor *attachment) {
    return !attachment.level && !attachment.slice && !attachment.depthPlane;
}

static BOOL IsMainCameraDepth(MTLRenderPassDepthAttachmentDescriptor *attachment) {
    id<MTLTexture> depth = attachment.texture;
    return [depth.label isEqualToString:@"InnerTarget of MainCamera(Clone)"] &&
        ValidTexture(depth, MTLPixelFormatDepth32Float) && IsBaseAttachment(attachment);
}

static MFXLightingGeometry *DeferredInputs(GPMWorldFrameContext *frame, MTLRenderPassDescriptor *pass) {
    if (!IsMainCameraDepth(pass.depthAttachment)) return nil;
    MTLRenderPassColorAttachmentDescriptor *base = pass.colorAttachments[0];
    MTLRenderPassColorAttachmentDescriptor *second = pass.colorAttachments[1];
    id<MTLTexture> color = base.texture;
    id<MTLTexture> depth = pass.depthAttachment.texture;
    if (!ValidTexture(color, MTLPixelFormatRG11B10Float) ||
        !ValidTexture(second.texture, MTLPixelFormatRG11B10Float) ||
        !IsBaseAttachment(base) || !IsBaseAttachment(second) || color == second.texture ||
        !SameSize(depth, color) || !SameSize(color, second.texture) ||
        ![color.label isEqualToString:depth.label]) return nil;

    MFXLightingGeometry *geometry = objc_getAssociatedObject(frame, &geometryKey);
    const BOOL stored = [frame hasStoredColor:geometry.normals alongside:nil];
    if (geometry.depth == depth && !geometry.scene && stored) {
        if (ReportOnce(128)) GPMWorldLog(@"lighting geometry matches deferred pass");
        return geometry;
    }
#if defined(GPM_DEVICE_TESTS)
    static atomic_uint unmatched;
    if (atomic_fetch_add(&unmatched,1)<6)
        GPMWorldLog(@"lighting no match frame=%llu geometry=%d depth=%d stored=%d paired=%d",frame.identifier,
            geometry!=nil,geometry.depth==depth,stored,geometry.scene!=nil);
#endif
    if (ReportOnce(2))
        GPMWorldLog(@"scene_lighting inputs waiting geometry=%d depth_match=%d normals_stored=%d",
            geometry != nil, geometry.depth == depth, stored);
    return nil;
}

MTLRenderPassDescriptor *MFXSceneLightingPreparePass(GPMWorldFrameContext *frame, MTLRenderPassDescriptor *pass) {
    if (!PaimoniaSceneLightingNeedsCamera() || !DeferredInputs(frame, pass)) return pass;
    const BOOL discardScene = pass.colorAttachments[0].storeAction == MTLStoreActionDontCare;
    const BOOL discardDiffuse = pass.colorAttachments[1].storeAction == MTLStoreActionDontCare;
    const BOOL discardDepth = pass.depthAttachment.storeAction == MTLStoreActionDontCare;
    if (!discardScene && !discardDiffuse && !discardDepth) return pass;

    // Metal fixes known store actions when it creates the encoder.
    MTLRenderPassDescriptor *retained = [pass copy];
    if (discardScene) retained.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (discardDiffuse) retained.colorAttachments[1].storeAction = MTLStoreActionStore;
    if (discardDepth) retained.depthAttachment.storeAction = MTLStoreActionStore;
    return retained;
}

BOOL MFXSceneLightingRetainsAttachments(id<MTLRenderCommandEncoder> encoder) {
    return PaimoniaSceneLightingNeedsCamera() && objc_getAssociatedObject(encoder, &lightingKey) != nil;
}

id<MTLRenderCommandEncoder> MFXSceneLightingObservePass(GPMWorldFrameContext *frame, id<MTLRenderCommandEncoder> encoder,
                                 MTLRenderPassDescriptor *pass, IMP newRenderEncoder) {
    if (atomic_load(&observedBoundary) && !PaimoniaSceneLightingNeedsCamera()) return encoder;
    if (!IsMainCameraDepth(pass.depthAttachment)) return encoder;
    id<MTLTexture> depth = pass.depthAttachment.texture;
    MTLRenderPassColorAttachmentDescriptor *base = pass.colorAttachments[0];
    MTLRenderPassColorAttachmentDescriptor *second = pass.colorAttachments[1];
    id<MTLTexture> color = base.texture;
    if (!SameSize(depth, color) || !IsBaseAttachment(base)) return encoder;
    if (ValidTexture(color, MTLPixelFormatBGRA8Unorm) &&
        ValidTexture(second.texture, MTLPixelFormatBGRA8Unorm_sRGB) &&
        ValidTexture(pass.colorAttachments[2].texture, MTLPixelFormatBGRA8Unorm_sRGB) &&
        SameSize(color, second.texture) && SameSize(color, pass.colorAttachments[2].texture)) {
        MFXLightingGeometry *geometry = [MFXLightingGeometry new];
        geometry.normals = color;
        geometry.depth = depth;
        geometry.secondGBuffer = second.texture;
        geometry.thirdGBuffer = pass.colorAttachments[2].texture;
        if (ReportOnce(1))
            GPMWorldLog(@"scene_lighting geometry buffers paired width=%lu height=%lu",
                depth.width, depth.height);
        objc_setAssociatedObject(frame, &geometryKey, geometry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if defined(GPM_DEVICE_TESTS)
        static atomic_uint inputFrames;
        if (atomic_fetch_add(&inputFrames,1)<6) GPMWorldLog(@"lighting geometry frame=%llu store=%lu",frame.identifier,
            (unsigned long)base.storeAction);
#endif
        if (PaimoniaSubsurfaceNeedsMaterials()) {
            __weak GPMWorldFrameContext *context = frame;
            return MFXSubsurfaceRecord(encoder, depth, ^id<MTLRenderCommandEncoder>(MTLRenderPassDescriptor *maskPass) {
                id<MTLCommandBuffer> commandBuffer = context.commandBuffer;
                if (!commandBuffer || ![context hasStoredDepthAtBoundary:depth reason:NULL]) return nil;
                return ((id (*)(id, SEL, MTLRenderPassDescriptor *))newRenderEncoder)
                    (commandBuffer, @selector(renderCommandEncoderWithDescriptor:), maskPass);
            }, ^(id<MTLTexture> mask) {
                geometry.diffusionMask = mask;
            });
        }
        return encoder;
    }
    MFXLightingGeometry *geometry = DeferredInputs(frame, pass);
    if (geometry) {
        geometry.scene = color;
        geometry.diffuse = second.texture;
        geometry.tracksMaterialBindings = (EffectiveEffects() & SceneAnalysisEffects) != 0;
        if (geometry.tracksMaterialBindings) atomic_fetch_add_explicit(&materialEncoders, 1, memory_order_relaxed);
        objc_setAssociatedObject(encoder, &lightingKey, geometry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return encoder;
}

static void SnapshotMaterialInputs(MFXLightingGeometry *geometry) {
    if (!geometry.materialLayout || geometry.albedo || geometry.boundNormals != geometry.normals ||
        geometry.boundDepth != geometry.depth) return;
    id<MTLTexture> albedo = geometry.boundAlbedo;
    id<MTLTexture> specular = geometry.boundSpecular;
    if ((albedo == geometry.secondGBuffer && specular == geometry.thirdGBuffer) ||
        (albedo == geometry.thirdGBuffer && specular == geometry.secondGBuffer)) {
        geometry.albedo = albedo;
        geometry.specular = specular;
    }
}

void MFXSceneLightingObservePipeline(id<MTLRenderCommandEncoder> encoder, id<MTLRenderPipelineState> state) {
    const BOOL deferred = [state.label isEqualToString:@"Hidden/Internal-DeferredShading"] ||
        (objc_getAssociatedObject(encoder,&lightingKey) && objc_getAssociatedObject(state,&deferredKey));
    if (!deferred && !MFXSceneLightingTracksMaterialBindings()) return;
    MFXLightingGeometry *geometry = objc_getAssociatedObject(encoder, &lightingKey);
    if (deferred) geometry.deferred = YES;
    if (!geometry.tracksMaterialBindings) return;
    geometry.materialLayout = deferred && objc_getAssociatedObject(state, &materialLayoutKey);
    SnapshotMaterialInputs(geometry);
}

void MFXSceneLightingReflectDeferred(id<MTLRenderPipelineState> state, MTLRenderPipelineReflection *reflection) {
    NSArray<NSString *> *names = @[@"_CameraNormalsTexture", @"_CameraAlbedoTexture",
                                   @"_CameraSpecularTexture", @"_CameraDepthTexture"];
    unsigned matched = 0;
    for (id<MTLBinding> binding in reflection.fragmentBindings) {
        if (binding.isUsed && binding.type == MTLBindingTypeTexture && binding.index < names.count &&
            [binding.name isEqualToString:names[binding.index]]) matched |= 1u << binding.index;
    }
    // The game can clear the label on the compiled state. Its descriptor
    // was checked for the deferred shader before reflection was requested.
    objc_setAssociatedObject(state,&deferredKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (matched == 0xf) objc_setAssociatedObject(state, &materialLayoutKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (ReportOnce(32)) GPMWorldLog(@"lighting deferred reflection slots=%x",matched);
}

BOOL MFXSceneLightingTracksMaterialBindings(void) {
    return atomic_load_explicit(&materialEncoders, memory_order_relaxed) != 0;
}

void MFXSceneLightingObserveFragmentTexture(id<MTLRenderCommandEncoder> encoder, id<MTLTexture> texture, NSUInteger index) {
    MFXLightingGeometry *geometry = objc_getAssociatedObject(encoder, &lightingKey);
    if (!geometry.tracksMaterialBindings) return;
    switch (index) {
        case 0: geometry.boundNormals = texture; break;
        case 1: geometry.boundAlbedo = texture; break;
        case 2: geometry.boundSpecular = texture; break;
        case 3: geometry.boundDepth = texture; break;
    }
    // Other shaders in this encoder can replace every binding before endEncoding.
    SnapshotMaterialInputs(geometry);
}

static void DispatchLighting(id<MTLComputeCommandEncoder> encoder, NSUInteger width, NSUInteger height) {
    [encoder dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}

static void EncodeSceneAnalysis(id<MTLComputeCommandEncoder> compute, MFXLightingGeometry *geometry,
                                MFXLightingTargets *targets, const LightingCamera *camera,
                                MFXLightingTargets *previous, BOOL reprojectScreen,
                                const MFXLightingEnvironment *environment) {
    const LightingCamera old = previous ? previous.historyCamera : (LightingCamera){};
    LightingHistory history = {
        .view = old.view,
        .viewProjection = simd_mul(old.projection, old.view),
        .ageMilliseconds = previous
            ? (uint32_t)MAX(1, MIN(MFXProbeLifetimeMS, lround((CACurrentMediaTime() - previous.historyTime) * 1000)))
            : 0,
        .hasVisibility = old.visibilityAvailable && previous.visibility != nil
    };
    memcpy(history.probeVolumes, old.probeVolumes, sizeof(history.probeVolumes));
    if (camera->effects & MFXLightingIndirect) {
        const MTLSize volume = MTLSizeMake(MFXProbeGridSize, MFXProbeGridSize, MFXProbeGridSize * MFXProbeLevelCount);
        const MTLSize group = MTLSizeMake(4, 4, 4);
        _Static_assert(MFXProbeAreaScale <= UINT32_MAX / (MFXProbeCaptureWidth * MFXProbeCaptureHeight),
                       "Projected patch areas must fit in a single probe accumulator");
        _Static_assert(6 * MFXProbeWeightScale <= UINT32_MAX / (MFXProbeCaptureWidth * MFXProbeCaptureHeight),
                       "Weighted radiance must fit in a single probe accumulator");
        const simd_uint2 grid = { MIN(MFXProbeCaptureWidth, targets.lighting.width),
                                  MIN(MFXProbeCaptureHeight, targets.lighting.height) };
        [compute setComputePipelineState:probeCapture];
        [compute setTexture:geometry.depth atIndex:0];
        [compute setTexture:geometry.normals atIndex:1];
        // The HDR scene contains outgoing surface radiance, including
        // emissive materials. It is sampled before our own composite.
        [compute setTexture:geometry.scene atIndex:2];
        [compute setBuffer:targets.probes offset:0 atIndex:0];
        [compute setBytes:camera length:sizeof(*camera) atIndex:1];
        [compute setBytes:&grid length:sizeof(grid) atIndex:2];
        DispatchLighting(compute, grid.x, grid.y);
        [compute memoryBarrierWithScope:MTLBarrierScopeBuffers];
        if (previous.probes) {
            [compute setComputePipelineState:probeCarry];
            [compute setTexture:geometry.depth atIndex:0];
            [compute setBuffer:targets.probes offset:0 atIndex:0];
            [compute setBuffer:previous.probes offset:0 atIndex:1];
            [compute setBytes:camera length:sizeof(*camera) atIndex:2];
            [compute setBytes:&history length:sizeof(history) atIndex:3];
            [compute dispatchThreads:volume threadsPerThreadgroup:group];
            [compute memoryBarrierWithScope:MTLBarrierScopeBuffers];
        }
        [compute setComputePipelineState:probeResolve];
        [compute setBuffer:targets.probes offset:0 atIndex:0];
        [compute setBuffer:targets.resolvedProbes offset:0 atIndex:1];
        [compute dispatchThreads:volume threadsPerThreadgroup:group];
        if (camera->visibilityAvailable) {
            const NSUInteger side = MFXVisibilityGridSize;
            [compute setComputePipelineState:visibilityUpdate];
            [compute setTexture:geometry.depth atIndex:0];
            [compute setBuffer:targets.visibility offset:0 atIndex:0];
            [compute setBuffer:history.hasVisibility ? previous.visibility : targets.probes offset:0 atIndex:1];
            [compute setBytes:camera length:sizeof(*camera) atIndex:2];
            [compute setBytes:&history length:sizeof(history) atIndex:3];
            [compute dispatchThreads:MTLSizeMake(side, side, side * MFXProbeLevelCount) threadsPerThreadgroup:group];
        }
        [compute memoryBarrierWithScope:MTLBarrierScopeBuffers];
    }
    id<MTLComputePipelineState> pipeline = analysis[camera->effects & SceneAnalysisEffects];
    [compute setComputePipelineState:pipeline];
    [compute setTexture:geometry.scene atIndex:0];
    [compute setTexture:geometry.depth atIndex:1];
    [compute setTexture:geometry.normals atIndex:2];
    [compute setTexture:geometry.diffuse atIndex:3];
    [compute setTexture:targets.lighting atIndex:4];
    [compute setTexture:camera->materialInputs ? geometry.albedo : emptyEffect atIndex:6];
    [compute setTexture:camera->materialInputs ? geometry.specular : emptyEffect atIndex:7];
    [compute setBytes:camera length:sizeof(*camera) atIndex:0];
    [compute setBuffer:targets.resolvedProbes ?: targets.probes offset:0 atIndex:1];
    [compute setBuffer:targets.visibility ?: targets.probes offset:0 atIndex:2];
    if (camera->effects & MFXLightingIndirect)
        [compute setBytes:environment length:sizeof(*environment) atIndex:3];
    // Keep adjacent rays together and give the GPU more independent work
    // while waiting on scattered depth reads. Retain the small-group fallback.
    const NSUInteger rows = pipeline.maxTotalThreadsPerThreadgroup >= 192 ? 24 : 8;
    [compute dispatchThreads:MTLSizeMake(targets.lighting.width, targets.lighting.height, 1)
       threadsPerThreadgroup:MTLSizeMake(8, rows, 1)];
    if (reprojectScreen && targets.stabilized) {
        if (ReportOnce(16))
            GPMWorldLog(@"scene_lighting reprojected previous lighting");
        [compute memoryBarrierWithScope:MTLBarrierScopeTextures];
        [compute setComputePipelineState:stabilize];
        [compute setTexture:targets.lighting atIndex:0];
        [compute setTexture:previous.historyColor atIndex:1];
        [compute setTexture:geometry.depth atIndex:2];
        [compute setTexture:targets.stabilized atIndex:3];
        [compute setBytes:camera length:sizeof(*camera) atIndex:0];
        [compute setBytes:&history length:sizeof(history) atIndex:1];
        DispatchLighting(compute, targets.stabilized.width, targets.stabilized.height);
    }
}

static void EncodeDiffusion(id<MTLComputeCommandEncoder> compute, MFXLightingGeometry *geometry,
                            MFXLightingTargets *targets, const LightingCamera *camera) {
    [compute setComputePipelineState:scatter];
    [compute setTexture:geometry.depth atIndex:1];
    [compute setTexture:geometry.normals atIndex:2];
    [compute setTexture:geometry.diffusionMask atIndex:3];
    [compute setTexture:geometry.diffuse atIndex:4];
    [compute setTexture:geometry.scene atIndex:6];
    [compute setBytes:camera length:sizeof(*camera) atIndex:0];
    for (uint32_t vertical = 0; vertical < 2; ++vertical) {
        [compute setTexture:vertical ? targets.horizontal : geometry.diffuse atIndex:0];
        [compute setTexture:vertical ? targets.scattering : targets.horizontal atIndex:5];
        [compute setBytes:&vertical length:sizeof(vertical) atIndex:1];
        DispatchLighting(compute, targets.scattering.width, targets.scattering.height);
        if (!vertical) [compute memoryBarrierWithScope:MTLBarrierScopeTextures];
    }
}

void MFXSceneLightingFinish(GPMWorldFrameContext *frame, id<MTLRenderCommandEncoder> encoder, IMP newRenderEncoder) {
    MFXLightingGeometry *geometry = objc_getAssociatedObject(encoder, &lightingKey);
    if (!geometry) return;
    if (geometry.tracksMaterialBindings) {
        geometry.tracksMaterialBindings = NO;
        atomic_fetch_sub_explicit(&materialEncoders, 1, memory_order_relaxed);
    }
    objc_setAssociatedObject(encoder, &lightingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!geometry.deferred) {
        if (ReportOnce(64)) GPMWorldLog(@"lighting deferred pipeline was not observed");
        return;
    }
    if (!atomic_exchange(&observedBoundary,true)) GPMWorldLog(@"lighting boundary verified");
    uint32_t effects = EffectiveEffects();
    if (!geometry.diffusionMask) effects &= ~MFXLightingSubsurface;
    if (!effects) { atomic_store(&loggedSelection,0); return; }

    const BOOL storedColor = [frame hasStoredColor:geometry.scene alongside:geometry.diffuse];
    const BOOL storedDepth = [frame hasStoredDepthAtBoundary:geometry.depth reason:NULL];
    if (!storedColor || !storedDepth) {
        if (ReportOnce(4))
            GPMWorldLog(@"scene_lighting inputs discarded stored_color=%d stored_depth=%d",
                storedColor, storedDepth);
        return;
    }

    LightingCamera current;
    MFXLightingEnvironment environment = {};
    MFXFogLights lights = {};
    [cameraLock lock];
    current = camera;
    const CFTimeInterval now = CACurrentMediaTime();
    const BOOL fresh = cameraTime > 0 && now - cameraTime < 0.12;
    if ((effects & (MFXLightingIndirect | MFXLightingFog)) && environmentView == current.viewIdentity &&
        now - environmentTime < 0.75 && simd_distance(environmentPosition, current.inverseView.columns[3].xyz) < 6)
        environment = sceneEnvironment;
    if ((effects & MFXLightingFog) && lightsView == current.viewIdentity &&
        now - lightsTime < 0.5 && simd_distance(lightsPosition, current.inverseView.columns[3].xyz) < 6)
        lights = sceneLights;
    [cameraLock unlock];
    if (!fresh) {
        if (ReportOnce(8)) GPMWorldLog(@"scene_lighting waiting for a current camera matrix");
        return;
    }

    MFXFogFrame fogFrame;
    BOOL sunShafts = NO, hasLamps = NO;
    if (effects & MFXLightingFog) {
        fogFrame = MFXFogForView(&lights, current.view, current.projection, environment);
        sunShafts = fogFrame.sunlight.w > 0;
        for (unsigned i = 0; i < MFXFogCandidateCount && lights.sources[i].positionRange.w; ++i)
            if (lights.sources[i].directionCone.w < 0) { hasLamps = YES; break; }
        if (!hasLamps && !fogFrame.sources[0].positionRange.w && !sunShafts) effects &= ~MFXLightingFog;
        if (!effects) { atomic_store(&loggedSelection,0); return; }
    }
    id<MTLCommandBuffer> buffer = frame.commandBuffer;
    id<MTLDevice> device = buffer.device;
    if (!device || geometry.scene.device != device || geometry.scene.width > 8192 || geometry.scene.height > 8192) return;
    const NSUInteger stride = MAX(2, (MAX(geometry.scene.width, geometry.scene.height) + 1535) / 1536);
    const NSUInteger width = (geometry.scene.width + stride - 1) / stride;
    const NSUInteger height = (geometry.scene.height + stride - 1) / stride;
    current.effects = effects;
    current.materialInputs = [frame hasStoredNormals:geometry.normals albedo:geometry.albedo specular:geometry.specular];
    current.visibilityAvailable = NO;
    if (current.materialInputs && ReportOnce(32))
        GPMWorldLog(@"scene_lighting uses current albedo and specular attachments");
    const unsigned revision = atomic_load(&selectionRevision);
    MFXLightingTargets *previous = nil;
    MFXLightingTargets *targets = AcquireLightingTargets(buffer, width, height, &current, revision, &previous);
    if (!targets) return;
    const uint32_t sceneAnalysis = SceneAnalysisEffects;
    const MTLResourceOptions probeOptions = MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked;
    if (effects & sceneAnalysis) {
        targets.lighting = LightingTarget(targets.lighting, device, MTLPixelFormatRGBA16Float, width, height, @"Paimonia Indirect/Reflection");
        if (targets.probes.device != device)
            targets.probes = [device newBufferWithLength:sizeof(uint32_t) * MFXLightingProbeWords options:probeOptions];
        if (!targets.lighting || !targets.probes) effects &= ~sceneAnalysis;
        if (effects & MFXLightingIndirect) {
            if (targets.resolvedProbes.device != device)
                targets.resolvedProbes = [device newBufferWithLength:sizeof(simd_float4) * MFXLightingResolvedVectors
                                                            options:probeOptions];
            if (!targets.resolvedProbes) effects &= ~MFXLightingIndirect;
            if (visibilityUpdate && targets.visibility.device != device) {
                const NSUInteger cells = MFXVisibilityCellCount * MFXProbeLevelCount;
                targets.visibility = [device newBufferWithLength:sizeof(uint32_t) * cells options:probeOptions];
            }
            current.visibilityAvailable = visibilityUpdate && targets.visibility != nil;
        }
    }
    if (effects & MFXLightingSubsurface) {
        targets.horizontal = LightingTarget(targets.horizontal, device, MTLPixelFormatRGBA16Float, width, height, @"Paimonia Diffusion Horizontal");
        targets.scattering = LightingTarget(targets.scattering, device, MTLPixelFormatRGBA16Float, width, height, @"Paimonia Diffusion");
        if (!targets.horizontal || !targets.scattering) effects &= ~MFXLightingSubsurface;
    }
    if (hasLamps) {
        if (targets.lamps.device != device)
            targets.lamps = [device newBufferWithLength:MFXLampCount * sizeof(MFXFogLamp)
                                               options:probeOptions];
        if (targets.lampVolumes.device != device)
            targets.lampVolumes = [device newBufferWithLength:sizeof(MFXLampSet) options:probeOptions];
        if (targets.lampField.device != device) targets.lampField = MFXNewLampField(device);
        hasLamps = targets.lamps && targets.lampVolumes && targets.lampField;
        if (!hasLamps && !sunShafts && !fogFrame.sources[0].positionRange.w) effects &= ~MFXLightingFog;
    } else {
        targets.lamps = nil;
        targets.lampVolumes = nil;
        targets.lampField = nil;
    }
    if (sunShafts) {
        const NSUInteger side = MAX(geometry.scene.width, geometry.scene.height);
        const NSUInteger step = MAX(3, (side + MFXFogMaxWidth - 1) / MFXFogMaxWidth);
        targets.fog = LightingTarget(targets.fog, device, MTLPixelFormatRGBA16Float,
            (geometry.scene.width + step - 1) / step, (geometry.scene.height + step - 1) / step, @"Paimonia Volumetric Fog");
        if (!targets.fog) {
            sunShafts = NO;
            fogFrame.sunlight = 0;
            if (!hasLamps && !fogFrame.sources[0].positionRange.w) effects &= ~MFXLightingFog;
        }
    } else {
        targets.fog = nil;
    }
    if ((effects & sceneAnalysis) != (current.effects & sceneAnalysis)) previous = nil;
    if (ScreenHistoryMatches(previous, width, height, &current))
        targets.stabilized = LightingTarget(targets.stabilized, device, MTLPixelFormatRGBA16Float,
                                            width, height, @"Paimonia Stabilized Lighting");
    RetainLightingResources(buffer, targets, previous, geometry);
    if (effects & MFXLightingIndirect) {
        id<MTLBlitCommandEncoder> clear = [buffer blitCommandEncoder];
        if (clear) {
            [clear fillBuffer:targets.probes range:NSMakeRange(0, targets.probes.length) value:0];
            [clear endEncoding];
        } else {
            effects &= ~MFXLightingIndirect;
        }
    }
    if (!effects) { atomic_store(&loggedSelection,0); return; }
    if ((effects & sceneAnalysis) != (current.effects & sceneAnalysis)) previous = nil;
    current.effects = effects;
    const BOOL reprojectScreen = ScreenHistoryMatches(previous, width, height, &current);
    id<MTLComputeCommandEncoder> compute = [buffer computeCommandEncoder];
    if (!compute) return;
    compute.label = @"Paimonia Scene Lighting";
    id<MTLTexture> filteredLighting = emptyEffect;
    if (effects & sceneAnalysis) {
        EncodeSceneAnalysis(compute, geometry, targets, &current, previous, reprojectScreen, &environment);
        filteredLighting = (reprojectScreen && targets.stabilized) ? targets.stabilized : targets.lighting;
    }
    if (effects & MFXLightingSubsurface) EncodeDiffusion(compute, geometry, targets, &current);
    if (hasLamps) {
        [compute setComputePipelineState:measureLamps];
        [compute setTexture:geometry.scene atIndex:0];
        [compute setTexture:geometry.depth atIndex:1];
        [compute setBytes:&current length:sizeof(current) atIndex:0];
        [compute setBytes:&fogFrame length:sizeof(fogFrame) atIndex:1];
        [compute setBuffer:targets.lamps offset:0 atIndex:2];
        [compute dispatchThreadgroups:MTLSizeMake(MFXLampColumns, MFXLampRows, 1)
                threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        MFXEncodeLampVolumes(compute, resolveLamps, partitionLamps, integrateLamps, targets.lampVolumes, targets.lampField);
    }
    if (sunShafts) {
        [compute setComputePipelineState:integrateFog];
        [compute setTexture:geometry.depth atIndex:0];
        [compute setTexture:targets.fog atIndex:1];
        [compute setBytes:&current length:sizeof(current) atIndex:0];
        [compute setBytes:&environment length:sizeof(environment) atIndex:1];
        DispatchLighting(compute, targets.fog.width, targets.fog.height);
    }
    [compute endEncoding];

#if defined(GPM_DEVICE_TESTS)
    unsigned measure=atomic_exchange(&measurementStage,0);
    NSUInteger rowBytes=measure ? (geometry.scene.width*4+255)&~(NSUInteger)255 : 0;
    id<MTLBuffer> before=measure ? ReadStoredLighting(buffer,geometry.scene,rowBytes) : nil;
#endif
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = geometry.scene;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    SEL selector = @selector(renderCommandEncoderWithDescriptor:);
    id<MTLRenderCommandEncoder> render = ((id (*)(id, SEL, MTLRenderPassDescriptor *))newRenderEncoder)(buffer, selector, pass);
    if (!render) return;
    render.label = @"Paimonia Scene Lighting Composite";
    [render setRenderPipelineState:composite];
    [render setFragmentTexture:filteredLighting atIndex:0];
    [render setFragmentTexture:geometry.depth atIndex:1];
    [render setFragmentTexture:geometry.diffusionMask ?: emptyMask atIndex:2];
    [render setFragmentTexture:(effects & MFXLightingSubsurface) ? targets.scattering : emptyEffect atIndex:3];
    [render setFragmentTexture:sunShafts ? targets.fog : emptyEffect atIndex:4];
    if (effects & MFXLightingFog) [render setFragmentBytes:&fogFrame length:sizeof(fogFrame) atIndex:1];
    else [render setFragmentBuffer:emptyFog offset:0 atIndex:1];
    [render setFragmentBytes:&current length:sizeof(current) atIndex:0];
    [render drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    if (hasLamps) {
        [render setRenderPipelineState:scatterLamps];
        [render setVertexBytes:&current length:sizeof(current) atIndex:0];
        MFXDrawLampVolumes(render, targets.lampVolumes, targets.lampField);
    }
    [render endEncoding];
#if defined(GPM_DEVICE_TESTS)
    if (measure) CompareLighting(buffer,geometry.scene,before,rowBytes,measure,effects);
#endif
    if (effects & sceneAnalysis) {
        @synchronized (targetPool) {
            targets.historyQueue = buffer.commandQueue;
            targets.historyCamera = current;
            targets.historyTime = CACurrentMediaTime();
            targets.historySequence = frame.identifier;
            targets.historyRevision = revision;
            targets.historyColor = filteredLighting;
        }
    }
    if (GPM_LIGHTING_DIAGNOSTICS && atomic_exchange(&loggedSelection, effects) != effects) {
        GPMWorldLog(@"scene_lighting encoded flags=%u resolution=%lux%lu", effects, width, height);
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
            GPMWorldLog(@"scene_lighting GPU flags=%u completed=%d code=%ld",effects,
                done.status==MTLCommandBufferStatusCompleted,(long)done.error.code);
        }];
    }
}
