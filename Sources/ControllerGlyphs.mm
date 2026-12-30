// iOS version of GenshinDesktopMode's native controller prompts. Keep the
// game's action map, confirm/cancel convention and input family intact.
#import "ControllerGlyphs.hpp"
#import "MobileBindings.hpp"
#import <GameController/GameController.h>
#include "Features/ControllerSprites.hpp"
#include <cstring>

namespace PadMode {
namespace {
using namespace DesktopControllerUI;
using namespace DesktopControllerSprites;
using LoadFn=void *(*)(void *,void *,void *,void *);
static __weak GCController *selected;
static Model model=Model::Unknown;
static Transport transport=Transport::Unknown;
static Skin skin=Skin::Native;
static bool dirty;
static void *loaderClass, *methodInfo;
static unsigned proxyOffset;
static NSString *const styleKey=@"GPM.DualSenseStyle";

Model Identify(GCController *pad) {
    if (!pad || pad.isSnapshot || !pad.extendedGamepad) return Model::Unknown;
    auto is=[&](Class cls) {
        return [pad.extendedGamepad isKindOfClass:cls] || [pad.physicalInputProfile isKindOfClass:cls];
    };
    if (is(GCDualSenseGamepad.class)) return Model::DualSense;
    if (is(GCDualShockGamepad.class)) return Model::DualShock;
    if (is(GCXboxGamepad.class)) return Model::Xbox;
    for (NSString *s in @[pad.productCategory ?: @"",pad.vendorName ?: @""]) {
        if ([s localizedCaseInsensitiveContainsString:@"dualsense"]) return Model::DualSense;
        if ([s localizedCaseInsensitiveContainsString:@"dualshock"]) return Model::DualShock;
        if ([s localizedCaseInsensitiveContainsString:@"playstation"]) return Model::PlayStation;
        if ([s localizedCaseInsensitiveContainsString:@"xbox"]) return Model::Xbox;
    }
    return Model::Unknown;
}
Transport Connection(GCController *pad) {
    // Do not infer a cable from a full battery or a form-fitting attachment.
    for (NSString *s in @[pad.productCategory ?: @"",pad.vendorName ?: @""]) {
        if ([s localizedCaseInsensitiveContainsString:@"USB"]) return Transport::USB;
        if ([s localizedCaseInsensitiveContainsString:@"Bluetooth"]) return Transport::Bluetooth;
    }
    return Transport::Unknown;
}
void Select(GCController *pad) {
    selected=pad;
    model=Identify(pad);
    transport=Connection(pad);
    skin=Resolve(model,transport,Preference(DualSenseStyle()));
    dirty=skin!=Skin::Native;
    Log(@"controller glyph model=%u transport=%u skin=%u",unsigned(model),unsigned(transport),unsigned(skin));
}

bool Key(void *str,char (&text)[64]) {
    if (!str || !HasType(str,"String")) return false;
    const auto n=UI::Read<int>(str,16);
    if (n<=0 || n>=64) return false;
    for (int i=0;i<n;++i) {
        uint16_t c=UI::Read<uint16_t>(str,20+2*i);
        if (!c || c>127) return false;
        text[i]=char(c);
    }
    text[n]=0;
    return true;
}
bool Matches(void *sprite,const char *expected) {
    char name[64];
    return HasType(sprite,"Sprite") && Key(UI::Property(sprite,"get_name"),name) && !strcmp(name,expected);
}
void *LoadSprite(void *loader,void *key,void *atlas,void *method) {
    auto original=Native<LoadFn>(GameHook::ControllerSprite);
    char group[64],keyText[64];
    if (NSThread.isMainThread && skin!=Skin::Native && UI::Type(loader)==loaderClass &&
        Key(atlas,group) && !strcmp(group,category) && Key(key,keyText)) {
        if (auto candidate=Replacement(keyText,skin)) {
            void *replacement=UI::String(candidate);
            void *image=replacement ? original(loader,replacement,atlas,method) : nullptr;
            if (Matches(image,candidate)) {
#if defined(GPM_DEVICE_TESTS)
                static unsigned reports;
                if (reports++<20) Log(@"controller glyph mapped %s -> %s",keyText,candidate);
#endif
                return image;
            }
            static unsigned misses;
            if (misses++<5) Log(@"controller glyph missing %s, using %s",candidate,keyText);
        }
    }
    return original(loader,key,atlas,method);
}

// Require the live method to agree with the signed build's fingerprint,
// the owning class and both argument types before installing the callback.
void *SpriteMethod(void *cls) {
    auto next=GameAddress<void *(*)(void *,void **)>(GameSymbol::ClassMethods);
    auto result=GameAddress<void *(*)(void *)>(GameSymbol::MethodResult);
    auto count=GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    auto arg=GameAddress<void *(*)(void *,unsigned)>(GameSymbol::MethodParameter);
    auto type=GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    void *iter=nullptr;
    while (auto m=next(cls,&iter)) {
        if (MethodCode(m)==GameAddress<void *>(GameSymbol::ControllerSprite) && count(m)==2 &&
            !strcmp(ClassName(type(result(m))),"Sprite") && !strcmp(ClassName(type(arg(m,0))),"String") &&
            !strcmp(ClassName(type(arg(m,1))),"String")) return m;
    }
    return nullptr;
}
void *ResolveLoader(void *owner) {
    if (!HasType(owner,GameNames().inputOwner)) return nullptr;
    void *game=UI::Reference(owner,GameMembers().gameInput,GameNames().gameInput);
    if (!HasType(game,GameNames().gameInput)) return nullptr;
    constexpr auto proxy="PFEJDIKNOBG";
    if (!proxyOffset && !FindFieldOffset(UI::Type(game),"FFIHAPHNCMC",proxy,proxyOffset)) return nullptr;
    void *loader=UI::Read<void *>(game,proxyOffset);
    if (!HasType(loader,proxy)) return nullptr;
    auto type=UI::Type(loader);
    if (!methodInfo) {
        auto method=SpriteMethod(type);
        if (!method || !Bind(GameHook::ControllerSprite,LoadSprite)) return nullptr;
        methodInfo=method;
        loaderClass=type;
        Log(@"controller glyph atlas verified");
    }
    return loaderClass==type ? loader : nullptr;
}
void *RemapCached(void *sprite,void *loader,void *atlas) {
    char name[64];
    if (!sprite || !Key(UI::Property(sprite,"get_name"),name)) return nullptr;
    auto mapped=Replacement(name,skin);
    if (!mapped) return nullptr;
    void *args[]={UI::String(mapped),atlas};
    void *next=args[0] ? Call(methodInfo,loader,args) : nullptr;
    return Matches(next,mapped) ? next : nullptr;
}
bool RefreshCached(void *loader) {
    static auto cls=FindClass("UnityEngine.UI.dll","UnityEngine.UI","Image");
    static auto images=ManagedTypeObject(cls);
    static auto resources=FindClass("UnityEngine.CoreModule.dll","UnityEngine","Resources");
    static auto find=FindTypeArgumentMethod(resources,"FindObjectsOfTypeAll");
    static auto get=TypedMethod(cls,"get_sprite","Sprite",{});
    static auto set=TypedMethod(cls,"set_sprite","Void",{"Sprite"});
    static auto overrideSetter=TypedMethod(cls,"set_overrideSprite","Void",{"Sprite"});
    static unsigned offset;
    static bool hasOverride=overrideSetter && FindFieldOffset(cls,"m_OverrideSprite","Sprite",offset);
    if (!images || !find || !get || !set) return false;
    void *args[]={images};
    auto result=Call(find,nullptr,args);
    const auto count=UI::Read<uint64_t>(result,24);
    void *atlas=UI::String(category);
    if (!result || !atlas || count>32768) return false;
    unsigned replaced=0;
    for (uint64_t i=0;i<count;++i) {
        auto view=UI::Read<void *>(result,32+8*i);
        if (!view) continue;
        if (auto next=RemapCached(Call(get,view),loader,atlas)) {
            void *arg[]={next};
            if (UI::Invoke(view,set,arg)) ++replaced;
        }
        // get_overrideSprite falls back to sprite. Inspect the field to
        // avoid creating an override when the game had none.
        if (hasOverride) {
            if (auto next=RemapCached(UI::Read<void *>(view,offset),loader,atlas)) {
                void *arg[]={next};
                if (UI::Invoke(view,overrideSetter,arg)) ++replaced;
            }
        }
    }
    Log(@"controller glyph refreshed=%u images=%llu skin=%u",replaced,count,unsigned(skin));
    return true;
}
} // namespace

void ObserveController(GCController *active) {
    if (!Mainland73() || !NSThread.isMainThread) return;
    if (active && !active.isSnapshot && active.extendedGamepad) {
        if (selected!=active) Select(active);
        return;
    }
    GCController *only=nil;
    unsigned count=0;
    for (GCController *pad in GCController.controllers) {
        if (pad.isSnapshot || !pad.extendedGamepad) continue;
        if (selected==pad) return;
        only=pad;
        ++count;
    }
    GCController *next=count==1 ? only : nil;
    if (next || selected || model!=Model::Unknown) Select(next);
}
void RefreshControllerGlyphs(void *owner) {
    if (!Mainland73() || !dirty || !InputReady() || !NSThread.isMainThread) return;
    auto loader=ResolveLoader(owner);
    if (!loader) {
#if defined(GPM_DEVICE_TESTS)
        static bool reported;
        if (!reported) Log(@"controller glyph awaiting UI owner proxy=%u",proxyOffset);
        reported=true;
#endif
        return;
    }
    dirty=false;
    if (!RefreshCached(loader)) Log(@"controller glyph cache unavailable, fresh prompts only");
}
bool HasDualSense() { return model==Model::DualSense; }
int DualSenseStyle() {
    NSInteger value=[NSUserDefaults.standardUserDefaults integerForKey:styleKey];
    return value==1 || value==2 ? int(value) : 0;
}
bool SetDualSenseStyle(int value) {
    if (!HasDualSense() || value<0 || value>2) return false;
    if (value) [NSUserDefaults.standardUserDefaults setInteger:value forKey:styleKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:styleKey];
    Select(selected);
    return true;
}
}
