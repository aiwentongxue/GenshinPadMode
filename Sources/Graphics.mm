#if defined(GPM_DEVICE_TESTS)
#import "../Tests/WorldSamples.hpp"
#endif
#import "Lighting.hpp"
#import "Game.hpp"
#import "RenderTrial.hpp"
#import "CameraOptions.hpp"
#import "FrameGeneration.hpp"
#import <os/proc.h>
#import <mach/mach.h>
#import "ANRProvider.hpp"
#import "SceneSpatial.hpp"
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#include <dlfcn.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <mutex>
#include <vector>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmCameraTargetsContinuation;
__attribute__((visibility("hidden"))) void *gpmPostProcessContinuation;
void GPMOriginalCameraTargets(void *camera);
void GPMOriginalPostProcess(void *camera);
}

namespace PadMode {
#if defined(GPM_DEVICE_TESTS)
void InstallDeviceRenderGraph(id<MTLDevice> device);
void RunEnhancementChecks(NSString *command,bool world);
void RequestDeviceRenderGraph();
void TrackDeviceRenderPass(id<MTLRenderCommandEncoder> encoder, MTLRenderPassDescriptor *pass);
#endif
namespace {

constexpr GameSymbol graphicsClassSlot = GameSymbol::GraphicsClass;
constexpr GameSymbol cameraRebuild = GameSymbol::CameraRebuild;
constexpr GameSymbol cameraTargets = GameSymbol::CameraTargets;
constexpr GameSymbol postProcess = GameSymbol::PostProcess;
constexpr std::array<GameSymbol, 4> sceneAddresses{GameSymbol::SceneWidth, GameSymbol::SceneHeight, GameSymbol::AlternateWidth, GameSymbol::AlternateHeight};

using Geometry = std::array<int, 4>;
struct Override {
    void *camera = nullptr;
    uint64_t output = 0;
    Geometry native{};
    Geometry applied{};
};

Override ownedScale;
void *fixedScaleTargets;
Geometry rebuildingScene;
bool rebuildingFixedScale;
uint64_t repairedCameraSize;
void *screenWidth, *screenHeight, *rebuild, *fpsRead, *fpsWrite;
int originalFPS = -1;
int appliedFPS;
bool fpsOwned;
bool displayRateOwned;
CAFrameRateRange nativeRate;
bool graphicsReady;
bool refreshOutput = true;
__weak CAMetalLayer *gameLayer;
__weak CADisplayLink *gameLink;
__weak UIView *gameView;
std::atomic<uint64_t> requestedOutput, reportedOutput, reportedCamera;
std::atomic<int> currentFPS;
std::atomic<bool> sawWorld;
std::atomic<bool> spatialEncoded;
std::atomic<double> nativeSpatialCompletion;
bool spatialDevice;
bool spatialProbeDone;
int preferredFPS;
bool requestSpatial;
std::atomic<int> selectedScale;
std::atomic<uint64_t> validPresentations;
std::atomic<bool> confirmingScale;
std::atomic<bool> checkingCadence;
#if defined(GPM_DEVICE_TESTS)
std::atomic<uint64_t> scheduledDrawables, presentedDrawables, zeroPresentationTimes;
#endif
int testFrameTarget;
RenderTrial scaleTrial;
NSString *const scaleTrialKey=@"GPM.RenderTrial";
bool recoveredScale;

void BeginTrial(int value) {
    scaleTrial.arm(value);
    confirmingScale=value!=0;
    if (value) [NSUserDefaults.standardUserDefaults setInteger:value forKey:scaleTrialKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:scaleTrialKey];
}
#if defined(GPM_DEVICE_TESTS)
uint64_t userGraphicsRevision;
std::atomic<uint64_t> reportedPostProcess, reportedTAA;
std::mutex gpuTimeLock;
unsigned gpuTimeEpoch, gpuTimeCount;
double gpuTimeSum;
bool measureGPU;
#endif
void (*originalSetDrawableSize)(CAMetalLayer *, SEL, CGSize);
id<CAMetalDrawable> (*originalNextDrawable)(CAMetalLayer *, SEL);
id<MTLRenderCommandEncoder> (*originalRenderEncoder)(id, SEL, MTLRenderPassDescriptor *);
typedef id<MTLFXSpatialScaler> __attribute__((ns_returns_retained)) (*SpatialFactory)(
    MTLFXSpatialScalerDescriptor *, SEL, id<MTLDevice>);
SpatialFactory originalSpatialFactory;
void (*originalSpatialEncode)(id<MTLFXSpatialScaler>, SEL, id<MTLCommandBuffer>);
Class spatialClass;
CADisplayLink *(*originalCreateDisplayLink)(id, SEL, id, SEL);

uint64_t Dimensions(CGSize size) {
    return (uint64_t)(uint32_t)llround(size.width) << 32 | (uint32_t)llround(size.height);
}

CGSize Size(uint64_t value) {
    return CGSizeMake((uint32_t)(value >> 32), (uint32_t)value);
}

bool ValidScale(NSInteger percentage) {
    return std::find(RenderScalePercentages.begin(), RenderScalePercentages.end(), percentage) !=
        RenderScalePercentages.end();
}

int SavedScale() {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:@"GPM.RenderScalePercent"]) {
        NSInteger percentage = [defaults integerForKey:@"GPM.RenderScalePercent"];
        return ValidScale(percentage) ? static_cast<int>(percentage) : 0;
    }
    constexpr std::array<int, 5> previousPercentages{0, 60, 80, 90, 100};
    NSInteger index = [defaults integerForKey:@"GPM.RenderScale"];
    return index >= 0 && index < static_cast<NSInteger>(previousPercentages.size()) ? previousPercentages[index] : 0;
}

