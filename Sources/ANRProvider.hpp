#pragma once
#import <Metal/Metal.h>
namespace PadMode {
bool ANRResourcesReady();
void ConfigureANR(id<MTLDevice> device);
#if defined(GPM_DEVICE_TESTS)
void CheckANR(id<MTLDevice> device);
void CheckBindings();
#endif
}
