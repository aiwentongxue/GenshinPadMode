#pragma once
#import <Metal/Metal.h>
#import <objc/runtime.h>
namespace PadMode {
template<typename Function>
inline bool ReplaceMetalMethod(Class cls, SEL selector, Function replacement, Function &original) {
    Method method=class_getInstanceMethod(cls,selector);
    if (!method || original || !replacement) return false;
    IMP current=method_getImplementation(method);
    if (!current || current==reinterpret_cast<IMP>(replacement)) return false;
    original=reinterpret_cast<Function>(current);
    class_replaceMethod(cls,selector,reinterpret_cast<IMP>(replacement),method_getTypeEncoding(method));
    return true;
}
void ObserveSamplerDevice(id<MTLDevice> device);
void ObserveSamplerEncoder(id<MTLRenderCommandEncoder> encoder);
bool SamplerReady();
}