bool ValidFrameRate(NSInteger target) {
    return target == 0 || target == 60 || target == 120;
}

int ReadInteger(void *method, int fallback = 0) {
    const auto *value = static_cast<const char *>(Call(method));
    return value ? *reinterpret_cast<const int *>(value + 16) : fallback;
}

int EvenDimension(double value) {
    return static_cast<int>(2 * std::lround(value / 2));
}

uint64_t CameraDimensions(uint64_t width, uint64_t height, uint64_t depthWidth, uint64_t depthHeight) {
    return width << 48 | height << 32 | depthWidth << 16 | depthHeight;
}

int DesiredFrameTarget() {
    const int target = testFrameTarget ? testFrameTarget : preferredFPS;
    if (target == 120 && !CanRequest120()) return 0;
    return target;
}

Geometry ReadScene() {
    Geometry result{};
    for (size_t i = 0; i < result.size(); ++i) result[i] = *GameAddress<int *>(sceneAddresses[i]);
    return result;
}

void WriteScene(const Geometry &geometry) {
    for (size_t i = 0; i < geometry.size(); ++i) *GameAddress<int *>(sceneAddresses[i]) = geometry[i];
}

void ScaleSceneTargets(void *targets, void (*originalEntry)(void *), bool rebuilding) {
    if (!targets || !NSThread.isMainThread || !selectedScale.load()) {
        originalEntry(targets);
        return;
    }
    const bool capture = rebuilding && rebuildingFixedScale && sawWorld.load();
    if (!capture && targets != fixedScaleTargets) {
        originalEntry(targets);
        return;
    }
    auto *bytes = static_cast<char *>(targets);
    const auto &scene = capture ? rebuildingScene : ownedScale.applied;
    if (*reinterpret_cast<int *>(bytes + 0x94) != scene[0] ||
        *reinterpret_cast<int *>(bytes + 0x98) != scene[1]) {
        originalEntry(targets);
        return;
    }
    if (capture) fixedScaleTargets = targets;
    // Supply the same scene size to camera allocation and post-processing.
    // The game's own scale remains available for the default mode.
    auto *secondary = reinterpret_cast<float *>(bytes + 0x168);
    const float original = *secondary;
    if (bytes[0x160] != 1 || !std::isfinite(original) || original < .25f || original >= 1.f) {
        originalEntry(targets);
        return;
    }
    *secondary = 1.f;
    originalEntry(targets);
    if (*secondary == 1.f) *secondary = original;
    if (rebuilding) Log(@"camera rebuild bypassed secondary input scale=%.3f", original);
}

void RebuildCameraTargets(void *targets) {
    ScaleSceneTargets(targets, GPMOriginalCameraTargets, true);
}

void BeginPostProcess(void *targets) {
    BeforeWorldCull(targets);
    ScaleSceneTargets(targets, GPMOriginalPostProcess, false);
    AfterWorldCull(targets);
}

bool FindGraphics() {
    void *type = *GameAddress<void **>(graphicsClassSlot);
    if (!type) return false;
    void *screen = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Screen");
    if (!screen) return false;
    const auto cls = GameAddress<const char *(*)(void *)>(GameSymbol::ClassName);
    if (strcmp(cls(type), GameNames().graphics)) return false;
    rebuild = FindMethod(type, GameNames().applyCamera, 1);
    if (!rebuild || MethodCode(rebuild) != GameAddress<void *>(cameraRebuild)) return false;
    screenWidth = FindMethod(screen, "get_width", 0);
    screenHeight = FindMethod(screen, "get_height", 0);
    return screenWidth && screenHeight;
}

void ApplyScale(void *camera) {
    const int unityWidth = ReadInteger(screenWidth);
    const int unityHeight = ReadInteger(screenHeight);
    if (unityWidth <= 0 || unityHeight <= 0) return;
    const uint64_t output = requestedOutput.load();
    const CGSize pixels = Size(output);
    const Geometry current = ReadScene();
    if (current[0] <= 0 || current[1] <= 0 || !output || !camera) return;

    const int scale = selectedScale.load();
    const bool own = ownedScale.camera && ownedScale.applied == current;
    if (!scale && !own) {
        ownedScale = {};
        fixedScaleTargets = nullptr;
        repairedCameraSize = 0;
        return;
    }
    // The Unity screen and drawable must agree before changing camera targets.
    if (scale && (fabs(unityWidth - pixels.width) > 2 || fabs(unityHeight - pixels.height) > 2)) return;
    const double ratio = scale / 100.0;
    const int width = EvenDimension(pixels.width * ratio);
    const int height = EvenDimension(pixels.height * ratio);
    const Geometry desired = scale ? Geometry{width, height, width, height} : ownedScale.native;
    if (desired[0] < 32 || desired[1] < 32 || desired[0] > 4096 || desired[1] > 4096) return;
    if (scale && desired == current && own && ownedScale.camera == camera && ownedScale.output == output) {
        const uint64_t actual = reportedCamera.load();
        if (actual == CameraDimensions(width, height, width, height)) {
            repairedCameraSize = 0;
            return;
        }
        if (!actual || repairedCameraSize == actual) return;
        repairedCameraSize = actual;
        Log(@"rebuilding scene after game reapplied its render targets");
    } else {
        repairedCameraSize = 0;
    }

    WriteScene(desired);
    void *previousTargets = fixedScaleTargets;
    if (ownedScale.camera != camera || !scale) fixedScaleTargets = nullptr;
    rebuildingScene = desired;
    rebuildingFixedScale = scale != 0;
    void *arguments[] = {camera};
    bool success;
    Call(rebuild, nullptr, arguments, &success);
    rebuildingFixedScale = false;
    if (!success) {
        WriteScene(current);
        fixedScaleTargets = previousTargets;
        Log(@"camera rebuild rejected");
        return;
    }
    ownedScale = scale ? Override{camera, output, own ? ownedScale.native : current, desired} : Override{};
    Log(@"render scale=%.1f requested=%dx%d output=%dx%d",
        ratio, desired[0], desired[1], unityWidth, unityHeight);
}

