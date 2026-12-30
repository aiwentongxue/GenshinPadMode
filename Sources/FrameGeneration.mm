// Adapted from Paimonia f75e3c2 Runtime/ANR for a single iOS game layer.
// Unity owns the display link, game queue, world camera and HUD.
#import "Game.hpp"
#import "ANRProvider.hpp"
#import "FrameGeneration.hpp"
#import <objc/runtime.h>
#import <os/proc.h>
#include "ANR/SolverGrid.hpp"
#include "ANR/SceneCapture.hpp"
#include "ANR/PairPacing.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <memory>
#include <mutex>
#include <utility>

#if defined(GPM_ANR)
#include "anr_live.h"
// The native game remains at 60. Request a separate high-refresh cadence
// exclusively for presenting interpolated pairs on the game's screen.
@interface GPMFrameClock : NSObject
@property(nonatomic) CFTimeInterval first;
@property(nonatomic) NSUInteger ticks;
@end
@implementation GPMFrameClock
- (void)tick:(CADisplayLink *)sender {
#if defined(GPM_DEVICE_TESTS)
    if (!_first) _first=sender.timestamp;
    ++_ticks;
    double elapsed=sender.timestamp-_first;
    if (elapsed>=5) {
        double duration=sender.targetTimestamp-sender.timestamp;
        PadMode::Log(@"ANR cadence callbacks=%.2f target_interval_ms=%.3f thermal=%ld",
            (_ticks-1)/elapsed,duration*1000,(long)NSProcessInfo.processInfo.thermalState);
        _first=0; _ticks=0;
    }
#else
    (void)sender;
#endif
}
@end
static CADisplayLink *presentationLink;
static void DisplayCadence(bool enabled) {
    if (!NSThread.isMainThread) return;
    if (!enabled) {
        [presentationLink invalidate];
        presentationLink=nil;
        return;
    }
    if (presentationLink) return;
    auto screen=PadMode::GameWindow().windowScene.screen;
    if (screen.maximumFramesPerSecond<120) return;
    presentationLink=[screen displayLinkWithTarget:[GPMFrameClock new] selector:@selector(tick:)];
    presentationLink.preferredFrameRateRange=CAFrameRateRangeMake(120,120,120);
    [presentationLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
using Tex = id<MTLTexture>;
using CB = id<MTLCommandBuffer>;
using Draw = id<CAMetalDrawable>;
using Layer = CAMetalLayer *;
using RP = MTLRenderPassDescriptor *;
using Seq = unsigned long long;
using PSO = id<MTLComputePipelineState>;

namespace {
struct Frame;
using Packet = std::shared_ptr<Frame>;
} // namespace

// Keep a pair on its owning buffer, even when Unity presents and commits on
// different threads. Never carry a render target into the next frame.
@interface GPMFrameInputs : NSObject {
  @public
    Packet pair;
}
@property(nonatomic) double begin;
@property(nonatomic, strong) Tex geometryDepth, z, velocity, clean;
@property(nonatomic) unsigned forwardTargets;
@property(nonatomic) BOOL taa, spatial;
@end
@implementation GPMFrameInputs
@end

namespace {

using namespace PadMode;
constexpr auto outputFormat = MTLPixelFormatBGRA8Unorm;
static char screenKey, inputsKey, owner;
static thread_local bool publishing;
static std::atomic<Seq> seq, epoch{1};
static std::atomic<bool> requested, initialized, failed, visible, verified;
#if defined(GPM_DEVICE_TESTS)
static std::atomic<Seq> attempts, accepted, missed, shownReal, shownMid, dropped, paired;
static std::atomic<Seq> runID, incomplete, noScene;
#endif
static std::mutex generationLock;
struct Planes { float nearZ,farZ; };
static std::atomic<Planes> planes{Planes{.03f,1000.f}};
static __weak CAMetalLayer *source;
static id<MTLCommandQueue> gameQueue;
static PSO reducePSO,reconstructPSO,directReducePSO,directReconstructPSO;
static bool framebufferChanged;
static double now() { return CACurrentMediaTime(); }
static bool active() { return requested && initialized && !failed; }
static void reset(const char *why) {
    ++epoch;
    if (visible.exchange(false)) Log(@"ANR paused %s",why);
}
static void fault(const char *reason) {
    if (!failed.exchange(true)) {
        Log(@"ANR disabled %s",reason);
        reset(reason);
    }
}
static anr::Extent extent(Tex t) { return {unsigned(t.width), unsigned(t.height)}; }
static bool matches(Tex t, Tex other) {
    return t && other && t.sampleCount == 1 && other.sampleCount == 1 && extent(t) == extent(other);
}
static bool readable(Tex t) {
    return t.sampleCount == 1 && t.textureType == MTLTextureType2D && !t.framebufferOnly &&
           t.storageMode != MTLStorageModeMemoryless &&
           (!t.usage || (t.usage & MTLTextureUsageShaderRead)) && !t.isAliasable;
}
static Tex make(id<MTLDevice> device, MTLPixelFormat fmt, NSString *label, anr::Extent size) {
    auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:size.width
                                                               height:size.height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModePrivate;
    auto t = [device newTextureWithDescriptor:d];
    t.label = label;
    return t;
}
struct Slot {
    std::atomic<bool> busy;
    Tex z, mv, real, intermediate, color, prediction;
    anr::Extent output{};
    bool allocate(id<MTLDevice> device, bool direct, anr::Extent size) {
        // Only recycle a free slot. An older pair can still own other slots.
        if (output != size) {
            z = mv = real = intermediate = color = prediction = nil;
            output = size;
        }
        const auto grid = anr::solverSize(output);
        if (!z)
            z = make(device, MTLPixelFormatR32Float, @"Paimonia depth", grid);
        if (!mv)
            mv = make(device, MTLPixelFormatRG16Float, @"Paimonia velocity", grid);
        if (!color)
            color = make(device, MTLPixelFormatRGBA8Unorm, @"Paimonia ANR color", grid);
        if (!prediction)
            prediction = make(device, MTLPixelFormatRGBA8Unorm, @"Paimonia ANR prediction", grid);
        if (!real)
            real = make(device, MTLPixelFormatBGRA8Unorm, @"Paimonia native", output);
        if (!direct && !intermediate)
            intermediate = make(device, MTLPixelFormatBGRA8Unorm, @"Paimonia 1/2", output);
        return z && mv && real && prediction && color && (direct || intermediate);
    }
};
static std::array<Slot, 3> slots;
struct Frame {
    Slot *slot;
    Seq n, stamp;
    double begin;
    double holdMidpoint=0;
    bool inPlace = false;
    Frame(Slot *s, Seq i, double t) : slot(s), n(i), stamp(epoch), begin(t) {}
    ~Frame() { slot->busy = false; }
    bool valid() const { return active() && stamp == epoch; }
};
static void dispatchGrid(id<MTLComputeCommandEncoder> e, PSO pipeline, std::initializer_list<Tex> bindings,
                         anr::Extent size) {
    [e setComputePipelineState:pipeline];
    NSUInteger index = 0;
    for (auto texture : bindings)
        [e setTexture:texture atIndex:index++];
    [e dispatchThreads:MTLSizeMake(size.width, size.height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [e endEncoding];
}


#if defined(GPM_DEVICE_TESTS)
#include "../Tests/FrameResponse.inc"
#endif
static bool generate(const Packet &packet, CB b, Tex target, Tex scene, Tex middle) {
    static anr::PairPacing pace; // serialized by generationLock
    static Seq previous = 0, generation = 0;
    static double previousTime = 0;
    auto &s = *packet->slot;

    Tex prediction = s.prediction;
    Fsr4AnrFrame f{};
    f.abiVersion = FSR4_ANR_FG_ABI;
    f.structSize = sizeof f;
    f.owner = &owner;
    f.device = (__bridge void *)b.device;
    f.commandBuffer = (__bridge void *)b;
    f.color = (__bridge void *)s.color;
    f.depth = (__bridge void *)s.z;
    f.motion = (__bridge void *)s.mv;
    f.output = (__bridge void *)prediction;
    f.rw = f.uw = unsigned(s.color.width);
    f.rh = f.uh = unsigned(s.color.height);
    f.motionScaleX = f.uw;
    f.motionScaleY = f.uh;
    f.colorEncoding = 1;
    f.depthReversed = 1;
    const auto clip = planes.load();
    f.nearPlane = clip.nearZ;
    f.farPlane = clip.farZ;
    f.aspectRatio = float(s.output.width) / s.output.height;
    double dt = packet->begin - previousTime;
    f.reset = generation != packet->stamp || packet->n != previous + 1 || dt > .065 || dt <= 0;
    packet->holdMidpoint=pace.duration(dt,f.reset);
    f.deltaTime = f.reset ? 1.f / 60 : float(dt);
    const int result = fsr4_anr_encode_frame(&f);
    if (result != 1 && result != 2) {
        Fsr4AnrStatus status{};
        fsr4_anr_get_status(&status);
        Log(@"ANR provider error=%d reason=%s",result,status.reason);
        fault("ANR rejected frame");
        return false;
    }
    previous = packet->n;
    generation = packet->stamp;
    previousTime = packet->begin;
    if (result == 1) {
        auto compose = [b computeCommandEncoder];
        if (!compose) {
            fault("no composite encoder");
            return false;
        }
        dispatchGrid(compose, packet->inPlace ? directReconstructPSO : reconstructPSO,
                     {prediction, scene, s.real, middle, s.color, s.mv}, s.output);
#if defined(GPM_DEVICE_TESTS)
        MeasureResponse(b,s.real,middle,packet);
#endif
    }
    if (result != 1)
        return false;
    if (middle != s.intermediate) {
#if defined(GPM_DEVICE_TESTS)
        ++accepted;
#endif
        return true;
    }
    auto blit = [b blitCommandEncoder];
    if (!blit)
        return false;
    [blit copyFromTexture:middle toTexture:target];
    [blit endEncoding];
#if defined(GPM_DEVICE_TESTS)
    ++accepted;
#endif
    return true;
}

#if defined(GPM_DEVICE_TESTS)
// Count every presented game drawable, including unmodified native frames
// and history primes. A short scene miss must not erase a slow interval.
static void trackOutput(Draw d,bool second) {
    const auto run=runID.load();
    [d addPresentedHandler:^(id<MTLDrawable> x) {
        static std::mutex lock;
        static Seq session;
        static double start,last;
        static unsigned count,real,late,zero,unordered;
        static std::array<double,1024> gaps;
        std::lock_guard guard(lock);
        if (run!=runID.load()) return;
        if (run!=session) {
            session=run;
            start=last=0;
            count=real=late=zero=unordered=0;
        }
        const double t=x.presentedTime;
        if (t<=0) { ++zero; return; }
        if (t<=last) { ++unordered; return; }
        if (!start) { last=start=t; return; }
        double gap=1000*(t-last);
        gaps[count++]=gap;
        real+=second;
        late+=gap>17.;
        last=t;
        if (t-start<5 && count<gaps.size()) return;
        std::sort(gaps.begin(),gaps.begin()+count);
        Log(@"ANR output fps=%.2f base=%u second=%u seconds=%.3f p50_ms=%.3f p95_ms=%.3f max_ms=%.3f long=%u zero=%u unordered=%u thermal=%ld",
            count/(t-start),count-real,real,t-start,gaps[count/2],gaps[count*95/100],gaps[count-1],
            late,zero,unordered,(long)NSProcessInfo.processInfo.thermalState);
        start=t;
        count=real=late=zero=unordered=0;
    }];
}
static void track(Draw d, Seq n, Seq stamp, char phase) {
    if (phase=='R') trackOutput(d,true);
    [d addPresentedHandler:^(id<MTLDrawable> x) {
        const double t=x.presentedTime;
        if (t<=0) ++dropped;
        else if (phase=='I') ++shownMid;
        else ++shownReal;
        static std::mutex timingLock;
        static double start=0,last=0;
        static Seq lastN, prevStamp, goodPairs;
        static char priorPhase;
        static std::array<double,2048> gaps;
        static size_t count;
        std::lock_guard guard(timingLock);
        if (stamp!=prevStamp) {
            start=last=0;
            count=goodPairs=0;
            prevStamp=stamp;
            priorPhase=0;
        }
        if (t<=0 || t<=last) return;
        if (!start) start=t;
        if (last && count<gaps.size()) gaps[count++]=1000.*(t-last);
        if (phase=='R' && priorPhase=='I' && n==lastN) { ++goodPairs; ++paired; }
        lastN=n; priorPhase=phase; last=t;
        if ((t-start>=5 || count==gaps.size()) && count>1) {
            std::sort(gaps.begin(),gaps.begin()+count);
            Log(@"ANR display fps=%.2f pairs=%llu p50_ms=%.3f p95_ms=%.3f shown_mid=%llu shown_real=%llu dropped=%llu generated=%llu attempts=%llu busy=%llu",
                count/(t-start),goodPairs,gaps[count/2],gaps[count*95/100],shownMid.load(),shownReal.load(),
                dropped.load(),accepted.load(),attempts.load(),missed.load());
            start=t; count=goodPairs=0;
        }
    }];
}
#else
static inline void track(Draw, Seq, Seq, char) {}
#endif
static void publishReal(const Packet &packet, CB b) {
    Layer l = source;
    if (!l || !packet->valid()) {
        [b commit]; // release the reserved queue position, even on cancellation
        return;
    }
    publishing = true;
    auto d = [l nextDrawable];
    if (!d || !matches(d.texture, packet->slot->real) || d.texture.pixelFormat != outputFormat ||
        !packet->valid()) {
        [b commit];
        publishing = false;
        if (packet->valid())
            reset("drawable unavailable");
        return;
    }
    auto blit = [b blitCommandEncoder];
    if (!blit) {
        [b commit];
        publishing = false;
        fault("no display encoder");
        return;
    }
    [blit copyFromTexture:packet->slot->real toTexture:d.texture];
    [blit endEncoding];
    track(d, packet->n, packet->stamp, 'R');
    Packet keep = packet;
    [b addCompletedHandler:^(CB done) {

      if (keep->valid() && done.status != MTLCommandBufferStatusCompleted)
          fault("real GPU");
    }];
    if (packet->holdMidpoint>0)
        [b presentDrawable:d afterMinimumDuration:packet->holdMidpoint];
    else
        [b presentDrawable:d];
    [b commit];
    publishing = false;
}
// One outstanding restore at most, on the original Metal queue. Unity
// cannot acquire the next drawable until this pair has been submitted.
// No CPU wait for GPU completion and no independent frame queue.
static dispatch_group_t pendingRestore() {
    static dispatch_group_t group = dispatch_group_create();
    return group;
}
static void submitReal(Packet pair,id<MTLCommandQueue> queue) {
    auto restore=[queue commandBuffer];
    if (!restore) { fault("real frame queue"); return; }
    [restore enqueue];
    // Reserve the same queue position before yielding. Never wait on the
    // main thread for a GPU completion, including when the app resigns.
    static dispatch_queue_t worker=dispatch_queue_create("com.iven.genshinpadmode.anr.present",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    dispatch_group_async(pendingRestore(),worker,^{
        @autoreleasepool { publishReal(pair,restore); }
    });
}
static bool onPresent(CB b,Draw d,double step) {
    if (publishing || !active()) return false;
    auto number=(NSNumber *)objc_getAssociatedObject(d.texture,&screenKey);
    if (!number) return false;
    const Seq n=number.unsignedLongLongValue;
    GPMFrameInputs *inputs=objc_getAssociatedObject(b,&inputsKey);
    const double ts=inputs.begin;
    if (!inputs || inputs->pair) {
#if defined(GPM_DEVICE_TESTS)
        if (!inputs && ++noScene%120==1) Log(@"ANR missing scene frame=%llu",n);
#endif
        return false;
    }
#if defined(GPM_DEVICE_TESTS)
    ++attempts;
#endif
    bool valid = inputs.taa && inputs.spatial && inputs.clean && matches(inputs.velocity, inputs.z) &&
                 anr::nearSize(extent(inputs.clean), extent(d.texture)) && d.texture.sampleCount == 1 &&
                 !d.texture.framebufferOnly && d.texture.pixelFormat == outputFormat &&
                 (step==-1 || (step>=0 && step<=.018));
    if (!valid) {
        if (visible)
            reset("no complete scene");
#if defined(GPM_DEVICE_TESTS)
        Seq bad=++incomplete;
        if (bad<=12 || bad%120==0)
            Log(@"ANR incomplete n=%llu total=%llu geometry=%d velocity=%d taa=%d spatial=%d clean=%d fb=%d step=%.6f match=%d near=%d",
                 n,bad,inputs.geometryDepth!=nil,inputs.velocity!=nil,inputs.taa,inputs.spatial,inputs.clean!=nil,
                 d.texture.framebufferOnly,step,matches(inputs.velocity,inputs.z),anr::nearSize(extent(inputs.clean),extent(d.texture)));
#endif
        return false;
    }
    std::unique_lock lock(generationLock, std::try_to_lock);
    if (!lock || !active())
        return false;
    if (!gameQueue)
        gameQueue = b.commandQueue;
    if (gameQueue != b.commandQueue || inputs->pair)
        return false;
    // Resolve, camera and actual drawable can all have distinct sizes.
    // Invalidate history even if two sizes round to the same model input.
    const auto output = extent(d.texture);
    const auto scene = extent(inputs.z);
    const auto clean = extent(inputs.clean);
    static anr::Extent lastScene{}, lastOutput{}, lastClean{}; // generationLock
    if (scene != lastScene || output != lastOutput || clean != lastClean) {
        lastScene = scene;
        lastOutput = output;
        lastClean = clean;
        reset("scene or output resized");
        Log(@"ANR layout frame=%llu scene=%ux%u spatial=%ux%u output=%ux%u", n, scene.width, scene.height,
             clean.width, clean.height, output.width, output.height);
    }
    Slot *slot = nullptr;
    for (auto &s : slots)
        if (!s.busy.exchange(true)) {
            slot = &s;
            break;
        }
    if (!slot) {
#if defined(GPM_DEVICE_TESTS)
        ++missed;
#endif
        return false;
    }
    auto packet = std::make_shared<Frame>(slot, n, ts);
    auto raw = d.texture.pixelFormat == MTLPixelFormatBGRA8Unorm ? d.texture :
                [d.texture newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
    const bool direct = raw.usage & MTLTextureUsageShaderWrite;
    if (!raw || !slot->allocate(b.device, direct, output)) {
        fault("capture allocation");
        return false;
    }
    auto encoder = [b computeCommandEncoder];
    if (!encoder) {
        fault("no encoder");
        return false;
    }
    // This command buffer contains every scene read. Unity therefore cannot
    // recycle the clean Spatial target before inference. Save just the real HUD
    // frame for the second present. Prefer a raw view of the current drawable.
    // A writable layer can save the native pixel at the last possible
    // moment, during reconstruction. The history prime doesn't emit a pair
    // and therefore leaves the drawable untouched. Keep the two-pass path
    // for devices that need an intermediate output texture.
    packet->inPlace = direct && (raw.usage & MTLTextureUsageShaderRead) &&
                      directReducePSO && directReconstructPSO;
    const auto grid = extent(slot->color);
    if (packet->inPlace)
        dispatchGrid(encoder, directReducePSO, {inputs.z, inputs.velocity, slot->z, slot->mv,
                                                inputs.clean, slot->color}, grid);
    else
        dispatchGrid(encoder, reducePSO, {inputs.z, inputs.velocity, raw, slot->z, slot->mv, slot->real,
                                          inputs.clean, slot->color}, grid);
    Tex middle = direct ? raw : slot->intermediate;
    const bool mid = generate(packet, b, d.texture, inputs.clean, middle);
    [b addCompletedHandler:^(CB done) {
      (void)inputs;
      (void)raw;
      // A history prime also reads these textures. Keep its slot busy until
      // completion, even on a queue that does not retain resources.
      (void)packet;
#if defined(GPM_DEVICE_TESTS)
      if (packet->n%180==0) Log(@"ANR GPU frame=%llu gpu_ms=%.3f encode_to_gpu_ms=%.3f",
          packet->n,1000*(done.GPUEndTime-done.GPUStartTime),1000*(done.GPUStartTime-packet->begin));
#endif
      if (done.status != MTLCommandBufferStatusCompleted)
          fault("game GPU");
    }];
    if (!mid)
        return false;

    if (!visible.exchange(true))
        Log(@"ANR pair frame=%llu solver=%ux%u direct=%d",n,grid.width,grid.height,packet->inPlace);
    track(d,n,packet->stamp,'I');
    inputs->pair=packet;
    return true;
}
static Packet takePair(CB b) {
    GPMFrameInputs *inputs = objc_getAssociatedObject(b, &inputsKey);
    if (!inputs)
        return {};
    objc_setAssociatedObject(b, &inputsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return std::move(inputs->pair);
}

// Patch only the concrete Metal implementation used by the game queue.
// Other clients, test probes, and the second present go straight through.
static bool installCallbacks(Class type) {
    SEL commit=@selector(commit), plain=@selector(presentDrawable:),
        duration=@selector(presentDrawable:afterMinimumDuration:), time=@selector(presentDrawable:atTime:);
    for (SEL name:{commit,plain,duration,time})
        if (!class_getInstanceMethod(type,name)) return false;
    for (SEL name:{commit,plain,duration,time}) {
        Method method=class_getInstanceMethod(type,name);
        IMP original=method_getImplementation(method), hook;
        if (name==commit) {
            hook=imp_implementationWithBlock(^(CB b) {
                Packet pair=takePair(b);
                auto queue=pair ? b.commandQueue : nil;
                ((void (*)(id,SEL))original)(b,name);
                if (pair) submitReal(std::move(pair),queue);
            });
        } else if (name==plain) {
            hook=imp_implementationWithBlock(^(CB b,Draw d) {
                onPresent(b,d,-1);
                ((void (*)(id,SEL,id))original)(b,name,d);
            });
        } else {
            hook=imp_implementationWithBlock(^(CB b,Draw d,double v) {
                if (onPresent(b,d,name==time ? -1 : v)) {
                    publishing=true;
                    [b presentDrawable:d];
                    publishing=false;
                    return;
                }
                ((void (*)(id,SEL,id,double))original)(b,name,d,v);
            });
        }
        class_replaceMethod(type,name,hook,method_getTypeEncoding(method));
    }
    return true;
}
static void initPipelines(Layer layer) {
    auto url=[NSBundle.mainBundle.privateFrameworksURL URLByAppendingPathComponent:
        @"GenshinPadMode.framework/ANR/Compose.metallib"];
    auto device=layer.device;
    auto library=[device newLibraryWithURL:url error:nil];
    if (!library) { fault("compose library missing"); return; }
    auto pipeline=[&](NSString *name) -> PSO {
        auto function=[library newFunctionWithName:name];
        return function ? [device newComputePipelineStateWithFunction:function error:nil] : nil;
    };
    reducePSO=pipeline(@"reduceScene");
#if defined(GPM_DEVICE_TESTS)
    responsePSO=pipeline(@"measureResponse");
#endif
    reconstructPSO=pipeline(@"reconstructMidpoint");
    if (!reducePSO || !reconstructPSO) { fault("composition unavailable"); return; }
    if (device.readWriteTextureSupport==MTLReadWriteTextureTier2) {
        directReducePSO=pipeline(@"reduceDirect");
        directReconstructPSO=pipeline(@"reconstructDirect");
    }
    if (!installCallbacks(object_getClass([[device newCommandQueue] commandBuffer]))) {
        fault("presentation callbacks unavailable");
        return;
    }
    initialized=true;
    Log(@"ANR live composition initialized");
}
} // namespace

namespace PadMode {
bool SceneSupportsANR() { return verified && !failed; }
bool InterpolationActive() { return active() && visible; }
bool InterpolationFailed() { return failed; }
#if defined(GPM_DEVICE_TESTS)
FrameCounts DisplayCounts() {
    return {accepted.load(),shownMid.load(),shownReal.load(),dropped.load(),paired.load()};
}
#endif
void Interpolate(bool value) {
    if (requested.exchange(value)!=value) {
#if defined(GPM_DEVICE_TESTS)
        ++runID;
#endif
        DisplayCadence(value);
        reset(value ? "enabled" : "inactive");
    }
}
void InvalidateHistory() { reset("new scene"); }
void CalibrateClip(float a,float b) {
    if (a>0 && b>a && std::isfinite(b)) planes.store({a,b});
}
bool PreparingSecondDrawable() { return publishing; }
void PrepareInterpolation(Layer layer) {
    if (publishing || !ANRResourcesReady() || (!requested && !framebufferChanged)) return;
    if (source && source!=layer) {
        if (framebufferChanged) source.framebufferOnly=YES;
        framebufferChanged=false;
        reset("layer changed");
    }
    source=layer;
    if (dispatch_group_wait(pendingRestore(),DISPATCH_TIME_NOW) &&
        dispatch_group_wait(pendingRestore(),dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC))) {
        fault("display timeout");
    }
    if (requested && layer.pixelFormat==outputFormat && layer.device) {
        static dispatch_once_t pipelines;
        dispatch_once(&pipelines,^{ initPipelines(layer); });
    }
    if (active() && layer.framebufferOnly) {
        layer.framebufferOnly=NO;
        framebufferChanged=true;
    } else if (!active() && framebufferChanged) {
        layer.framebufferOnly=YES;
        framebufferChanged=false;
    }
}
void MarkInterpolationDrawable(Draw d) {
    if (!publishing && active() && d) {
        objc_setAssociatedObject(d.texture,&screenKey,@(++seq),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if defined(GPM_DEVICE_TESTS)
        trackOutput(d,false);
#endif
    }
}
RP InterpolationPass(CB b,RP pass,bool world) {
    if (!world || !pass || !Mainland73() || !ANRResourcesReady() || failed) return pass;
    if (verified && !requested) return pass;
    Tex c=pass.colorAttachments[0].texture;
    if (!c || c.sampleCount!=1) return pass;
    Tex z=pass.depthAttachment.texture;
    Tex second=pass.colorAttachments[1].texture;
    Tex third=pass.colorAttachments[2].texture;
    const auto format=c.pixelFormat;
    bool geometry=format==MTLPixelFormatBGRA8Unorm && second.pixelFormat==MTLPixelFormatBGRA8Unorm_sRGB &&
        third.pixelFormat==MTLPixelFormatBGRA8Unorm_sRGB && matches(c,second) && matches(c,third) && matches(c,z);
    bool lighting=format==MTLPixelFormatRG11B10Float && [c.label hasPrefix:@"InnerTarget of MainCamera"];
#if defined(GPM_DEVICE_TESTS)
    if (lighting || format==MTLPixelFormatRGB10A2Unorm || [c.label hasPrefix:@"TAART"] ||
        [c.label isEqual:@"MetalFX_Upscaled"]) {
        static std::atomic_uint seen;
        if (++seen<=20) Log(@"ANR input format=%lu size=%lux%lu z=%lu readable=%d same=%d load=%lu store=%lu extra=%lu geometry=%d",
            (unsigned long)format,c.width,c.height,z.pixelFormat,readable(z),matches(c,z),
            (unsigned long)pass.depthAttachment.loadAction,(unsigned long)pass.depthAttachment.storeAction,
            (unsigned long)second.pixelFormat,geometry);
    }
#endif
    GPMFrameInputs *inputs=objc_getAssociatedObject(b,&inputsKey);
    if ((geometry || lighting) && z.pixelFormat==MTLPixelFormatDepth32Float && readable(z) &&
        matches(c,z) && (lighting || [z.label hasPrefix:@"InnerTarget of MainCamera"])) {
        const anr::CameraPass camera{geometry,inputs && z==inputs.geometryDepth,
            pass.depthAttachment.loadAction==MTLLoadActionLoad,bool(inputs.spatial)};
        if (!camera.continuesCapture()) {
            inputs=[GPMFrameInputs new];
            inputs.begin=now(); inputs.geometryDepth=z;
            objc_setAssociatedObject(b,&inputsKey,inputs,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
#if defined(GPM_DEVICE_TESTS)
        else if (inputs.taa && inputs.velocity) {
            static std::atomic_uint retained;
            unsigned count=++retained;
            if (count<=3 || count%120==0) Log(@"ANR post-TAA lighting retained=%u",count);
        }
#endif
    }
    if (!inputs) return pass;
    if (z && z==inputs.geometryDepth && matches(c,z) && pass.depthAttachment.loadAction==MTLLoadActionLoad &&
        (format==MTLPixelFormatRG11B10Float || format==MTLPixelFormatRGB10A2Unorm)) {
        if (active() && pass.depthAttachment.storeAction==MTLStoreActionDontCare) {
            pass=[pass copy];
            pass.depthAttachment.storeAction=MTLStoreActionStore;
        }
        if (format==MTLPixelFormatRGB10A2Unorm && !second && readable(c) &&
            pass.colorAttachments[0].storeAction==MTLStoreActionStore &&
            (!active() || pass.depthAttachment.storeAction==MTLStoreActionStore)) {
            inputs.z=z; inputs.velocity=c;
        }
    } else if (inputs.velocity && format==MTLPixelFormatRG11B10Float && [c.label hasPrefix:@"TAART"] &&
               matches(c,inputs.z) && (!second || (matches(c,second) && [second.label hasPrefix:@"TAAHistRT"]))) {
        inputs.taa=YES;
    } else if (format==outputFormat && [c.label isEqual:@"MetalFX_Upscaled"] && readable(c)) {
        if (inputs.taa && inputs.velocity && inputs.z) {
            inputs.spatial=YES;
            inputs.clean=c;
            if (!verified.exchange(true)) Log(@"ANR scene verified depth=%lux%lu velocity=%lu TAA=1 Spatial=%lux%lu",
                    inputs.z.width,inputs.z.height,(unsigned long)inputs.velocity.pixelFormat,c.width,c.height);
        }
#if defined(GPM_DEVICE_TESTS)
        else {
            static std::atomic_uint observations;
            if (++observations%600==1) Log(@"ANR missing velocity=%d taa=%d",inputs.velocity!=nil,inputs.taa);
        }
#endif
    }
    return pass;
}
} // namespace PadMode
#else
namespace PadMode {
bool SceneSupportsANR() { return false; }
bool InterpolationActive() { return false; }
bool InterpolationFailed() { return false; }
#if defined(GPM_DEVICE_TESTS)
FrameCounts DisplayCounts() { return {}; }
#endif
void Interpolate(bool) {}
void InvalidateHistory() {}
void CalibrateClip(float,float) {}
bool PreparingSecondDrawable() { return false; }
void PrepareInterpolation(CAMetalLayer *) {}
void MarkInterpolationDrawable(id<CAMetalDrawable>) {}
MTLRenderPassDescriptor *InterpolationPass(id<MTLCommandBuffer>,MTLRenderPassDescriptor *p,bool) { return p; }
}
#endif
