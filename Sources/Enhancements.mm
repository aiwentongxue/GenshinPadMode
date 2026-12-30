#if defined(GPM_DEVICE_TESTS)
#import "../Tests/WorldSamples.hpp"
#endif
#import "Lighting.hpp"
#import "FrameGeneration.hpp"
#include <vector>
#import "MobileBindings.hpp"
#import "Options.hpp"
#import "CameraOptions.hpp"
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#include <cmath>
#include <utility>
#include <map>
#import <os/proc.h>
#include "Features/SceneDetailPolicy.hpp"
#include "Features/TeleportTransition.hpp"
#include "Features/DialoguePulse.hpp"

namespace PadMode {
#if defined(GPM_DEVICE_TESTS)
static constexpr bool diagnosticsEnabled = true;
#else
static constexpr bool diagnosticsEnabled = false;
#endif
static bool VoidCall(void *method, void *object, void **args=nullptr) {
    return UI::Invoke(object,method,args);
}
static uintptr_t MethodAddress(void *method) { return reinterpret_cast<uintptr_t>(MethodCode(method)); }
static unsigned MemberOffset(void *cls, const char *name, const char *type) {
    unsigned result = 0;
    return FindFieldOffset(cls,name,type,result) ? result : 0;
}
static void *TypeObject(const char *image, const char *space, const char *name) {
    return ManagedTypeObject(FindClass(image,space,name));
}
template<size_t N> static bool Matches(uintptr_t address,const uint32_t (&words)[N]) {
    return EntryMatches(address,words,sizeof(words));
}
#include "Features/DomainMap.hpp"
#include "Features/SceneDetail.hpp"
#include "Features/SubsurfaceProfiles.hpp"

void LightingScene(bool world) {
    if (!Mainland73() || Value(Option::Reflection)!=1) return;
    auto &profile=NativeDomainMap::mainland73;
    auto id=world ? NativeDomainMap::CurrentScene(profile,NativeDomainMap::ModuleTable(profile)) : 0;
    bool active=PaimoniaPublishReflectionScene(id);
#if defined(GPM_DEVICE_TESTS)
    static unsigned prev=~0u;
    if (prev!=id) Log(@"lighting reflection scene=%u enabled=%d",id,active);
    prev=id;
#else
    (void)active;
#endif
}
#include "Features/Paimon.hpp"
#include "Features/Distance.hpp"
#include "Features/Teleport.hpp"
#include "Features/TouchInteraction.hpp"

namespace {
using Action = void (*)(void *,void *);
using Step = bool (*)(void *,void *);
std::array<std::atomic<int>,OptionCount> values{};
std::array<int,OptionCount> pending{};
NSString *Preference(size_t i) { return [NSString stringWithFormat:@"GPM.Mobile.%s",OptionKeys[i]]; }

bool ActiveGame() {
    return NSThread.isMainThread && NativeDomainMap::HasDrawable() &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        GameWindow().rootViewController && !GameWindow().rootViewController.presentedViewController;
}
bool ShowCrafting(bool material) {
    if (!Value(Option::RemoteCraft) || !ActiveGame()) return false;
    const char *page = CurrentPageName();
    if (!page || (material ? !strcmp(page,"JHCAJGEAIJC") : !WorldPage())) return false;
    auto show = GameAddress<bool (*)(void *,void *,void *,void *,void *)>(GameSymbol::ShowCrafting);
    auto name = UI::String("SynthesisPage");
    const bool opened = name && show(name,nullptr,nullptr,nullptr,nullptr);
    if (diagnosticsEnabled) Log(@"craft material=%d opened=%d",material,opened);
    return opened;
}
void CraftMaterial(void *source,void *method) {
    if (source && ShowCrafting(true)) return;
    Native<Action>(GameHook::MaterialCraft)(source,method);
}
bool CraftAvailable() {
    auto method = TypedMethod(NativeDomainMap::Class("OOECEKFNCEI"),"PINKDNGBPJF","Void",{});
    return method && MethodCode(method)==GameAddress<void *>(GameSymbol::MaterialCraft);
}
bool TeamBar(void *bar) {
    if (!HasType(bar,"MonoInLevelProgressBar")) return false;
    auto transform = UI::Property(bar,"get_transform");
    auto parent = UI::Property(transform,"get_parent");
    return UI::Visible(transform) &&
        [UI::Text(UI::Property(transform,"get_name")) isEqualToString:@"TeamLoadingBar(Clone)"] &&
        [UI::Text(UI::Property(parent,"get_name")) isEqualToString:@"InLevelMainPage"];
}
// The game's original coroutine owns both the first frame and the completion.
bool TeamStep(void *enumerator,void *method) {
    auto step = Native<Step>(GameHook::TeamLoading);
    if (!Value(Option::SkipTeamBar) || !NSThread.isMainThread ||
        UI::Read<int>(enumerator,0x20)!=1) return step(enumerator,method);
    auto context = UI::Read<char *>(enumerator,0x18);
    float duration = UI::Read<float>(context,0x764), elapsed = UI::Read<float>(context,0x610);
    if (duration!=2.f || !(elapsed>=0 && elapsed<duration) || !TeamBar(UI::Read<void *>(context,0x2c0)))
        return step(enumerator,method);
    float immediate = 0;
    memcpy(context+0x764,&immediate,sizeof(immediate));
    const bool next = step(enumerator,method);
    if (UI::Read<float>(context,0x764)==0) memcpy(context+0x764,&duration,sizeof(duration));
    if (diagnosticsEnabled) Log(@"team loading timer completed elapsed=%.3f",elapsed);
    return next;
}
bool TeamAvailable() {
    constexpr uint32_t comparison[]{0xbd461288,0xbd476680,0x1e202100,0x54000265};
    return Matches(gameLayout->addresses[static_cast<size_t>(GameSymbol::TeamComparison)],comparison);
}

using Key = AutoInteractionPulse::Key;
std::atomic<bool> speaking;
std::atomic<Key> requestedKey{Key::none};
bool sawDialogue;
double worldSince;
NSTimer *dialogueTimer;
Key FirstChoice(void *choices) {
    int first=-1, hinted=-1, selected=-1, count=0;
    for (int i=0; i<16; ++i) {
        char name[4];
        snprintf(name,sizeof(name),"%d",i);
        auto row=UI::Child(choices,name);
        if (!UI::Visible(row)) continue;
        if (first<0) first=i;
        ++count;
        if (UI::Visible(UI::Child(row,"Key/Key(Clone)/Key_PC"))) {
            if (hinted>=0) return Key::none;
            hinted=i;
        }
        if (UI::Visible(UI::Child(row,"ImgBg/ImgSelect"))) selected=selected==-1 ? i : -2;
    }
    if (first<0) return Key::none;
    int focused = hinted>=0 ? hinted : selected;
    return focused==first || (count==1 && focused==-1) ? Key::interact : Key::none;
}

bool UpdateDialogue() {
    if (speaking && [GameWindow().rootViewController.presentedViewController.view.accessibilityIdentifier hasPrefix:@"GPM."]) {
        requestedKey=Key::none;
        return true;
    }
    if (!ActiveGame()) return false;
    const bool world=WorldPage();
    const bool touch=CurrentInputMode()!=InputMode::KeyboardMouse;
    void *talk = UI::Property(UI::FindObject("/Canvas/Dialogs/DialogLayer(Clone)/TalkDialog/GrpTalk"),"get_transform");
    if (UI::Visible(talk)) {
        sawDialogue=true;
        worldSince=0;
        auto choices=UI::Child(talk,"GrpSelect");
        requestedKey=touch ? Key::none : UI::Visible(choices) ? FirstChoice(choices) : Key::advanceDialogue;
        if (touch && speaking && TouchInteraction::Due()) TouchInteraction::Dialogue(talk,choices);
        return true;
    }
    requestedKey=Key::none;
    const double now = CACurrentMediaTime();
    if (world && !sawDialogue) {
        if (!touch) requestedKey=Key::interact;
        else if (speaking && TouchInteraction::Due()) TouchInteraction::World();
        worldSince=0;
        return true;
    }
    if (!speaking) return false;
    if (worldSince==0) worldSince=now;
    return now-worldSince<.7;
}

bool ToggleDialogue() {
    if (speaking) { StopDialogue(); return true; }
    sawDialogue=false;
    worldSince=0;
    if (!UpdateDialogue()) return false;
    speaking=true;
    TouchInteraction::reports=0;
    TouchInteraction::nextAttempt=0;
    dialogueTimer=[NSTimer scheduledTimerWithTimeInterval:.080 repeats:YES block:^(NSTimer *) {
        if (!UpdateDialogue()) StopDialogue();
    }];
    if (diagnosticsEnabled) Log(@"dialogue active=1");
    return true;
}

bool ApplyOption(Option id,int value) {
    if (!IsValid(id,value) || (value && !Ready(id))) return false;
    switch (id) {
        case Option::IndirectLight: case Option::Reflection: case Option::VolumetricFog: case Option::Subsurface:
            if (!SetLighting(id,value)) return false;
            break;
        case Option::SceneDetail: if (!NativeSceneDetail::Apply(value)) return false; break;
        case Option::WideAngle: case Option::HideFog: if (!ApplyCameraOption(id,value)) return false; break;
        case Option::ClearCharacter: SetVisibleCharacter(value); break;
        case Option::Distance: NativeCameraDistance::maximum.store(value / 10.f); break;
        case Option::RemoteCraft:
            if (value && !Bind(GameHook::MaterialCraft,CraftMaterial)) return false;
            break;
        case Option::FollowPaimon: NativePaimonFollow::enabled=value; break;
        case Option::SkipTeamBar:
            if (value && !Bind(GameHook::TeamLoading,TeamStep)) return false;
            break;
        case Option::DomainMap:
            if (value && !NativeDomainMap::Install()) return false;
            break;
        case Option::ShortTeleport:
            if (!NativeTeleport::Set(value)) return false;
            break;
        default: break;
    }
    const auto index=static_cast<size_t>(id);
    values[index]=value;
    pending[index]=0;
    if (diagnosticsEnabled) Log(@"option %s value=%d",OptionKeys[index],value);
    return true;
}
} // namespace

int Value(Option id) {
    const auto index=static_cast<size_t>(id);
    return index<values.size() ? values[index].load() : 0;
}

bool Ready(Option id) {
    if (!NativeDomainMap::HasDrawable()) return false;
    switch (id) {
        case Option::IndirectLight: case Option::Reflection: case Option::VolumetricFog: case Option::Subsurface:
            return LightingReady(id);
        case Option::SceneDetail: return NativeSceneDetail::Ready();
        case Option::Anisotropy: return SamplerReady();
        case Option::WideAngle: case Option::HideFog: return CameraOptionReady(id);
        case Option::Distance: return NativeCameraDistance::Ready();
        case Option::ClearCharacter: return true;
        case Option::RemoteCraft: return CraftAvailable();
        case Option::RemoteExpedition: return UIOwner()!=nullptr;
        case Option::FollowPaimon: return NativePaimonFollow::VerifiedProfile()!=nullptr;
        case Option::SkipTeamBar: return TeamAvailable();
        case Option::DomainMap: return NativeDomainMap::VerifiedProfile()!=nullptr;
        case Option::ShortTeleport: return NativeTeleport::VerifiedProfile()!=nullptr;
        default: return false;
    }
}

#if defined(GPM_DEVICE_TESTS)
#include "../Tests/EnhancementChecks.hpp"
void RunEnhancementChecks(NSString *command,bool world) { Trial::Run(command,world); }
#endif
bool SetOption(Option id,int value) {
#if defined(GPM_DEVICE_TESTS)
    Trial::Cancel(id);
#endif
    if (!Mainland73() || !NSThread.isMainThread || !ApplyOption(id,value)) return false;
    NSString *key=Preference(static_cast<size_t>(id));
    if (value) [NSUserDefaults.standardUserDefaults setInteger:value forKey:key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    return true;
}
void ResetEnhancements() {
    StopDialogue();
    for (size_t i=0;i<OptionCount;++i) SetOption(static_cast<Option>(i),0);
}
void StartEnhancements() {
    if (!Mainland73()) return;
    NativeCameraDistance::Prepare();
    NativeSceneDetail::Start();
    NativeSubsurfaceMaterials::Install();
    for (size_t i=0;i<OptionCount;++i) {
        NSInteger v=[NSUserDefaults.standardUserDefaults integerForKey:Preference(i)];
        if (v>0 && v<=300 && IsValid(static_cast<Option>(i),v)) pending[i]=static_cast<int>(v);
    }
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *) {
        if (!ActiveGame() || !UIOwner()) return;
#if defined(GPM_DEVICE_TESTS)
        static bool status;
        if (!status && IsWorldCamera(MainCamera())) {
            status=true;
            unsigned available=0;
            for (size_t i=0;i<OptionCount;++i) if (Ready(static_cast<Option>(i))) available|=1u<<i;
            Log(@"mobile features ready=%04x activeWorld=%d teleport=%d",available,WorldPage(),NativeTeleport::Install(false));
        }
#endif
        for (size_t i=0;i<OptionCount;++i) if (pending[i]) ApplyOption(static_cast<Option>(i),pending[i]);
        NativePaimonFollow::Tick();
        NativeSceneDetail::Tick();
    }];
}
void BeforeCanvas() {
    if (!Mainland73()) return;
    RefreshFrameCaptionBeforeCanvas();
    NativeTeleport::BeforeCanvas();
    NativeSubsurfaceMaterials::BeforeCanvas();
}
bool RunQuickAction(QuickAction id) {
    if (!ActiveGame()) return false;
    if (id==QuickAction::Dialogue) return ToggleDialogue();
    if (!WorldPage()) return false;
    StopDialogue();
    if (id==QuickAction::Craft) return ShowCrafting(false);
    if (id!=QuickAction::Expedition || !Value(Option::RemoteExpedition)) return false;
    auto region=UI::String("");
    bool opened=region && GameAddress<bool (*)(void *,void *)>(GameSymbol::ShowExpedition)(nullptr,region);
    if (diagnosticsEnabled) Log(@"expedition opened=%d",opened);
    return opened;
}
bool DialogueActive() { return speaking.load(); }
void StopDialogue() {
    if (!speaking.exchange(false)) return;
    [dialogueTimer invalidate];
    dialogueTimer=nil;
    requestedKey=Key::none;
    if (diagnosticsEnabled) Log(@"dialogue active=0");
}
void DialogueInput(void *manager,bool foreground,bool fHeld,bool spaceHeld) {
    static AutoInteractionPulse pulse;
    if (!speaking.load() && pulse.pressedKey==Key::none) return;
    const auto event=pulse.update(CACurrentMediaTime(),speaking && foreground ? requestedKey.load() : Key::none,
                                  fHeld,spaceHeld);
    if (event.key!=Key::none)
        GameAddress<void (*)(void *,int,bool)>(GameSymbol::SetKey)(manager,static_cast<int>(event.key),event.down);
}
} // namespace PadMode