void RequestDisplayRate() {
    if (@available(iOS 15.0, *)) {
        CADisplayLink *link = gameLink;
        if (!link) return;
        const int target = DesiredFrameTarget();
        if (target) {
            const CAFrameRateRange actual = link.preferredFrameRateRange;
            if (!displayRateOwned) {
                nativeRate = actual;
                displayRateOwned = true;
            }
            if (actual.preferred != target || actual.maximum != target || actual.minimum != 60) {
                link.preferredFrameRateRange = CAFrameRateRangeMake(60, target, target);
                Log(@"display link range=%.0f..%.0f preferred=%.0f", link.preferredFrameRateRange.minimum,
                    link.preferredFrameRateRange.maximum, link.preferredFrameRateRange.preferred);
            }
        } else if (displayRateOwned) {
            link.preferredFrameRateRange = nativeRate;
            displayRateOwned = false;
        }
    }
}

CADisplayLink *CreateDisplayLink(id type, SEL selector, id target, SEL callback) {
    CADisplayLink *link = originalCreateDisplayLink(type, selector, target, callback);
    if (!target || !callback || !NSThread.isMainThread) return link;
    NSString *name = NSStringFromClass(object_getClass(target));
    if (![name hasPrefix:@"Unity"] && ![name hasPrefix:@"MiHoYoDisplayLink"]) return link;
    IMP callbackImplementation = class_getMethodImplementation(object_getClass(target), callback);
    Dl_info location{};
    if (!callbackImplementation || !dladdr(reinterpret_cast<void *>(callbackImplementation), &location) ||
        location.dli_fbase != _dyld_get_image_header(0)) return link;
    gameLink = link;
    displayRateOwned = false;
    Log(@"game display link class=%@ callback=%s", name, sel_getName(callback));
    RequestDisplayRate();
    return link;
}

void ApplyFPS() {
    if (!fpsWrite) {
        void *application = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Application");
        fpsRead = FindMethod(application, "get_targetFrameRate", 0);
        fpsWrite = FindMethod(application, "set_targetFrameRate", 1);
    }
    if (!fpsWrite || !fpsRead) return;
    const int requested = DesiredFrameTarget();
    const int actual = ReadInteger(fpsRead, -1);
    if (!fpsOwned && !requested) {
        if (currentFPS.exchange(actual) != actual) Log(@"fps game_target=%d", actual);
        RequestDisplayRate();
        return;
    }
    if (!fpsOwned || actual != appliedFPS) originalFPS = actual;
    int target = requested ? requested : originalFPS;
    if (actual != target) {
        void *args[] = {&target};
        bool success;
        Call(fpsWrite, nullptr, args, &success);
        if (!success) return;
    }
    const int applied = ReadInteger(fpsRead, -1);
    if (currentFPS.exchange(applied) != applied)
        Log(@"fps requested=%d unity_target=%d display_max=%ld", target, applied,
            (long)GameWindow().screen.maximumFramesPerSecond);
    fpsOwned = requested != 0;
    appliedFPS = applied;
    RequestDisplayRate();
}

#if defined(GPM_DEVICE_TESTS)
struct PresentationSamples {
    std::mutex mutex;
    double start = 0, last = 0;
    std::vector<double> intervals;
    bool world = false;
    int target = 0;
    int scale = 0;

    void record(double time, bool inWorld, int fps, int option) {
        if (time <= 0) return;
        std::lock_guard guard(mutex);
        if (time <= last) return;
        if (!start || time - last > 0.5 || inWorld != world || fps != target || scale != option) {
            start = time;
            intervals.clear();
            world = inWorld;
            target = fps;
            scale = option;
        } else {
            intervals.push_back(time - last);
        }
        last = time;
        if (time - start < 10 || intervals.empty()) return;
        const double count = intervals.size();
        const double measured = count / (time - start);
        std::sort(intervals.begin(), intervals.end());
        const double p50 = intervals[(intervals.size() - 1) / 2] * 1000;
        const double p95 = intervals[(intervals.size() - 1) * 95 / 100] * 1000;
        Log(@"presented scene=%s target=%d scale=%.1f frames=%lu seconds=%.2f fps=%.2f p50_ms=%.2f p95_ms=%.2f thermal=%ld",
            world ? "world" : "menu", target, scale / 100.0, (unsigned long)intervals.size(), time - start,
            measured, p50, p95, (long)NSProcessInfo.processInfo.thermalState);
        start = time;
        intervals.clear();
    }
} samples;
#endif

