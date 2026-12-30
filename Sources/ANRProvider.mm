// ANR has one interpolation phase at 1/2. Do not read system-wide providers.
#include "fsr4_fg_settings.h"
namespace fsr4_live_bridge {
const char *providerRoot = nullptr, *anrRuntime = nullptr;
}
extern "C" int fsr4_anr_is_selected() { return 1; }
extern "C" int fsr4_anr_multiplier() { return 2; }
extern "C" int fsr4_anr_selected_mode() { return int(fsr4_fg::Mode::ANR); }
extern "C" void fsr4_anr_refresh_settings() {}

#import "ANRProvider.hpp"
#import "Game.hpp"
#include <atomic>
#include <string>

namespace PadMode {
static std::atomic<bool> resources;
bool ANRResourcesReady() { return resources.load(); }

void ConfigureANR(id<MTLDevice> device) {
#if defined(GPM_ANR)
    if (@available(iOS 26, *)) {
        if (!device || ![device supportsFamily:MTLGPUFamilyApple7] ||
            device.argumentBuffersSupport != MTLArgumentBuffersTier2) return;
        NSURL *base = [NSBundle.mainBundle.privateFrameworksURL
            URLByAppendingPathComponent:@"GenshinPadMode.framework/ANR" isDirectory:YES];
        static std::string path(base.fileSystemRepresentation);
        static std::string model = path + "/runtime";
        for (NSString *file in @[@"anr_helpers_ui_v2.metallib", @"Compose.metallib", @"runtime/manifest.json",
                                  @"runtime/kernels.metallib", @"runtime/weights_srgb8.bin",
                                  @"runtime/program_srgb8.json", @"runtime/kernels_mpp.metallib"]) {
            if (![NSFileManager.defaultManager isReadableFileAtPath:[base URLByAppendingPathComponent:file].path])
                return;
        }
        fsr4_live_bridge::providerRoot = path.c_str();
        fsr4_live_bridge::anrRuntime = model.c_str();
        resources = true;
        Log(@"ANR FG-V.B20 local assets ready");
#if defined(GPM_DEVICE_TESTS)
        if (Mainland73() && [NSProcessInfo.processInfo.environment[@"GPM_PROBE_ANR"] boolValue]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                CheckANR(device);
            });
        }
#endif
    }
#else
    (void)device;
#endif
}
} // namespace PadMode
