#import "Game.hpp"
#import "Lighting.hpp"
#import "Lighting/SceneLighting.h"
#import "Lighting/SubsurfaceMaterials.h"
#include <atomic>

// Lighting runs only between the verified, completed deferred pass and the
// next pass in the same command buffer. Keep the native Spatial path intact.
extern "C" void GPMWorldLog(NSString *format,...) {
#if defined(GPM_DEVICE_TESTS)
    va_list args;
    va_start(args,format);
    NSString *line=[[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    PadMode::Log(@"%@",line);
#else
    (void)format;
#endif
}
namespace PadMode {
namespace {
using Pipeline=id<MTLRenderPipelineState>;
using Texture=id<MTLTexture>;
using Textures=const Texture __unsafe_unretained *;
using Descriptor=MTLRenderPipelineDescriptor *;
using Reflection=MTLAutoreleasedRenderPipelineReflection *;
using Create=Pipeline __attribute__((ns_returns_retained)) (*)(id,SEL,Descriptor,NSError **);
using Reflect=Pipeline __attribute__((ns_returns_retained)) (*)(id,SEL,Descriptor,MTLPipelineOption,Reflection,NSError **);
Create originalCreate;
Reflect originalReflect;
void (*endEncoder)(id,SEL);
void (*setColor)(id,SEL,MTLStoreAction,NSUInteger);
void (*setDepth)(id,SEL,MTLStoreAction);
void (*setPipeline)(id,SEL,Pipeline);
void (*setTexture)(id,SEL,Texture,NSUInteger);
void (*setTextures)(id,SEL,Textures,NSRange);
std::atomic<bool> configured;
IMP renderFactory;

Pipeline __attribute__((ns_returns_retained)) Inspect(id device,Descriptor desc,MTLPipelineOption options,Reflection out) {
    BOOL deferred=[desc.label isEqualToString:@"Hidden/Internal-DeferredShading"];
    BOOL skin=MFXSubsurfaceCandidate(desc);
    if ((!deferred && !skin) || !originalReflect) return nil;
    MTLPipelineOption audit=options | MTLPipelineOptionBindingInfo;
    if (skin) audit|=MTLPipelineOptionBufferTypeInfo;
    MTLRenderPipelineReflection *data=nil;
    NSError *error=nil;
    Pipeline state=originalReflect(device,@selector(newRenderPipelineStateWithDescriptor:options:reflection:error:),
                                   desc,audit,&data,&error);
    if (!state) return nil;
    if (out) *out=data;
    if (data) {
        if (deferred) MFXSceneLightingReflectDeferred(state,data);
        if (skin) MFXSubsurfaceReflect(state,desc,data);
    }
    return state;
}
Pipeline __attribute__((ns_returns_retained)) PipelineBasic(id device,SEL cmd,Descriptor desc,NSError **error) {
    Pipeline inspected=Inspect(device,desc,MTLPipelineOptionNone,nullptr);
    return inspected ?: originalCreate(device,cmd,desc,error);
}
Pipeline __attribute__((ns_returns_retained)) PipelineDetailed(id device,SEL cmd,Descriptor desc,MTLPipelineOption opts,Reflection out,NSError **error) {
    Pipeline inspected=Inspect(device,desc,opts,out);
    return inspected ?: originalReflect(device,cmd,desc,opts,out,error);
}
void PipelineChanged(id self,SEL sel,Pipeline state) {
    setPipeline(self,sel,state);
    // Discover the deferred pipeline before a setting can be enabled.
    // Material-slot tracking only starts after an effect is selected.
    if (MFXSceneLightingNeedsFrameTracking()) MFXSceneLightingObservePipeline(self,state);
}
void TextureChanged(id self,SEL sel,Texture texture,NSUInteger i) {
    setTexture(self,sel,texture,i);
    if (i<4 && MFXSceneLightingTracksMaterialBindings()) MFXSceneLightingObserveFragmentTexture(self,texture,i);
}
void TexturesChanged(id self,SEL sel,Textures textures,NSRange range) {
    setTextures(self,sel,textures,range);
    if (range.location>=4 || !MFXSceneLightingTracksMaterialBindings()) return;
    for (NSUInteger i=0;i<range.length && i<4-range.location;++i)
        MFXSceneLightingObserveFragmentTexture(self,textures ? textures[i] : nil,range.location+i);
}
void StoreColor(id self,SEL sel,MTLStoreAction action,NSUInteger index) {
    if (index<2 && action==MTLStoreActionDontCare && MFXSceneLightingRetainsAttachments(self))
        action=MTLStoreActionStore;
    setColor(self,sel,action,index);
    [MFXContextForEncoder(self) setColorStoreAction:action atIndex:index encoder:self];
}
void StoreDepth(id self,SEL sel,MTLStoreAction action) {
    if (action==MTLStoreActionDontCare && MFXSceneLightingRetainsAttachments(self)) action=MTLStoreActionStore;
    setDepth(self,sel,action);
    [MFXContextForEncoder(self) setDepthStoreAction:action encoder:self];
}
void End(id self,SEL sel) {
    GPMWorldFrameContext *context=MFXContextForEncoder(self);
    endEncoder(self,sel);
    if (!context) return;
    [context endRenderEncoder:self];
    MFXSceneLightingFinish(context,self,renderFactory);
    MFXAttachEncoder(self,nil);
}
bool InstallEncoder(id<MTLRenderCommandEncoder> encoder,IMP create) {
    static dispatch_once_t once;
    static bool hooks;
    dispatch_once(&once,^{
        Class cls=object_getClass(encoder);
        renderFactory=create;
        hooks=ReplaceMetalMethod(cls,@selector(endEncoding),End,endEncoder) &&
            ReplaceMetalMethod(cls,@selector(setColorStoreAction:atIndex:),StoreColor,setColor) &&
            ReplaceMetalMethod(cls,@selector(setDepthStoreAction:),StoreDepth,setDepth) &&
            ReplaceMetalMethod(cls,@selector(setRenderPipelineState:),PipelineChanged,setPipeline) &&
            ReplaceMetalMethod(cls,@selector(setFragmentTexture:atIndex:),TextureChanged,setTexture) &&
            ReplaceMetalMethod(cls,@selector(setFragmentTextures:withRange:),TexturesChanged,setTextures);
        Log(@"lighting encoder observers=%d",hooks);
    });
    return hooks;
}
}
void StartLighting(id<MTLDevice> device) {
    if (!Mainland73() || !device) return;
    NSString *root=[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"GenshinPadMode.framework"];
    if (!MFXSceneLightingConfigure(root,device)) { Log(@"lighting pipelines unavailable"); return; }
    Class cls=object_getClass(device);
    bool ready=ReplaceMetalMethod(cls,@selector(newRenderPipelineStateWithDescriptor:options:reflection:error:),
                                  PipelineDetailed,originalReflect) &&
        ReplaceMetalMethod(cls,@selector(newRenderPipelineStateWithDescriptor:error:),PipelineBasic,originalCreate);
    configured=ready;
    Log(@"lighting pipeline observers=%d",ready);
}
MTLRenderPassDescriptor *PrepareLighting(id<MTLCommandBuffer> buffer,MTLRenderPassDescriptor *pass,bool world) {
    if (!configured || !world || !pass || !MFXSceneLightingNeedsFrameTracking()) return pass;
    GPMWorldFrameContext *frame=MFXExistingContextForCommandBuffer(buffer);
    if (!frame && [pass.depthAttachment.texture.label isEqualToString:@"InnerTarget of MainCamera(Clone)"])
        frame=MFXContextForCommandBuffer(buffer);
    return frame ? MFXSceneLightingPreparePass(frame,pass) : pass;
}
id<MTLRenderCommandEncoder> BindLighting(id<MTLCommandBuffer> buffer,id<MTLRenderCommandEncoder> encoder,
                                         MTLRenderPassDescriptor *pass,IMP create) {
    if (!configured || !encoder || !MFXSceneLightingNeedsFrameTracking()) return encoder;
    auto frame=MFXExistingContextForCommandBuffer(buffer);
    if (!frame || !InstallEncoder(encoder,create)) return encoder;
    [frame beginRenderEncoder:encoder descriptor:pass];
    MFXAttachEncoder(encoder,frame);
    return MFXSceneLightingObservePass(frame,encoder,pass,create);
}
bool LightingReady(Option id) {
    if (!configured) return false;
    switch (id) {
        case Option::IndirectLight: return PaimoniaGlobalIlluminationState()>=0;
        case Option::Subsurface: return PaimoniaSubsurfaceScatteringState()>=0;
        case Option::Reflection: return PaimoniaReflectionsState()>=0;
        case Option::VolumetricFog: return PaimoniaVolumetricFogState()>=0;
        default: return false;
    }
}
bool SetLighting(Option id,int value) {
    if (!LightingReady(id)) return !value;
    switch (id) {
        case Option::IndirectLight: return PaimoniaSetGlobalIllumination(value);
        case Option::Subsurface: return PaimoniaSetSubsurfaceScattering(value);
        case Option::Reflection: return PaimoniaSetReflections(value);
        case Option::VolumetricFog: return PaimoniaSetVolumetricFog(value);
        default: return false;
    }
}
}