bool IsGameLayer(CAMetalLayer *layer) {
    if (gameLayer == layer) return true;
    id delegate = layer.delegate;
    if (!delegate) return false;
    NSString *className = NSStringFromClass(object_getClass(delegate));
    return [className hasPrefix:@"Unity"] && [delegate isKindOfClass:UIView.class];
}

void SetDrawableSize(CAMetalLayer *layer, SEL selector, CGSize size) {
    const auto target = requestedOutput.load();
    if (target && IsGameLayer(layer)) size = Size(target);
    originalSetDrawableSize(layer, selector, size);
}

id<CAMetalDrawable> NextDrawable(CAMetalLayer *layer, SEL selector) {
    if (PreparingSecondDrawable()) return originalNextDrawable(layer,selector);
    bool game = IsGameLayer(layer);
    if (game) PrepareInterpolation(layer);
    const auto target = requestedOutput.load();
    if (game && target && Dimensions(layer.drawableSize) != target)
        originalSetDrawableSize(layer, @selector(setDrawableSize:), Size(target));
    id<CAMetalDrawable> drawable = originalNextDrawable(layer, selector);
    if (game && drawable) {
        id<MTLTexture> texture = drawable.texture;
        MarkSceneDrawable(texture);
        MarkInterpolationDrawable(drawable);
        uint64_t size = Dimensions(CGSizeMake(texture.width, texture.height));
        if (reportedOutput.exchange(size) != size) {
            Log(@"drawable %lux%lu", texture.width, texture.height);
        }
#if defined(GPM_DEVICE_TESTS)
        const bool world = sawWorld.load();
        const int targetFPS = currentFPS.load();
        const int scale = selectedScale.load();
        ++scheduledDrawables;
        [drawable addPresentedHandler:^(id<MTLDrawable> presented) {
            ++presentedDrawables;
            double time = presented.presentedTime;
            if (time <= 0) ++zeroPresentationTimes;
            else ++validPresentations;
            samples.record(time, world, targetFPS, scale);
        }];
#else
        if (confirmingScale.load(std::memory_order_relaxed) || checkingCadence.load(std::memory_order_relaxed)) {
            [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
                if (shown.presentedTime > 0) ++validPresentations;
            }];
        }
#endif
    }
    return drawable;
}

id<MTLRenderCommandEncoder> RenderEncoder(id buffer, SEL selector, MTLRenderPassDescriptor *pass) {
    pass=InterpolationPass(buffer,pass,sawWorld.load());
    pass=PrepareLighting(buffer,pass,sawWorld.load());
    id<MTLTexture> color = pass.colorAttachments[0].texture;
    NSString *label = color.label;
#if defined(GPM_DEVICE_TESTS)
    if (sawWorld.load()) SampleSpatialPass(buffer,pass);
    if ([label isEqualToString:@"Context Medium Buffer 2"])
        reportedPostProcess = Dimensions(CGSizeMake(color.width, color.height));
    if ([label hasPrefix:@"TAART"])
        reportedTAA = Dimensions(CGSizeMake(color.width, color.height));
#endif
    if ([label isEqualToString:@"InnerTarget of MainCamera(Clone)"]) {
        id<MTLTexture> depth = pass.depthAttachment.texture;
        const uint64_t dims = CameraDimensions(color.width, color.height, depth.width, depth.height);
        if (reportedCamera.exchange(dims) != dims)
            Log(@"main_camera color=%lux%lu depth=%lux%lu", color.width, color.height, depth.width, depth.height);
#if defined(GPM_DEVICE_TESTS)
        unsigned epoch;
        {
            std::lock_guard guard(gpuTimeLock);
            epoch = measureGPU ? gpuTimeEpoch : 0;
        }
        if (epoch) {
            [buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                if (completed.status != MTLCommandBufferStatusCompleted) return;
                const double milliseconds = (completed.GPUEndTime - completed.GPUStartTime) * 1000;
                if (milliseconds <= 0 || milliseconds > 200) return;
                std::lock_guard guard(gpuTimeLock);
                if (epoch != gpuTimeEpoch) return;
                gpuTimeSum += milliseconds;
                ++gpuTimeCount;
            }];
        }
#endif
    }
    const double lastNative = nativeSpatialCompletion.load();
    const bool usingNative = lastNative > 0 && CACurrentMediaTime() - lastNative < 1;
    id spatial = usingNative || !pass ? nil : PrepareSceneSpatial(buffer, pass, sawWorld.load());
    id<MTLRenderCommandEncoder> encoder = originalRenderEncoder(buffer, selector, pass);
    ObserveSamplerEncoder(encoder);
    if (spatial) AttachSceneSpatial(encoder, spatial);
#if defined(GPM_DEVICE_TESTS)
    TrackDeviceRenderPass(encoder, pass);
#endif
    return BindLighting(buffer,encoder,pass,reinterpret_cast<IMP>(originalRenderEncoder));
}

void EncodeSpatial(id<MTLFXSpatialScaler> scaler, SEL selector, id<MTLCommandBuffer> buffer) {
    if (![scaler.outputTexture.label isEqualToString:sceneSpatialLabel] && sawWorld.load()) {
        nativeSpatialCompletion = CACurrentMediaTime();
        ObserveNativeSpatial();
        static std::atomic<uint64_t> lastInput;
        auto dims=Dimensions(CGSizeMake(scaler.colorTexture.width,scaler.colorTexture.height));
        if (!spatialEncoded.exchange(true) || dims!=lastInput)
            Log(@"spatial game native input=%lux%lu output=%lux%lu", scaler.colorTexture.width,
                scaler.colorTexture.height, scaler.outputTexture.width, scaler.outputTexture.height);
        lastInput=dims;
    }
    originalSpatialEncode(scaler, selector, buffer);
}

