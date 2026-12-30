// iOS adaptation of Paimonia's lens, projection and per-scene fog handling.
#import "CameraOptions.hpp"
#import "MobileBindings.hpp"
#import "FrameGeneration.hpp"
#import "Lighting.hpp"
#include <algorithm>
#include "Features/WideAngleProjection.hpp"
#include "Features/WorldOptions.hpp"

namespace PadMode {
namespace {
using PaimoniaRender::Projection;
using LensFn=void (*)(void *,float,void *);
struct Camera {
    void *object=nullptr,*layer=nullptr,*getProjection=nullptr,*getStable=nullptr;
    void *setProjection=nullptr,*setStable=nullptr,*reset=nullptr,*resetHistory=nullptr;
    void *lensSetter=nullptr;
    PaimoniaRender::WorldLens lens{};
};
Camera world;
float scale;
bool resetRequired;
void *activeScene,*readFog,*writeFog;
FogControl fog;
bool lensAvailable;
struct Fog { int scene; bool on; };
bool ResolveFog() {
    if (!activeScene || !readFog || !writeFog) {
        auto scene=FindClass("UnityEngine.CoreModule.dll","UnityEngine.SceneManagement","SceneManager");
        auto settings=FindClass("UnityEngine.CoreModule.dll","UnityEngine","RenderSettings");
        activeScene=TypedMethod(scene,"GetActiveScene","Scene",{});
        readFog=TypedMethod(settings,"get_fog","Boolean",{});
        writeFog=TypedMethod(settings,"set_fog","Void",{"Boolean"});
    }
    return activeScene && readFog && writeFog;
}
Fog ReadFog() {
    if (!IsWorldCamera(MainCamera()) || !ResolveFog()) return {};
    void *id=Call(activeScene), *value=Call(readFog);
    if (!HasType(id,"Scene") || !HasType(value,"Boolean")) return {};
    return {UI::Read<int>(id,16),UI::Read<bool>(value,16)};
}
bool SetFog(bool hide) {
    auto f=ReadFog();
    if (!f.scene) return true; // apply or restore on the next world frame
    auto action=fog.plan(hide,f.scene,f.on);
    if (action!=FogControl::Change::none) {
        bool next=!hide;
        void *args[]={&next};
        if (!UI::Invoke(nullptr,writeFog,args)) return false;
        auto observed=ReadFog();
        if (observed.scene!=f.scene || observed.on!=next) return false;
        Log(@"fog scene=%d hidden=%d",f.scene,hide);
    }
    fog.confirmed(hide,f.scene,action!=FogControl::Change::none);
    return true;
}
float Lens() {
    auto n=UI::Property(world.object,"get_fieldOfView");
    if (!HasType(n,"Single")) return 0;
    float f=UI::Read<float>(n,16);
    return f>0 && f<180 ? f : 0;
}
void SetLens(void *object,float gameAngle,void *method) {
    if (NSThread.isMainThread && object && object==world.object && world.lensSetter) {
        int requested=Value(Option::WideAngle);
        if (requested || world.lens.applied)
            gameAngle=world.lens.request(gameAngle,requested && MainCamera()==object ? requested : 0);
    }
    Native<LensFn>(GameHook::WorldLens)(object,gameAngle,method);
}
bool ReadProjection(void *getter, Projection &p) {
    void *matrix=Call(getter,world.object);
    if (!HasType(matrix,"Matrix4x4")) return false;
    memcpy(p.elements,static_cast<char *>(matrix)+16,sizeof(p.elements));
    return p.perspective();
}
#include "Features/LightSources.hpp"
bool WriteProjection(void *setter, Projection &p) {
    void *args[]={p.elements};
    return UI::Invoke(world.object,setter,args);
}
bool RestoreProjection() {
    Projection current,stable;
    if (!ReadProjection(world.getProjection,current) || !ReadProjection(world.getStable,stable)) return false;
    if (current.hasVerticalScale(scale) &&
        (!UI::Invoke(world.object,world.reset) || !ReadProjection(world.getProjection,current))) return false;
    return !stable.hasVerticalScale(scale) || WriteProjection(world.setStable,current);
}
bool Prepare(void *camera) {
    if (!IsWorldCamera(camera)) return false;
    if (world.object!=camera) {
        auto layer=UI::PostProcessLayer(camera);
        if (!layer) return false;
        void *layerClass=UI::Type(layer);
        auto method=TypedMethod(layerClass,"OnPreCull","Void",{});
        if (!method || MethodCode(method)!=GameAddress<void *>(GameSymbol::PostProcess)) return false;
        auto type=UI::Type(camera);
        Camera next{camera,layer,FindMethod(type,"get_projectionMatrix",0),
            FindMethod(type,"get_nonJitteredProjectionMatrix",0),FindMethod(type,"set_projectionMatrix",1),
            FindMethod(type,"set_nonJitteredProjectionMatrix",1),FindMethod(type,"ResetProjectionMatrix",0),
            FindMethod(layerClass,"ResetHistory",0),TypedMethod(type,"set_fieldOfView","Void",{"Single"})};
        if (!next.lensSetter || !next.getProjection || !next.getStable || !next.setProjection ||
            !next.setStable || !next.reset || !FindMethod(type,"get_fieldOfView",0)) return false;
        uintptr_t target=reinterpret_cast<uintptr_t>(MethodCode(next.lensSetter));
        if (!target || !RuntimeImageRange(target-gameSlide,4,false)) return false;
        auto op=*reinterpret_cast<const uint32_t *>(target);
        if ((op&0xfc000000u)==0x14000000u)
            target+=(static_cast<int64_t>((op&0x03ffffffu)^0x02000000u)-0x02000000)*4;
        if (target!=GameAddress<uintptr_t>(GameSymbol::WorldLens)) return false;
        world=next;
        scale=0;
        resetRequired=Value(Option::WideAngle)>0;
    }
    Projection projection;
    if (!ReadProjection(world.getProjection,projection)) return false;
    lensAvailable=true;
    return true;
}
} // namespace
bool CameraOptionReady(Option id) {
    if (!Mainland73() || !NSThread.isMainThread) return false;
    if (id==Option::HideFog) return ResolveFog();
    if (id==Option::WideAngle) return lensAvailable || Prepare(MainCamera());
    return false;
}
bool ApplyCameraOption(Option id,int value) {
    if (id==Option::HideFog) {
        if (!IsWorldCamera(MainCamera())) Log(@"fog deferred hidden=%d",value!=0);
        return SetFog(value!=0);
    }
    if (id!=Option::WideAngle) return false;
    if (value && (!CameraOptionReady(id) || !Bind(GameHook::WorldLens,SetLens))) return false;
    resetRequired=Value(Option::WideAngle)!=value;
    if (resetRequired) InvalidateHistory();
    return true;
}
void TrackCamera(void *camera,bool isWorld) {
    if (!Mainland73()) return;
    LightingScene(isWorld);
    if (!isWorld) return;
    if (!lensAvailable || ((Value(Option::WideAngle) || PaimoniaSceneLightingNeedsCamera()) && camera!=world.object)) Prepare(camera);
    bool hidden=Value(Option::HideFog);
    if (fog.needsUpdate(hidden)) SetFog(hidden);
}
void BeforeWorldCull(void *layer) {
    if (!NSThread.isMainThread || layer!=world.layer || !world.object ||
        (!scale && !world.lens.applied && !resetRequired) || MainCamera()!=world.object) return;
    if (!Value(Option::WideAngle) && world.lens.applied) {
        if (world.lens.owns(Lens())) {
            // Go through the unmodified native setter when the camera is paused.
            Native<LensFn>(GameHook::WorldLens)(world.object,world.lens.native,world.lensSetter);
        }
        world.lens={};
    }
    auto next=world.lens.applied ? PaimoniaRender::VerticalProjectionScale(world.lens.applied) : 0;
    if (scale && scale!=next) {
        if (!RestoreProjection()) return;
        scale=0;
        resetRequired=true;
    }
    if (resetRequired && world.resetHistory) UI::Invoke(layer,world.resetHistory);
    resetRequired=false;
}
void UpdateLens(void *layer) {
    if (!NSThread.isMainThread || layer!=world.layer || !world.object || !world.lens.applied ||
        !Value(Option::WideAngle) || MainCamera()!=world.object) return;
    Projection stable,current;
    float next=PaimoniaRender::VerticalProjectionScale(world.lens.applied);
    if (!ReadProjection(world.getProjection,current) || !ReadProjection(world.getStable,stable)) return;
    if (!current.hasVerticalScale(next) || !stable.hasVerticalScale(next)) {
        auto saved=stable;
        stable.setVerticalScale(next);
        current.setVerticalScale(next);
        if (!WriteProjection(world.setStable,stable)) return;
        if (!WriteProjection(world.setProjection,current)) {
            WriteProjection(world.setStable,saved);
            return;
        }
    }
    if (scale!=next) Log(@"world angle=%.1f native=%.1f lens=%.1f projection=%.5f",world.lens.applied,world.lens.native,Lens(),current.elements[5]);
    scale=next;
}
void AfterWorldCull(void *layer) {
    UpdateLens(layer);
    if (NSThread.isMainThread && layer==world.layer && world.object && PaimoniaSceneLightingNeedsCamera() &&
        MainCamera()==world.object && IsWorldCamera(world.object)) PublishLightingCamera();
}
}
