#pragma once
// Adapted from Paimonia f75e3c2, scoped to the validated iOS 1277 layout.


namespace NativeTeleport {
using NativeDomainMap::Address;
using NativeDomainMap::Class;
using NativeDomainMap::Method;

using UI::Property;
// Only the map page and the normal waypoint loading presentation are
// eligible. Login, cutscenes and unrelated timers have separate owners.
struct Profile {
    uintptr_t setup,clear,progress,fade,fadeOut,dismiss,schedule;
    uintptr_t screenFade,shortBegin,shortEnd,mapClose,curtainAlpha;
};
static constexpr Profile mainland73{
    0x106551830,0x106552270,0x106551d44,
    0x1065516dc,0x106551700,0x1065513c0,0x104236f20,
    0x108604908,0x10221bec0,0x10221bf50,0x10338a020,0x100cf57cc
};
static constexpr uint32_t pagePrefix[]={0xa9be4ff4,0xa9017bfd,0x910043fd,0xaa0003f3};
static constexpr uint32_t setupPrefix[]={0xd101c3ff,0xa9035ff8,0xa90457f6,0xa9054ff4};
static constexpr uint32_t schedulePrefix[]={0x6dbb23e9,0xa9015ff8,0xa90257f6,0xa9034ff4};
static constexpr uint32_t screenFadePrefix[]={0xd10243ff,0x6d022beb,0x6d0323e9,0xa90467fa};
using ScreenFade=void (*)(float,float,float,void *,void *,uint32_t);
static std::atomic<ScreenFade> originalScreenFade;
using View=void (*)(void *,void *);
using Schedule=void *(*)(void *,float,void *,bool,void *);
static std::atomic<View> originalSetup,originalClear;
static std::atomic<Schedule> originalSchedule;
static TeleportTransition transition;
static std::atomic<bool> enabled;
static bool ready;
static size_t canvasOffset;
static void *loaderClass,*canvasClass,*actionClass,*addGroup,*setAlpha;
static uintptr_t fadeAddress,dismissAddress;
static float originalAlpha;

static void *canvasGroupType;
static const Profile *VerifiedProfile() {
    static const auto *profile=[]() -> const Profile * {
        const auto *p = (Mainland73() ? &mainland73 : nullptr);
        if (!p) return nullptr;
        const auto matches=[](uintptr_t at,const uint32_t (&prefix)[4]) {
            return EntryMatches(at,prefix,sizeof(prefix));
        };
        return matches(p->setup,setupPrefix) &&
            matches(p->clear,pagePrefix) && matches(p->schedule,schedulePrefix) &&
            matches(p->screenFade,screenFadePrefix) && matches(p->mapClose,pagePrefix) ? p : nullptr;
    }();
    return profile;
}

// The short transition's own UpdateView can set its image back to black
// for one draw even with a zero duration. Use the game's curtain alpha
// setter after that update. Never change the root canvas or input state.
static uintptr_t shortCurtain;
static uint64_t curtainGeneration;
static double curtainDeadline;
static void *worldMapClass,*curtainClass,*curtainAlpha,*curtainCanvasClass;
static size_t curtainOffset,curtainCanvasOffset;
static uintptr_t closeAddress;

static void *CurrentCurtain() {
    auto owner=static_cast<char *>(UIOwner());
    if(!owner)return nullptr;
    auto page=*(void **)(owner+curtainOffset);
    return page && *(void **)page==curtainClass ? page : nullptr;
}

static void DrawShortCurtain(double now) {
    if(!(now<=curtainDeadline)) { shortCurtain=0; return; }
    auto page=CurrentCurtain();
    if(!page || (uintptr_t)page!=shortCurtain) { shortCurtain=0; return; }
    auto canvas=*(void **)((char *)page+curtainCanvasOffset);
    if(!canvas || *(void **)canvas!=curtainCanvasClass || !ActiveSceneComponent(canvas)) {
        shortCurtain=0;
        return;
    }
    float alpha=0;
    void *args[]={&alpha};
    Call(curtainAlpha,page,args);
}

static void BeforeCanvas() {
    if(!enabled || !NSThread.isMainThread || transition.active())return;
    static double nextSample;
    const double now=CACurrentMediaTime();
    if(shortCurtain)DrawShortCurtain(now);
    if(now<nextSample)return;
    nextSample=now+0.10;
    // Read only the existing UI stack, including touch/controller sessions.
    // The map's OnDisable is not sent when the game replaces the page.
    static void *uiClass,*peek;
    if(!peek) {
        auto owner=static_cast<char *>(UIOwner());
        if(!owner)return;
        uiClass=*(void **)owner;
        peek=TypedMethod(uiClass,"ANIFFNCPKPB","DPFJEKBHBOK",{});
        if(!peek)return;
    }
    char *statics=*GameAddress<char **>(GameSymbol::OwnerStatics);
    auto owner=statics ? *(void **)(statics+GameMembers().uiOwnerStatic) : nullptr;
    if(!owner || *(void **)owner!=uiClass)return;
    void *page=Call(peek,owner);
    if(page && *(void **)page==worldMapClass)transition.sawMap(now,(uintptr_t)page);
}

static void *Group(void *page,bool create) {
    void *canvas=*(void **)((char *)page+canvasOffset);
    if(!canvas || *(void **)canvas!=canvasClass)return nullptr;
    void *group=UI::Component(canvas,canvasGroupType);
    if(group || !create) return group;
    void *object=Property(canvas,"get_gameObject");
    void *args[]={canvasGroupType};
    return object ? Call(addGroup,object,args) : nullptr;
}

static bool Alpha(void *group,float value) {
    void *args[]={&value};
    return UI::Invoke(group,setAlpha,args);
}

static void Setup(void *page,void *method) {
    originalSetup.load()(page,method);
    if(!enabled || !NSThread.isMainThread || !page || *(void **)page!=loaderClass ||
       !transition.begin((uintptr_t)page,CACurrentMediaTime()))return;
    // Keep the loading object, its input blocker and its completion callbacks
    // alive. Only hide this canvas, never the root UI or the actual renderer.
    void *group=Group(page,true);
    void *alpha=Property(group,"get_alpha");
    if(!alpha || !std::isfinite(originalAlpha=*(float *)((char *)alpha+16)) || !Alpha(group,0.f)) {
        transition.finish((uintptr_t)page);
        Log(@"teleport_presentation unavailable=canvas");
        return;
    }
    if(diagnosticsEnabled)Log(@"teleport_presentation hidden=1");
}

static void Clear(void *page,void *method) {
    if(NSThread.isMainThread && transition.owns((uintptr_t)page)) {
        transition.finish((uintptr_t)page);
        if(void *group=Group(page,false))Alpha(group,originalAlpha);
        if(diagnosticsEnabled)Log(@"teleport_presentation restored=1");
    }
    originalClear.load()(page,method);
}

static void *ScheduleUI(void *scheduler,float seconds,void *action,bool realtime,void *method) {
    // The same scheduler also services unrelated actions. Never change a
    // delay unless the delegate target AND the callback match this view.
    if(realtime && seconds==0.5f && NSThread.isMainThread && enabled &&
       action && *(void **)action==actionClass && ((uintptr_t *)action)[2]==closeAddress) {
        void *target=((void **)action)[4];
        if(target && *(void **)target==worldMapClass &&
           transition.takeMapClose((uintptr_t)target,CACurrentMediaTime(),seconds)) {
            seconds=0.f;
            if(diagnosticsEnabled)Log(@"teleport_presentation map_close=1");
        }
    }
    if(realtime && seconds==1.f && NSThread.isMainThread && transition.active() &&
       action && *(void **)action==actionClass) {
        using Stage=TeleportTransition::Callback;
        const auto target=*((uintptr_t *)action+4);
        const auto callback=*((uintptr_t *)action+2);
        const auto stage=callback==fadeAddress ? Stage::fade :
                         callback==dismissAddress ? Stage::dismiss : Stage::other;
        const auto adjusted=transition.duration(target,stage,seconds);
        if(diagnosticsEnabled && adjusted!=seconds) Log(@"teleport_presentation wait=%d",int(stage));
        seconds=adjusted;
    }
    return originalSchedule.load()(scheduler,seconds,action,realtime,method);
}

static bool ShortDelegates(void *begin,void *end) {
    const auto *p=VerifiedProfile();
    if(!p || !begin || !end || *(void **)begin!=actionClass || *(void **)end!=actionClass ||
       ((uintptr_t *)begin)[2]!=Address(p->shortBegin) || ((uintptr_t *)end)[2]!=Address(p->shortEnd))
        return false;
    auto target=((void **)begin)[4];
    if(!target || target!=((void **)end)[4])return false;
    auto type=*(void **)target;
    const char *name=type ? ClassName(type) : nullptr;
    return name && !strcmp(name,"CCOAMBDOPPN") &&
           Method(type,"PKKAPDGJJCJ","Void",{},p->shortBegin) &&
           Method(type,"DOINHPFCONN","Void",{},p->shortEnd);
}

static void PresentFade(float fadeIn,float hold,float fadeOut,void *begin,void *end,uint32_t flags) {
    // This is a shared fade utility. Only the verified pair on the same
    // waypoint transition may shorten it. The game still runs both
    // delegates itself and owns loading, input and completion.
    // The original presenter can invoke another presentation synchronously.
    // Never make a replacement curtain transparent when control returns.
    uint64_t generation=0;
    if(NSThread.isMainThread) {
        generation=++curtainGeneration;
        shortCurtain=0;
        transition.cancelClose();
    }
    const bool shorten=NSThread.isMainThread && enabled && ShortDelegates(begin,end) &&
        transition.takeShortFade(CACurrentMediaTime(),fadeIn,hold,fadeOut,flags);
    if(shorten) {
        fadeIn=hold=fadeOut=0.f;
        if(diagnosticsEnabled)Log(@"teleport_presentation short=1");
    }
    originalScreenFade.load()(fadeIn,hold,fadeOut,begin,end,flags);
    if(shorten && generation==curtainGeneration && enabled) {
        shortCurtain=(uintptr_t)CurrentCurtain();
        curtainDeadline=CACurrentMediaTime()+0.25;
    }
}

static bool Install(bool bind=true) {
    auto reject=[](const char *name) {
        if (diagnosticsEnabled) Log(@"teleport unavailable %s",name);
        return false;
    };
    if(ready)return true;
    const auto *p=VerifiedProfile();
    if(!NSThread.isMainThread || !p || !NativeDomainMap::HasDrawable() || !(canvasGroupType = TypeObject("UnityEngine.UIModule.dll","UnityEngine","CanvasGroup")))return reject("canvas group");
    worldMapClass=Class(NativeDomainMap::MapPageName());
    loaderClass=Class("HDLDJIDEACP");
    canvasClass=FindClass("Assembly-CSharp.dll","MoleMole","MonoLoadingCanvas");
    actionClass=FindClass("mscorlib.dll","System","Action");
    auto group=FindClass("UnityEngine.UIModule.dll","UnityEngine","CanvasGroup");
    auto object=FindClass("UnityEngine.CoreModule.dll","UnityEngine","GameObject");
    canvasOffset=MemberOffset(loaderClass,"FJEAHNPBHAM","MonoLoadingCanvas");
    addGroup=FindTypeArgumentMethod(object,"AddComponent");
    setAlpha=group ? TypedMethod(group,"set_alpha","Void",{"Single"}) : nullptr;
    if (!loaderClass || !canvasClass || !actionClass || !worldMapClass) return reject("page type");
    if (canvasOffset<16 || canvasOffset>2048 || canvasOffset%sizeof(void *)) return reject("loading canvas");
    if (!addGroup || !setAlpha) return reject("group methods");
    if (!HasManagedField(actionClass,"method_ptr",16,"IntPtr") ||
        !HasManagedField(actionClass,"m_target",32,"Object")) return reject("action fields");
    if (!Method(loaderClass,"SetupView","Void",{},p->setup) ||
        !Method(loaderClass,"ClearView","Void",{},p->clear)) return reject("view lifecycle");
    if (!Method(loaderClass,"EIGGBJFBFID","Void",{"Single"},p->progress) ||
        !Method(loaderClass,"GOGCJMOPMKI","Void",{},p->fade) ||
        !Method(loaderClass,"OLDOGKMLOAO","Void",{},p->fadeOut) ||
        !Method(loaderClass,"OJEIKBNPBDJ","Void",{},p->dismiss)) return reject("fade methods");
    auto owner=static_cast<char *>(UIOwner());
    curtainClass=Class("GEIJNJMHADE");
    curtainCanvasClass=FindClass("Assembly-CSharp.dll","MoleMole","MonoCurtainCanvas");
    if(!owner || !curtainClass || !curtainCanvasClass)return reject("curtain type");
    curtainOffset=MemberOffset(*(void **)owner,"LKGGGEPDJBA","GEIJNJMHADE");
    curtainCanvasOffset=MemberOffset(curtainClass,"FJEAHNPBHAM","MonoCurtainCanvas");
    curtainAlpha=Method(curtainClass,"FMOJFFJEDKD","Void",{"Single"},p->curtainAlpha);
    if(!curtainAlpha || curtainOffset<16 || curtainOffset>4096 || curtainOffset%sizeof(void *) ||
       curtainCanvasOffset<16 || curtainCanvasOffset>2048 || curtainCanvasOffset%sizeof(void *))return reject("curtain fields");
    if (!bind) return true;
    closeAddress=Address(p->mapClose);
    fadeAddress=Address(p->fade);
    dismissAddress=Address(p->dismiss);
    ready=(originalClear.load() || BindKnown((void*)Address(p->clear),(void*)Clear,pagePrefix,originalClear)) &&
          (originalSetup.load() || BindKnown((void*)Address(p->setup),(void*)Setup,setupPrefix,originalSetup)) &&
          (originalSchedule.load() || BindKnown((void*)Address(p->schedule),(void*)ScheduleUI,schedulePrefix,originalSchedule)) &&
          (originalScreenFade.load() || BindKnown((void*)Address(p->screenFade),(void*)PresentFade,screenFadePrefix,originalScreenFade));
    return ready || reject("callbacks");
}

static bool Set(bool requested) {
    if (requested && !Install()) return false;
    ++curtainGeneration;
    shortCurtain=0;
    transition.forgetMap();
    enabled=requested;
    return true;
}
}