id<MTLFXSpatialScaler> __attribute__((ns_returns_retained)) MakeSpatial(
        MTLFXSpatialScalerDescriptor *descriptor, SEL selector, id<MTLDevice> device) {
    id<MTLFXSpatialScaler> scaler = originalSpatialFactory(descriptor, selector, device);
    if (scaler) {
        Class type = object_getClass(scaler);
        SEL encode = @selector(encodeToCommandBuffer:);
        Method method = class_getInstanceMethod(type, encode);
        if (!spatialClass && method) {
            spatialClass = type;
            originalSpatialEncode = reinterpret_cast<decltype(originalSpatialEncode)>(method_getImplementation(method));
            class_replaceMethod(type, encode, (IMP)EncodeSpatial, method_getTypeEncoding(method));
        }
    }
    return scaler;
}

void ProbeMetalFX(id<MTLDevice> device) {
    const bool supports = device && [MTLFXSpatialScalerDescriptor supportsDevice:device];
    const bool supportsTemporal = device && [MTLFXTemporalScalerDescriptor supportsDevice:device];
    Log(@"metal device spatial=%d temporal=%d", supports, supportsTemporal);
    if (!supports) {
        spatialProbeDone = true;
        return;
    }
    auto *descriptor = [MTLFXSpatialScalerDescriptor new];
    descriptor.inputWidth = descriptor.inputHeight = 64;
    descriptor.outputWidth = descriptor.outputHeight = 128;
    descriptor.colorTextureFormat = descriptor.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
    descriptor.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
    id<MTLFXSpatialScaler> scaler = [descriptor newSpatialScalerWithDevice:device];
    if (!scaler) { spatialProbeDone = true; return; }
    MTLTextureDescriptor *input = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
        width:64 height:64 mipmapped:NO];
    input.storageMode = MTLStorageModePrivate;
    input.usage = scaler.colorTextureUsage | MTLTextureUsageRenderTarget;
    MTLTextureDescriptor *output = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
        width:128 height:128 mipmapped:NO];
    output.storageMode = MTLStorageModePrivate;
    output.usage = scaler.outputTextureUsage;
    scaler.colorTexture = [device newTextureWithDescriptor:input];
    scaler.outputTexture = [device newTextureWithDescriptor:output];
    id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
    if (!scaler.colorTexture || !scaler.outputTexture || !buffer) { spatialProbeDone = true; return; }
    MTLRenderPassDescriptor *clear = [MTLRenderPassDescriptor renderPassDescriptor];
    clear.colorAttachments[0].texture = scaler.colorTexture;
    clear.colorAttachments[0].loadAction = MTLLoadActionClear;
    clear.colorAttachments[0].storeAction = MTLStoreActionStore;
    clear.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.5, 0.8, 1);
    [[buffer renderCommandEncoderWithDescriptor:clear] endEncoding];
    [scaler encodeToCommandBuffer:buffer];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            spatialDevice = result.status == MTLCommandBufferStatusCompleted;
            spatialProbeDone = true;
            Log(@"metal spatial probe completed=%d", spatialDevice);
            Method method = class_getInstanceMethod(MTLFXSpatialScalerDescriptor.class, @selector(newSpatialScalerWithDevice:));
            if (spatialDevice && method)
                originalSpatialFactory = reinterpret_cast<SpatialFactory>(method_setImplementation(method, (IMP)MakeSpatial));
            SetSceneSpatialEnabled(spatialDevice && requestSpatial);
        });
    }];
    [buffer commit];
}

void TrackRenderView(UIView *view) {
    if (!view) return;
    if (IsGameLayer((CAMetalLayer *)view.layer) && [view.layer isKindOfClass:CAMetalLayer.class]) {
        gameView = view;
        gameLayer = (CAMetalLayer *)view.layer;
        return;
    }
    for (UIView *child in view.subviews) {
        TrackRenderView(child);
        if (gameView) return;
    }
}

#if defined(GPM_DEVICE_TESTS)
void StartGPUStage() {
    std::lock_guard guard(gpuTimeLock);
    ++gpuTimeEpoch;
    gpuTimeCount = 0;
    gpuTimeSum = 0;
    measureGPU = true;
}

void ReportGPUStage(const char *stage) {
    std::lock_guard guard(gpuTimeLock);
    measureGPU = false;
    if (gpuTimeCount) Log(@"qa stage=%s camera_command_ms=%.3f samples=%u",
                         stage, gpuTimeSum / gpuTimeCount, gpuTimeCount);
}

