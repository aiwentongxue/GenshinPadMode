// Sampler selection adapted from Paimonia's MetalFXProbe/AnisotropicFiltering.m.
// Keep the original state intact, including its LOD clamps, addressing and argument-buffer flags.
#import "Game.hpp"
#import "MetalBindings.hpp"
#import "Options.hpp"
#include <atomic>
namespace PadMode {
namespace {
using State=id<MTLSamplerState>;
using States=const State __unsafe_unretained *;
using Create=State __attribute__((ns_returns_retained)) (*)(id,SEL,MTLSamplerDescriptor *);
Create originalCreate;
void (*single)(id,SEL,State,NSUInteger);
void (*multiple)(id,SEL,States,NSRange);
void (*clamped)(id,SEL,State,float,float,NSUInteger);
void (*clamps)(id,SEL,States,const float *,const float *,NSRange);
std::atomic<bool> installed,known;
static char descriptorKey;
static char variants[17];

State __attribute__((ns_returns_retained)) NewSampler(id self,SEL cmd,MTLSamplerDescriptor *desc) {
    State result=originalCreate(self,cmd,desc);
    if (result && desc.normalizedCoordinates && desc.compareFunction==MTLCompareFunctionNever &&
        desc.minFilter==MTLSamplerMinMagFilterLinear && desc.magFilter==MTLSamplerMinMagFilterLinear &&
        desc.mipFilter!=MTLSamplerMipFilterNotMipmapped &&
        !objc_getAssociatedObject(result,&descriptorKey)) {
        objc_setAssociatedObject(result,&descriptorKey,desc,OBJC_ASSOCIATION_COPY);
        known=true;
    }
    return result;
}
State Resolve(State input,int level) {
    if (!level || !input || !IsValid(Option::Anisotropy,level)) return input;
    auto key=&variants[level];
    id variant=objc_getAssociatedObject(input,key);
    if (!variant) {
        MTLSamplerDescriptor *source=objc_getAssociatedObject(input,&descriptorKey);
        if (!source || source.maxAnisotropy==NSUInteger(level)) return input;
        @synchronized (input) {
            variant=objc_getAssociatedObject(input,key);
            if (!variant) {
                MTLSamplerDescriptor *desc=[source copy];
                desc.maxAnisotropy=level;
                variant=originalCreate(input.device,@selector(newSamplerStateWithDescriptor:),desc);
                if (!variant || variant==input) variant=NSNull.null;
                objc_setAssociatedObject(input,key,variant,OBJC_ASSOCIATION_RETAIN);
            }
        }
    }
    if (variant==NSNull.null) return input;
#if defined(GPM_DEVICE_TESTS)
    static std::atomic<int> last;
    if (last.exchange(level)!=level) Log(@"anisotropy bound=%d",level);
#endif
    return variant;
}
void BindOne(id self,SEL cmd,State input,NSUInteger index) {
    single(self,cmd,Resolve(input,Value(Option::Anisotropy)),index);
}
void BindClamped(id self,SEL cmd,State input,float low,float high,NSUInteger index) {
    clamped(self,cmd,Resolve(input,Value(Option::Anisotropy)),low,high,index);
}
template<size_t N>
States Changed(States inputs,NSRange range, State __unsafe_unretained (&scratch)[N]) {
    int level=Value(Option::Anisotropy);
    if (!inputs || !level || range.length>N) return inputs;
    for (NSUInteger i=0;i<range.length;i++) scratch[i]=Resolve(inputs[i],level);
    return scratch;
}
void BindMany(id self,SEL cmd,States inputs,NSRange range) {
    State __unsafe_unretained changed[16];
    multiple(self,cmd,Changed(inputs,range,changed),range);
}
void BindClamps(id self,SEL cmd,States inputs,const float *low,const float *high,NSRange range) {
    State __unsafe_unretained changed[16];
    clamps(self,cmd,Changed(inputs,range,changed),low,high,range);
}
}
void ObserveSamplerDevice(id<MTLDevice> device) {
    if (Mainland73() && device)
        ReplaceMetalMethod(object_getClass(device),@selector(newSamplerStateWithDescriptor:),NewSampler,originalCreate);
}
void ObserveSamplerEncoder(id<MTLRenderCommandEncoder> encoder) {
    if (!originalCreate || !encoder) return;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        Class cls=object_getClass(encoder);
        installed=ReplaceMetalMethod(cls,@selector(setFragmentSamplerState:atIndex:),BindOne,single) &&
            ReplaceMetalMethod(cls,@selector(setFragmentSamplerStates:withRange:),BindMany,multiple) &&
            ReplaceMetalMethod(cls,@selector(setFragmentSamplerState:lodMinClamp:lodMaxClamp:atIndex:),BindClamped,clamped) &&
            ReplaceMetalMethod(cls,@selector(setFragmentSamplerStates:lodMinClamps:lodMaxClamps:withRange:),BindClamps,clamps);
    });
}
bool SamplerReady() { return installed && known; }
}
