#import "MobileBindings.hpp"
#import "ANRProvider.hpp"
#import "FrameGeneration.hpp"
#import "FramePolicy.hpp"
#include "ANR/ThermalPacing.hpp"
#include <atomic>

namespace PadMode {
NSNotificationName const FrameStatusChanged=@"GPM.FrameStatusChanged";
namespace {
using namespace UI;
enum class Row { Other = 0, FPS = 1, TAA = 8, Spatial = 20 };
FramePolicy policy;
anr::ThermalPacing thermalPacing;
std::atomic<bool> spatialObserved;

Row Identify(void *dropdown) {
    if (!NSThread.isMainThread || !HasType(dropdown, "MonoDropdownExtention")) return Row::Other;
    void *event = Reference(dropdown, 272, "DropdownEvent");
    void *calls = Reference(event, 16, "InvokableCallList");
    void *listeners = Reference(calls, 24, "List`1");
    if (Count(listeners) != 1) return Row::Other;
    void *action = Reference(Item(listeners, 0),16,"UnityAction`1");
    void *wrapper = Reference(action,32,"Object");
    if (!HasType(wrapper, Mainland73() ? "LFMGDFOGFIN" : "MEJFAENGGIJ")) return Row::Other;
    void *inner = Reference(wrapper,16,"UnityAction`1");
    void *target = Reference(inner,32,"Object");
    bool matches = Mainland73() ? (HasType(target,"MOBBDKGJFAA") || HasType(target,"BKPHIMBBCNC")) :
                                  HasType(target, "MMEDGIDJABO");
    if (!matches || !HasField(Type(target),24,Mainland73() ? "GNIMKLEAKOA" : "OJBCBBBGDMN") ||
        !Reference(target,16,GameNames().settings) || !HasField(Type(dropdown),256,"Int32")) return Row::Other;
    return static_cast<Row>(Read<int>(target,24));
}

// Remember only the identities of items that we appended. Read a live list
// before comparing identities, never dereference a cached managed object.
struct Extension {
    void *list=nullptr, *normal=nullptr, *star=nullptr;
};
std::array<Extension,8> extensions;
size_t nextExtension;
Extension &Additions(void *list) {
    for (auto &x:extensions) if (x.list==list) return x;
    Extension &x=extensions[nextExtension++%extensions.size()];
    x={list,nullptr,nullptr};
    return x;
}
using RefreshFn=void (*)(void *,void *);
using UpdateFn=void (*)(void *,int,void *);
using SelectFn=void (*)(void *,void *,void *);
static thread_local void *choosing;
static thread_local bool modifying;
bool hooked, checked, taaKnown, spatialKnown, starSelected, extraSelected;
bool captionDirty, canvasPending, scanning;
static void *refreshMethod;
struct Scoped {
    bool &value;
    bool previous;
    Scoped(bool &v):value(v),previous(v) { v=true; }
    ~Scoped() { value=previous; }
};
FramePolicy Conditions() {
    FramePolicy p=policy;
    if (p.spatial==Capability::Absent) p.spatialEnabled=Spatial() && SpatialAvailable();
    p.highRefresh=CanRequest120();
    p.lowPower=NSProcessInfo.processInfo.lowPowerModeEnabled;
    p.model=ANRResourcesReady() && !InterpolationFailed();
    p.scene=SceneSupportsANR();
    if (p.scene && !taaKnown) p.taaEnabled=true;
    if (p.scene && !spatialKnown && spatialObserved) p.spatialEnabled=true;
    return p;
}
void *AppendOption(void *list, int base, const char *title) {
    auto option=Item(list,base);
    auto clone=Property(option,"MemberwiseClone");
    if (!clone || clone==option || Type(clone)!=Type(option)) return nullptr;
    auto label=String(title);
    void *args[]={label};
    if (!label || !Invoke(clone,TypedMethod(Type(clone),"set_text","Void",{"String"}),args) ||
        ![Text(Property(clone,"get_text")) isEqualToString:[NSString stringWithUTF8String:title]]) return nullptr;
    int count=Count(list);
    void *add[]={clone};
    if (!Invoke(list,FindMethod(Type(list),"Add",1),add) || Count(list)!=count+1) return nullptr;
    Log(@"fps option added %s at %d",title,count);
    return clone;
}
bool RemoveLast(void *list,void *&item) {
    int i=Count(list)-1;
    if (i<1 || !item || Item(list,i)!=item) return false;
    void *args[]={&i};
    if (!Invoke(list,FindMethod(Type(list),"RemoveAt",1),args) || Count(list)!=i) return false;
    item=nullptr;
    return true;
}
bool Menu(void *dropdown,FrameMenu &menu,bool adjust) {
    if (modifying) return false;
    Scoped guard(modifying);
    void *list=Property(dropdown,"get_options");
    int count=Count(list);
    if (count<2 || count>14) return false;
    Extension &x=Additions(list);
    if (x.star && Item(list,count-1)==x.star && [Text(Property(x.star,"get_text")) isEqualToString:@"120*"]) --count;
    else x.star=nullptr;
    if (x.normal && Item(list,count-1)==x.normal && [Text(Property(x.normal,"get_text")) isEqualToString:@"120"]) --count;
    else x.normal=nullptr;
    int index=Read<int>(dropdown,256);
    if (count<2 || count>12 || index<0 || index>=count) return false;
    int entries[12]{};
    for (int i=0;i<count;++i) {
        NSString *label=Text(Property(Item(list,i),"get_text"));
        if (!label.length || label.length>3 ||
            [label rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location!=NSNotFound)
            return false;
        entries[i]=label.intValue;
    }
    if (!menu.read(entries,count,{})) return false;
    Capability rate=menu.normal120<0 ? Capability::Absent : Capability::Native;
    if (policy.rate!=rate) Log(@"native fps choices=%d selected=%d includes120=%d",count,entries[index],menu.normal120>=0);
    policy.rate=rate;
    if (!hooked || !adjust) return true;
    auto capabilities=Conditions();
    if (!menu.read(entries,count,capabilities)) return false;
    bool addNormal=menu.normal120>=count;
    if (x.star && (menu.interpolated<0 || (x.normal!=nullptr)!=addNormal) && !RemoveLast(list,x.star)) return false;
    if (x.normal && !addNormal && !RemoveLast(list,x.normal)) return false;
    if (addNormal && !x.normal) {
        x.normal=AppendOption(list,menu.sixty,"120");
        if (!x.normal) return false;
    }
    if (menu.interpolated>=0 && !x.star) {
        x.star=AppendOption(list,menu.sixty,"120*");
        if (!x.star) return false;
    }
    return Count(list)==count+int(x.normal!=nullptr)+int(x.star!=nullptr);
}

bool Inspect(void *dropdown,Row row) {
    if (row==Row::FPS) {
        FrameMenu menu;
        return Menu(dropdown,menu,false);
    }
    if (row!=Row::Spatial && row!=Row::TAA) return false;
    if (Count(Property(dropdown,"get_options"))!=2) return false;
    int index=Read<int>(dropdown,256);
    if (index<0 || index>1) return false;
    bool on=index==1;
    if (row==Row::Spatial) {
        if (!spatialKnown || on!=policy.spatialEnabled) {
            Log(@"native MetalFX selected=%d",index);
            captionDirty=true;
        }
        spatialKnown=true;
        policy.spatial=Capability::Native;
        policy.spatialEnabled=on;
    } else {
        if (!taaKnown || on!=policy.taaEnabled) {
            Log(@"native TAA selected=%d",index);
            captionDirty=true;
        }
        taaKnown=true;
        policy.taaEnabled=on;
    }
    return true;
}

void Refresh(void *dropdown,void *method) {
    auto original=Native<RefreshFn>(GameHook::RefreshFPS);
    // The settings page can call RefreshShownValue before attaching its row
    // listener. Reacquire the completed live row just before Unity draws it.
    if (!modifying && !scanning && NSThread.isMainThread && (starSelected || extraSelected) &&
        HasType(dropdown,"MonoDropdownExtention")) canvasPending=true;
    if (modifying || Identify(dropdown)!=Row::FPS) {
        original(dropdown,method);
        return;
    }
    auto caption=PreviewFrameMenu(dropdown,false);
    original(dropdown,method);
}
void SetFPS(void *dropdown,int value,void *method) {
    auto original=Native<UpdateFn>(GameHook::SelectFPS);
    if (modifying || choosing!=dropdown || Identify(dropdown)!=Row::FPS) {
        original(dropdown,value,method);
        return;
    }
    FrameMenu menu;
    if (!Menu(dropdown,menu,true)) {
        FrameMenu native;
        if (Menu(dropdown,native,false) && value>=0 && value<native.original) original(dropdown,value,method);
        return;
    }
    const int native=menu.nativeIndex(value);
    if (native<0) return;
    bool star=value==menu.interpolated, extra=value==menu.normal120 && value>=menu.original;
    Interpolate(false);
    starSelected=extraSelected=false;
    original(dropdown,native,method);
    bool accepted=Integer(Property(dropdown,"get_value"))==native;
    starSelected=accepted && star && Conditions().offerANR();
    extraSelected=accepted && extra && Conditions().add120();
    if (!starSelected) thermalPacing={};
    captionDirty=canvasPending=true;
    [NSUserDefaults.standardUserDefaults setBool:starSelected forKey:@"GPM.ANR"];
    [NSUserDefaults.standardUserDefaults setBool:extraSelected forKey:@"GPM.AddedRate"];
    Log(@"fps menu selected=%d game_index=%d accepted=%d ANR=%d extra=%d",value,native,accepted,starSelected,extraSelected);
    if (!Bool(dropdown,"get_isDestroying")) Refresh(dropdown,refreshMethod);
    dispatch_async(dispatch_get_main_queue(),^{
        if (extraSelected && Conditions().add120()) SetFrameRate(120);
        else if (FrameRate()!=0) SetFrameRate(0);
    });
}
void SelectTouch(void *dropdown,void *toggle,void *method) {
    void *old=choosing;
    choosing=dropdown;
    Native<SelectFn>(GameHook::TouchFPS)(dropdown,toggle,method);
    choosing=old;
}
void SelectPad(void *dropdown,void *method) {
    void *old=choosing;
    choosing=dropdown;
    Native<RefreshFn>(GameHook::PadFPS)(dropdown,method);
    choosing=old;
}
void Install() {
    if (checked || !Mainland73()) return;
    void *custom=FindClass("Assembly-CSharp.dll","MoleMole","MonoDropdownExtention");
    if (!custom) return;
    auto parent=GameAddress<void *(*)(void *)>(GameSymbol::ClassParent);
    void *base=parent(custom);
    while (base && strcmp(ClassName(base),"Dropdown")) base=parent(base);
    if (!base) return;
    refreshMethod=TypedMethod(base,"RefreshShownValue","Void",{});
    auto set=TypedMethod(base,"set_value","Void",{"Int32"});
    auto touch=TypedMethod(base,"OnSelectItem","Void",{"Toggle"});
    auto pad=TypedMethod(custom,"OnSelectConfirm","Void",{});
    if (!refreshMethod || !set || !touch || !pad) {
        static bool reported;
        if (!reported) Log(@"fps signature refresh=%d set=%d touch=%d controller=%d",refreshMethod!=nullptr,set!=nullptr,touch!=nullptr,pad!=nullptr);
        reported=true;
        return;
    }
    checked=true;
    hooked=MethodCode(refreshMethod)==GameAddress<void *>(GameSymbol::RefreshFPS) &&
        MethodCode(set)==GameAddress<void *>(GameSymbol::SelectFPS) &&
        MethodCode(touch)==GameAddress<void *>(GameSymbol::TouchFPS) &&
        MethodCode(pad)==GameAddress<void *>(GameSymbol::PadFPS) &&
        Bind(GameHook::RefreshFPS,Refresh) && Bind(GameHook::SelectFPS,SetFPS) &&
        Bind(GameHook::TouchFPS,SelectTouch) && Bind(GameHook::PadFPS,SelectPad);
    Log(@"fps menu callbacks=%d",hooked);
}
} // namespace

FramePreview PreviewFrameMenu(void *dropdown,bool opening) {
    if (!hooked || modifying || Identify(dropdown)!=Row::FPS) return {};
    FrameMenu menu;
    if (!Menu(dropdown,menu,true)) return {};
    auto value=reinterpret_cast<int *>(static_cast<char *>(dropdown)+256);
    int selected=menu.shownIndex(*value,starSelected,extraSelected);
    if (opening) Log(@"fps expanded selection=%d native=%d ANR=%d",selected,*value,starSelected);
    return FramePreview(value,selected);
}
bool CanOfferSpatial() { return !spatialObserved.load() && policy.spatial==Capability::Absent; }
void ObserveNativeSpatial() { spatialObserved.store(true); }
bool ANRChosen() { return starSelected; }
void ConfigureFrameMenu() {
    if (!Mainland73()) return;
    auto defaults=NSUserDefaults.standardUserDefaults;
    starSelected=[defaults boolForKey:@"GPM.ANR"];
    extraSelected=!starSelected && [defaults boolForKey:@"GPM.AddedRate"];
    [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
            captionDirty=true;
            if (NSProcessInfo.processInfo.lowPowerModeEnabled) Interpolate(false);
            InvalidateHistory();
        }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
            Interpolate(false);
            thermalPacing.interrupt();
            InvalidateHistory();
        }];
}
void ObserveGraphicsRow(void *dropdown) {
    Row row=Identify(dropdown);
    if (row==Row::FPS && hooked) {
        Refresh(dropdown,refreshMethod);
        return;
    }
    Inspect(dropdown,row);
}
bool UpdateFrameConditions(bool world,int gameFPS,uint64_t nativePresentations) {
    if (!Mainland73()) return false;
    auto p=Conditions();
    const bool eligible=hooked && starSelected && world && gameFPS==60 && p.offerANR() &&
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    bool wasPaused=thermalPacing.paused;
    const auto heat=NSProcessInfo.processInfo.thermalState;
    const bool measuringWorld=eligible && (wasPaused || InterpolationActive());
    const bool measure=thermalPacing.update(starSelected,measuringWorld,int(heat),
        CACurrentMediaTime(),nativePresentations);
    const bool run=eligible && !thermalPacing.paused;
    if (run) {
        auto camera=MainCamera();
        auto clip=[camera](const char *key) {
            auto boxed=UI::Property(camera,key);
            return HasType(boxed,"Single") ? UI::Read<float>(boxed,16) : 0.f;
        };
        CalibrateClip(clip("get_nearClipPlane"),clip("get_farClipPlane"));
    }
    Interpolate(run);
    if (wasPaused!=thermalPacing.paused)
        Log(@"ANR thermal paused=%d base=%.2f thermal=%ld selected=%d recovery=%d",thermalPacing.paused,thermalPacing.fps,(long)heat,starSelected,thermalPacing.recoverySeconds());
    static NSString *lastStatus;
    if (starSelected || lastStatus) {
        NSString *status=starSelected ? FrameMenuStatus() : nil;
        if (lastStatus!=status && ![lastStatus isEqualToString:status]) {
            lastStatus=status;
            [NSNotificationCenter.defaultCenter postNotificationName:FrameStatusChanged object:nil];
        }
    }
    return measure;
}
NSString *FrameMenuStatus() {
    FramePolicy p=Conditions();
    if (!Mainland73()) return nil;
    if (InterpolationFailed()) return @"帧生成已暂停，当前使用游戏原生渲染。";
    if (!p.highRefresh) return @"120* 需要支持 120 Hz 的屏幕。";
    if (!p.model) return @"当前设备或安装包无法运行 ANR 模型。";
    if (p.lowPower) return @"低电量模式下暂不提供 120*。";
    if (!p.scene) return @"请在游戏中开启 MetalFX 和 TAA，再进入大世界检测画面。";
    if (!p.spatialEnabled || !p.taaEnabled) return @"开启 MetalFX 和 TAA 后，游戏帧率列表会出现 120*。";
    if (!hooked) return @"当前客户端无法添加帧率选项。";
    if (!starSelected) return @"在游戏的「图像 → 帧率」中选择 120* 可开启 ANR 帧生成。";
    if (thermalPacing.paused) {
        if (NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious)
            return @"120* 已选中。设备发热，已暂停插帧。降温后将重新检测原帧率，稳定在 56 FPS 以上时自动恢复。";
        if (thermalPacing.relapses)
            return [NSString stringWithFormat:@"120* 已选中。恢复后再次掉帧，已暂停插帧。原帧率连续约 %d 秒达到 56 FPS 后重试。",thermalPacing.recoverySeconds()];
        return @"120* 已选中。原帧率偏低，已暂停插帧。原帧率连续约 8 秒达到 56 FPS 将自动恢复。";
    }
    return InterpolationActive() ? @"120* 已启用，正在生成中间帧。" : @"120* 已选中，等待兼容的大世界画面。";
}