void RunDeviceChecks(bool world) {
    struct Stage { int scale; int fps; double seconds; const char *title; int spatial = -1; };
    static constexpr Stage scalesRoute[] = {
        {0, 60, 7, "default"}, {50, 60, 7, "0.5"}, {60, 60, 7, "0.6"}, {70, 60, 7, "0.7"},
        {80, 60, 7, "0.8"}, {90, 60, 7, "0.9"}, {100, 60, 7, "1.0"}, {0, 60, 7, "restore"}
    };
    static constexpr Stage frameRoute[] = {
        {60, 120, 12, "120fps"}, {60, 60, 12, "60fps"}, {60, 120, 22, "120fps-restore"}
    };
    static constexpr Stage lowScaleFrameRoute[] = {
        {50, 120, 14, "120fps-0.5", 0}, {50, 60, 14, "60fps-0.5", 0},
        {50, 120, 32, "120fps-0.5-restore", 0}
    };
    static constexpr Stage graphRoute[] = {{60, 60, 7, "graph"}};
    static constexpr Stage nativeGraphRoute[] = {{100, 60, 7, "graph1"}};
    static constexpr Stage spatialRoute[] = {
        {60, 60, 14, "spatial-off", 0}, {60, 60, 14, "spatial-on", 1}
    };
    static constexpr Stage defaultSpatialRoute[] = {
        {0, 60, 14, "spatial-default-off", 0}, {0, 60, 14, "spatial-default-on", 1}
    };
    static const Stage *route;
    static size_t length, revision;
    static uint64_t selectionRevision;
    static SceneSpatialStats priorSpatial;
    static FrameCounts priorFrames;
    static double measureAfter;
    static double started, worldSince;
    static bool graphArmed, needHUD;
    static NSString *requestSeen;
    static NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/GenshinPadModeQA.txt"];
    const auto restoreChoices = [] {
        selectedScale = SavedScale();
        testFrameTarget = 0;
        SetSceneSpatialEnabled(spatialDevice && requestSpatial);
    };
    if (route && selectionRevision != userGraphicsRevision) {
        restoreChoices();
        route = nullptr;
        ReportGPUStage("settings-changed");
        Log(@"qa cancelled after a manual graphics setting change");
    }
    NSString *command = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nullptr];
    bool newCommand=command.length && command.length<120 && ![command isEqualToString:requestSeen];
    RunEnhancementChecks(newCommand ? command : nil,world);
    if (newCommand) {
        requestSeen = command;
        // The host verifies the copied file after writing it. Deleting it
        // synchronously can make a successful transfer appear to fail.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
            NSString *current=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            if ([current isEqualToString:command]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        });
        if (route) {
            restoreChoices();
            ReportGPUStage("replaced");
        }
        route = nullptr;
        if ([command hasPrefix:@"scales "]) { route = scalesRoute; length = std::size(scalesRoute); }
        if ([command hasPrefix:@"fps "]) { route = frameRoute; length = std::size(frameRoute); }
        if ([command hasPrefix:@"fps-0.5 "]) { route = lowScaleFrameRoute; length = std::size(lowScaleFrameRoute); }
        if ([command hasPrefix:@"graph "]) { route = graphRoute; length = std::size(graphRoute); }
        if ([command hasPrefix:@"graph1 "]) { route = nativeGraphRoute; length = std::size(nativeGraphRoute); }
        if ([command hasPrefix:@"spatial-ab "]) { route = spatialRoute; length = std::size(spatialRoute); }
        if ([command hasPrefix:@"spatial-default-ab "]) { route = defaultSpatialRoute; length = std::size(defaultSpatialRoute); }
        if ([command hasPrefix:@"hud "]) needHUD = true;
        if ([command hasPrefix:@"pointer-probe "]) ShowPointerLockProbe(false);
        if ([command hasPrefix:@"pointer-center "]) ShowPointerLockProbe(true);
        if (route) {
            selectionRevision = userGraphicsRevision;
            revision = 0;
            started = worldSince = 0;
            graphArmed = false;
            Log(@"qa queued=%s stages=%lu", route[0].title, (unsigned long)length);
        }
    }
    if (!world || !graphicsReady || !reportedCamera.load()) {
        worldSince = 0;
        if (route && started) {
            restoreChoices();
            started = 0;
            ReportGPUStage("paused");
            Log(@"qa paused until the gameplay camera returns");
        }
        return;
    }
    if (needHUD) {
        needHUD = false;
        InspectTouchHUD();
    }
    if (!route) return;
    double now = CACurrentMediaTime();
    if (!worldSince) worldSince = now;
    if (!started && now - worldSince < 1.1) return;
    const bool captureGraph = route == graphRoute || route == nativeGraphRoute ||
        (route == scalesRoute && route[revision].scale == 100);
    if (started && captureGraph && !graphArmed && now - started > 1.2) {
        graphArmed = true;
        RequestDeviceRenderGraph();
    }
    if (started && !measureAfter && now-started>1.5) {
        // Skip in-flight drawables at the old resolution and new history prime.
        priorFrames=DisplayCounts();
        measureAfter=now;
    }
    if (started && now - started < route[revision].seconds) return;
    if (started) {
        const uint64_t camera = reportedCamera.load();
        const CGSize output = Size(reportedOutput.load());
        const CGSize post = Size(reportedPostProcess.load()), taa = Size(reportedTAA.load());
        if (measureAfter && now>measureAfter) {
            const auto counts=DisplayCounts();
            Log(@"qa output stage=%s seconds=%.3f generated=%llu mid=%llu real=%llu pairs=%llu dropped=%llu thermal=%ld",
                route[revision].title,now-measureAfter,counts.generated-priorFrames.generated,counts.mid-priorFrames.mid,
                counts.real-priorFrames.real,counts.pairs-priorFrames.pairs,counts.dropped-priorFrames.dropped,
                (long)NSProcessInfo.processInfo.thermalState);
        }
        Log(@"qa stage=%s observed_color=%llux%llu depth=%llux%llu post=%.0fx%.0f taa=%.0fx%.0f drawable=%.0fx%.0f callbacks=%llu/%llu zero_time=%llu",
            route[revision].title, camera >> 48, (camera >> 32) & 0xffff,
            (camera >> 16) & 0xffff, camera & 0xffff, post.width, post.height, taa.width, taa.height,
            output.width, output.height,
            (unsigned long long)presentedDrawables.load(), (unsigned long long)scheduledDrawables.load(),
            (unsigned long long)zeroPresentationTimes.load());
        if (route == frameRoute || route == lowScaleFrameRoute) {
            CADisplayLink *link = gameLink;
            if (link) {
                CAFrameRateRange range = link.preferredFrameRateRange;
                Log(@"qa frame target=%d unity=%d display=%.0f..%.0f preferred=%.0f",
                    route[revision].fps, currentFPS.load(), range.minimum, range.maximum, range.preferred);
            }
        }
        ReportGPUStage(route[revision].title);
        if (route == spatialRoute || route == defaultSpatialRoute) {
            const auto measured = ReadSceneSpatialStats();
            const auto frames = measured.frames - priorSpatial.frames;
            const auto samples = measured.gpuSamples - priorSpatial.gpuSamples;
            NSString *elapsed = samples ? [NSString stringWithFormat:@"%.3f",
                (measured.commandGPUSeconds - priorSpatial.commandGPUSeconds) * 1000 / samples] : @"n/a";
            Log(@"qa spatial stage=%s frames=%llu composite_command_ms=%@ failed=%d",
                route[revision].title, frames, elapsed, SceneSpatialFailed());
        }
        if (++revision == length) {
            restoreChoices();
            route = nullptr;
            Log(@"qa complete, preferences restored");
            return;
        }
    }
    started = now;
    measureAfter=0;
    selectedScale = route[revision].scale;
    testFrameTarget = route[revision].fps;
    const int spatial = route[revision].spatial;
    SetSceneSpatialEnabled(spatialDevice && (spatial < 0 ? requestSpatial : spatial != 0));
    priorSpatial = ReadSceneSpatialStats();
    reportedPostProcess = 0;
    reportedTAA = 0;
    StartGPUStage();
    Log(@"qa begin=%s seconds=%.0f", route[revision].title, route[revision].seconds);
}
#endif

