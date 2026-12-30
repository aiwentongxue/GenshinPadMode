// Standalone synthetic inputs. This probe never reads pixels from the game.
#import "Game.hpp"
#import "ANRProvider.hpp"
#import "anr_live.h"
#include <cmath>
#include <vector>

namespace PadMode {
#if defined(GPM_ANR)
namespace {
constexpr int W = 640, H = 360, distance = 24;
constexpr int y0 = 170;
static char owner;
using Pixels = std::vector<uint32_t>;
using Tex = id<MTLTexture>;
void Save(const Pixels &image, NSString *name) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(const_cast<uint32_t *>(image.data()), W, H, 8, W*4, rgb,
                                                kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!context) return;
    CGImageRef cg = CGBitmapContextCreateImage(context);
    if (cg) {
        NSString *file = [NSHomeDirectory() stringByAppendingFormat:@"/Library/Caches/GPM-ANR-%@.png",name];
        [UIImagePNGRepresentation([UIImage imageWithCGImage:cg]) writeToFile:file atomically:YES];
        CGImageRelease(cg);
    }
    CGContextRelease(context);
}
double Center(const Pixels &pixels, int &area) {
    int64_t total = 0;
    area = 0;
    for (int y = y0-45; y <= y0+45; ++y)
        for (int x = 100; x < W-100; ++x) {
            const auto p = pixels[y*W+x];
            if ((p & 255) > 155 && ((p >> 8) & 255) < 125) { total += x; ++area; }
        }
    return area ? double(total) / area : -1;
}
bool Run(id<MTLDevice> device) {
    auto make = [&](MTLPixelFormat format, bool write = false) -> Tex {
        auto *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
            width:W height:H mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = write ? MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead : MTLTextureUsageShaderRead;
        return [device newTextureWithDescriptor:desc];
    };
    auto q = [device newCommandQueue];
    Tex rgb = make(MTLPixelFormatRGBA8Unorm), depth = make(MTLPixelFormatR32Float);
    Tex mv = make(MTLPixelFormatRG32Float), generated = make(MTLPixelFormatRGBA8Unorm, true);
    if (!q || !rgb || !mv || !depth || !generated) return false;
    Pixels image(W*H), readback(W*H);
    std::vector<float> motion(W*H*2), z(W*H);
    const auto region = MTLRegionMake2D(0,0,W,H);
    int passes = 0;
    for (int frame = 0; frame < 5; ++frame) {
        const int cx = 218 + frame * distance;
        for (int y=0; y<H; ++y) for(int x=0; x<W; ++x) {
            int i = y*W+x;
            bool moving = abs(x-cx) <= 27 && abs(y-y0) <= 28;
            bool fixed = x >= 20 && x < 60 && y >= 25 && y < 45;
            image[i] = fixed ? 0xffecce22u : moving ? 0xff1820efu :
                ((x/19+y/21)%2) ? 0xff55312au : 0xff4c3528u;
            z[i] = moving ? .4f : .02f;
            motion[2*i] = moving ? -float(distance)/W : 0;
        }
        [rgb replaceRegion:region mipmapLevel:0 withBytes:image.data() bytesPerRow:W*4];
        [depth replaceRegion:region mipmapLevel:0 withBytes:z.data() bytesPerRow:W*4];
        [mv replaceRegion:region mipmapLevel:0 withBytes:motion.data() bytesPerRow:W*8];
        if (frame == 3 || frame == 4) Save(image, frame == 3 ? @"A" : @"B");
        auto cmd = [q commandBuffer];
        Fsr4AnrFrame f{};
        f.structSize = sizeof(f); f.abiVersion = FSR4_ANR_FG_ABI;
        f.device = (__bridge void *)device; f.owner = &owner;
        f.commandBuffer = (__bridge void *)cmd; f.color = (__bridge void *)rgb;
        f.motion = (__bridge void *)mv; f.depth = (__bridge void *)depth;
        f.output = (__bridge void *)generated;
        f.uw = f.rw = W; f.uh = f.rh = H;
        f.motionScaleX = W; f.motionScaleY = H;
        f.depthReversed = 1; f.nearPlane = .3f; f.farPlane = 1000.f;
        f.aspectRatio = float(W)/H; f.deltaTime = 1.f/60; f.colorEncoding = 1;
        f.reset = !frame;
        const int result = fsr4_anr_encode_frame(&f);
        Fsr4AnrStatus status{};
        fsr4_anr_get_status(&status);
        if (!result) {
            Log(@"ANR probe rejected step=%d reason=%s",frame,status.reason);
            return false;
        }
        [cmd commit];
        [cmd waitUntilCompleted];
        if (cmd.status != MTLCommandBufferStatusCompleted) {
            Log(@"ANR probe GPU error step=%d code=%ld %@", frame, (long)cmd.error.code, cmd.error.localizedDescription);
            return false;
        }
        if (result != 1) continue;
        [generated getBytes:readback.data() bytesPerRow:W*4 fromRegion:region mipmapLevel:0];
        if (frame == 4) Save(readback, @"middle");
        int area;
        double center = Center(readback, area);
        const double expected = cx - distance * .5;
        int fixed = 0;
        for (int y=25; y<45; ++y) for (int x=20; x<60; ++x) {
            const auto p=readback[y*W+x];
            if (((p>>16)&255) > 180 && (p&255)<90 && ((p>>8)&255)>145) ++fixed;
        }
        // Look for the two moving edges as well as the centroid. A 50/50
        // dissolve of the two source frames must not pass this test.
        int edges = 0;
        for (int x=0; x<W; ++x) {
            auto p = readback[y0*W+x];
            bool red = (p&255) > 175 && ((p>>8)&255) < 115;
            if (red != (fabs(x-expected) <= 27)) ++edges;
        }
        const bool ok = fabs(center-expected)<4 && area>2700 && area<3480 && fixed>740 && edges<8;
        if (ok) ++passes;
        Log(@"ANR probe step=%d model=%s mpp=%d from=%d to=%d expected=%.1f center=%.2f area=%d fixed=%d/800 edge_errors=%d gpu_ms=%.2f pass=%d",
            frame, status.release,status.mppActive,cx-distance,cx,expected,center,area,fixed,edges,
            1000*(cmd.GPUEndTime-cmd.GPUStartTime),ok);
    }
    return passes>=3;
}
}  // namespace
#endif
void CheckANR(id<MTLDevice> device) {
#if defined(GPM_ANR)
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),dispatch_get_main_queue(),^{ CheckANR(device); });
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            const bool ok = Run(device);
            fsr4_anr_release_owner((__bridge void *)device, &owner);
            Log(@"ANR synthetic moving square test passed=%d",ok);
        }
    });
#else
    (void)device;
#endif
}
}