namespace {
void SyncCaption(void *dropdown,bool beforeCanvas) {
    if (!hooked || !dropdown || choosing || Bool(dropdown,"get_isDestroying")) return;
    const bool open=Bool(dropdown,"HasDropdownList");
    FrameMenu menu;
    if (!Menu(dropdown,menu,!open)) return;
    int native=Read<int>(dropdown,256);
    int index=menu.closedIndex(native,starSelected,extraSelected,open);
    if (index<0) return;
    void *list=Property(dropdown,"get_options");
    if (index>=Count(list)) return;
    NSString *expected=Text(Property(Item(list,index),"get_text"));
    if (!expected.length) return;
    auto caption=Property(dropdown,"get_captionText");
    NSString *actual=Text(Property(caption,"get_text"));
    bool repair=actual ? ![actual isEqualToString:expected] : (captionDirty || beforeCanvas || index!=native);
    const bool report=captionDirty || repair || beforeCanvas;
    captionDirty=false;
    if (repair) {
        FramePreview preview(reinterpret_cast<int *>(static_cast<char *>(dropdown)+256),index);
        Native<RefreshFn>(GameHook::RefreshFPS)(dropdown,refreshMethod);
    }
#if defined(GPM_DEVICE_TESTS)
    if (report) {
        NSString *after=Text(Property(Property(dropdown,"get_captionText"),"get_text"));
        Log(@"fps caption native=%d shown=%d canvas=%d read=%d repaired=%d matches=%d restored=%d",
            native,index,beforeCanvas,actual!=nil,repair,[after isEqualToString:expected],Read<int>(dropdown,256)==native);
    }
#else
    (void)report;
#endif
}
void InspectVisiblePage(bool beforeCanvas) {
    if (scanning || modifying) return;
    Scoped guard(scanning);
    void *tab = FindObject("TabGraphics");
    if (!tab || !Bool(tab,"get_activeInHierarchy")) {
        captionDirty=true;
        return;
    }
    static void *componentType, *children;
    if (!componentType) componentType = ManagedTypeObject(FindClass("Assembly-CSharp.dll","MoleMole","MonoDropdownExtention"));
    if (!children) children = TypedMethod(Type(tab),"GetComponentsInChildren","Component[]",{"Type","Boolean"});
    if (!children || !componentType) return;
    bool inactive = false;
    void *args[] = {componentType,&inactive};
    void *rows = Call(children,tab,args);
    auto count = Read<uint64_t>(rows,24);
    if (count == 0 || count>128) return;
    bool fps=false, taa=false, spatial=false;
    void *frameControl=nullptr;
    for (uint64_t i=0; i<count; ++i) {
        void *dropdown = Read<void *>(rows, 32+8*i);
        Row row = Identify(dropdown);
        if (!Inspect(dropdown,row)) continue;
        if (row==Row::FPS) frameControl=dropdown;
        fps |= row == Row::FPS;
        taa |= row == Row::TAA;
        spatial |= row == Row::Spatial;
    }
    // Inspect TAA and Spatial first, even when they follow FPS in the list.
    SyncCaption(frameControl,beforeCanvas);
    if (beforeCanvas) return;
    // A partial page (for example the pre-download menu) cannot prove absence.
    static int fullPages;
    fullPages = fps && taa && !spatial && count >= 6 ? fullPages + 1 : 0;
    if (fullPages >= 3 && policy.spatial == Capability::Unknown && !spatialObserved) {
        policy.spatial = Capability::Absent;
        Log(@"complete graphics page lacks MetalFX");
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"GPM.Spatial"] && SpatialAvailable()) SetSpatial(true);
    }
}
} // namespace
void RefreshFrameCaptionBeforeCanvas() {
    if (!NSThread.isMainThread || !canvasPending || scanning || modifying || choosing) return;
    canvasPending=false;
    InspectVisiblePage(true);
}
void UpdateGraphicsOptions() {
    if (!NSThread.isMainThread) return;
    Install();
    if (spatialObserved.load()) policy.spatial = Capability::Native;
    if (policy.spatial==Capability::Native && Spatial()) SetSpatial(false);
    if (extraSelected && policy.rate==Capability::Absent && CanRequest120() && FrameRate()==0)
        dispatch_async(dispatch_get_main_queue(),^{ if (extraSelected && Conditions().add120()) SetFrameRate(120); });
    InspectVisiblePage(false);
}
} // namespace PadMode