void RefreshGraphics() {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
#if defined(GPM_DEVICE_TESTS)
    static CFTimeInterval sampleAt;
    if (CACurrentMediaTime() > sampleAt) {
        sampleAt = CACurrentMediaTime() + 5;
        if (ANRChosen() && gameLink) {
            CADisplayLink *frameClock=gameLink;
            CAFrameRateRange r=frameClock.preferredFrameRateRange;
            Log(@"base cadence range=%.0f..%.0f preferred=%.0f interval_ms=%.3f max_drawables=%lu",
                r.minimum,r.maximum,r.preferred,(frameClock.targetTimestamp-frameClock.timestamp)*1000.,gameLayer.maximumDrawableCount);
        }
        task_vm_info_data_t stats{};
        mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
        if (task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&stats,&n)==KERN_SUCCESS)
            Log(@"memory available=%llu footprint=%llu thermal=%ld", (unsigned long long)(os_proc_available_memory()>>20),
                (unsigned long long)(stats.phys_footprint>>20), (long)NSProcessInfo.processInfo.thermalState);
    }
#endif
    if (!gameLayer) TrackRenderView(GameWindow().rootViewController.view);
    CGSize output = NativeOutput();
    if (output.width > 0 && output.height > 0) {
        uint64_t dimensions = Dimensions(output);
        if (requestedOutput.exchange(dimensions) != dimensions || refreshOutput) {
            refreshOutput = false;
            Log(@"screen target=%.0fx%.0f max_hz=%ld", output.width, output.height,
                (long)GameWindow().screen.maximumFramesPerSecond);
        }
    }
    if (*GameAddress<void **>(graphicsClassSlot) == nullptr || !reportedOutput.load()) return;
    if (!graphicsReady && (graphicsReady = FindGraphics())) Log(@"native graphics ready");
    void *camera = MainCamera();
    const bool world = IsWorldCamera(camera);
    sawWorld = world;
    TrackCamera(camera,world);
#if defined(GPM_DEVICE_TESTS)
    if (graphicsReady) CheckBindings();
    RunDeviceChecks(world);
#endif
    if (graphicsReady) UpdateGraphicsOptions();
    if (graphicsReady && world) ApplyScale(camera);
    if (scaleTrial.scale && !testFrameTarget && world && ownedScale.camera==camera) {
        auto &dims=ownedScale.applied;
        const uint64_t expected=CameraDimensions(dims[0],dims[1],dims[2],dims[3]);
        if (scaleTrial.confirm(expected,reportedCamera.load(),validPresentations.load(),
                               CACurrentMediaTime())) {
            confirmingScale=false;
            [NSUserDefaults.standardUserDefaults removeObjectForKey:scaleTrialKey];
            Log(@"render scale confirmed=%d",selectedScale.load());
        }
    } else if (scaleTrial.scale) scaleTrial.started=-1;
    ApplyFPS();
    checkingCadence=UpdateFrameConditions(world,currentFPS.load(),validPresentations.load());
}

}  // namespace

UIView *GameRenderView() { return gameView; }

void InitializeGraphics() {
    gpmCameraTargetsContinuation = GameAddress<void *>(cameraTargets, GameHookSize);
    gpmPostProcessContinuation = GameAddress<void *>(postProcess, GameHookSize);
    GameHookSlot(GameHook::CameraTargets) = reinterpret_cast<void *>(RebuildCameraTargets);
    GameHookSlot(GameHook::PostProcess) = reinterpret_cast<void *>(BeginPostProcess);
}

void SetRenderScale(int percentage) {
    if (!ValidScale(percentage)) return;
    recoveredScale=false;
    if (selectedScale!=percentage || !percentage) BeginTrial(percentage);
    selectedScale = percentage;
    [NSUserDefaults.standardUserDefaults setInteger:percentage forKey:@"GPM.RenderScalePercent"];
#if defined(GPM_DEVICE_TESTS)
    ++userGraphicsRevision;
#endif
    RefreshGraphics();
}

int RenderScale() { return selectedScale.load(); }
bool GraphicsReady() { return graphicsReady; }
void SetFrameRate(int target) {
    if (!ValidFrameRate(target) || (target == 120 && !CanRequest120())) return;
    preferredFPS = target;
    [NSUserDefaults.standardUserDefaults setInteger:target forKey:@"GPM.FrameTarget"];
#if defined(GPM_DEVICE_TESTS)
    ++userGraphicsRevision;
#endif
    RefreshGraphics();
}

int FrameRate() { return preferredFPS; }
bool CanRequest120() { return GameWindow().screen.maximumFramesPerSecond >= 120; }
void SetSpatial(bool enabled) {
    if (enabled && !SpatialAvailable()) return;
    requestSpatial = enabled;
    [NSUserDefaults.standardUserDefaults setBool:requestSpatial forKey:@"GPM.Spatial"];
    spatialEncoded = false;
    SetSceneSpatialEnabled(requestSpatial);
#if defined(GPM_DEVICE_TESTS)
    ++userGraphicsRevision;
#endif
    Log(@"spatial selected=%d", enabled);
}
bool Spatial() { return requestSpatial; }
bool SpatialAvailable() {
    return CanOfferSpatial() && spatialProbeDone && spatialDevice && graphicsReady;
}

NSString *Diagnostics() {
    CGSize drawable = Size(reportedOutput.load());
    uint64_t scene = reportedCamera.load();
    NSString *spatial = !spatialProbeDone ? @"检测中" : !spatialDevice ? @"设备测试未通过" :
        SceneSpatialActive() ? @"游戏画面已启用" : SceneSpatialFailed() ? @"使用游戏原生缩放" :
        spatialEncoded ? @"游戏原生路径已启用" : !requestSpatial ? @"关闭" :
        RenderScale() == 100 ? @"原生尺寸无需放大" : @"等待游戏画面";
    return [NSString stringWithFormat:@"输出 %.0f×%.0f  ·  主相机 %llu×%llu\nMetalFX Spatial %@%@",
        drawable.width, drawable.height, scene >> 48, (scene >> 32) & 0xffff, spatial,
        recoveredScale ? @"\n上次切换未完成，已恢复游戏默认精度。" : @""];
}

void StartGraphics() {
    selectedScale = SavedScale();
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if (selectedScale && [defaults integerForKey:scaleTrialKey]==selectedScale) {
        recoveredScale=true;
        selectedScale=0;
        [defaults setInteger:0 forKey:@"GPM.RenderScalePercent"];
        Log(@"unconfirmed scale, restored the game default");
    }
    [defaults removeObjectForKey:scaleTrialKey];
    preferredFPS = 0;
    requestSpatial = false;
    Method create = class_getClassMethod(CADisplayLink.class, @selector(displayLinkWithTarget:selector:));
    if (create) originalCreateDisplayLink = reinterpret_cast<decltype(originalCreateDisplayLink)>(
        method_setImplementation(create, (IMP)CreateDisplayLink));
    Method method = class_getInstanceMethod(CAMetalLayer.class, @selector(setDrawableSize:));
    if (method) originalSetDrawableSize = reinterpret_cast<decltype(originalSetDrawableSize)>(
        method_setImplementation(method, (IMP)SetDrawableSize));
    method = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    if (method && originalSetDrawableSize) {
        originalNextDrawable = reinterpret_cast<decltype(originalNextDrawable)>(method_getImplementation(method));
        class_replaceMethod(CAMetalLayer.class, @selector(nextDrawable), (IMP)NextDrawable, method_getTypeEncoding(method));
    }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    ObserveSamplerDevice(device);
    ConfigureANR(device);
    ConfigureFrameMenu();
    StartLighting(device);
#if defined(GPM_DEVICE_TESTS)
    InstallDeviceRenderGraph(device);
#endif
    Class command = object_getClass([[device newCommandQueue] commandBuffer]);
    method = class_getInstanceMethod(command, @selector(renderCommandEncoderWithDescriptor:));
    if (method) {
        originalRenderEncoder = reinterpret_cast<decltype(originalRenderEncoder)>(method_getImplementation(method));
        class_replaceMethod(command, @selector(renderCommandEncoderWithDescriptor:), (IMP)RenderEncoder, method_getTypeEncoding(method));
    }
    ProbeMetalFX(device);
    [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *) { RefreshGraphics(); }];
}

}  // namespace PadMode
