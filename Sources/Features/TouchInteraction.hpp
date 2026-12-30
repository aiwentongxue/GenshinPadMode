#pragma once

// Touch and pad pages have no F binding. Act on the current row only.
// Never retain Unity objects across ticks or search for arbitrary buttons.
namespace TouchInteraction {
static double nextAttempt;
static unsigned reports;
static void *ChildAt(void *transform, int i) {
    void *args[]={&i};
    return Call(FindMethod(UI::Type(transform),"GetChild",1),transform,args);
}
static int Children(void *transform) {
    int count=UI::Integer(UI::Property(transform,"get_childCount"));
    return count>0 && count<=128 ? count : 0;
}
static void *PointerEvent() {
    static void *pointer,*system,*ctor,*getter;
    if (!pointer) pointer=FindClass("UnityEngine.UI.dll","UnityEngine.EventSystems","PointerEventData");
    if (!system) system=FindClass("UnityEngine.UI.dll","UnityEngine.EventSystems","EventSystem");
    if (!ctor) ctor=TypedMethod(pointer,".ctor","Void",{"EventSystem"});
    if (!getter) getter=TypedMethod(system,"get_current","EventSystem",{});
    if (!ctor || !getter) return nullptr;
    void *current=Call(getter);
    if (!current) return nullptr;
    auto event=GameAddress<void *(*)(void *)>(GameSymbol::AllocateContext)(pointer);
    void *args[]={current};
    return event && UI::Type(event)==pointer && UI::Invoke(event,ctor,args) ? event : nullptr;
}
static bool ClickNode(void *transform,bool inspect) {
    if (!UI::Visible(transform)) return false;
    static void *component;
    if (!component) component=TypeObject("UnityEngine.CoreModule.dll","UnityEngine","Component");
    void *object=UI::Property(transform,"get_gameObject");
    auto find=FindTypeArgumentMethod(UI::Type(object),"GetComponents");
    if (!component || !find) return false;
    void *args[]={component};
    auto array=Call(find,object,args);
    auto length=UI::Read<uint64_t>(array,24);
    if (!HasType(array,"Component[]") || length>40) return false;
    for (uint64_t i=0;i<length;i++) {
        auto item=UI::Read<void *>(array,32+8*i);
        auto type=UI::Type(item);
        if (!type || item==transform) continue;
        void *click=TypedMethod(type,"OnPointerClick","Void",{"PointerEventData"});
        void *press=TypedMethod(type,"Press","Void",{});
        if (inspect && diagnosticsEnabled && reports<60) {
            ++reports;
            Log(@"interaction row component=%s click=%d press=%d",ClassName(type),click!=nullptr,press!=nullptr);
        }
        if ((!click && !press) || !ActiveSceneComponent(item)) continue;
        if (FindMethod(type,"IsInteractable",0) && !UI::Bool(item,"IsInteractable")) continue;
        if (FindMethod(type,"get_interactable",0) && !UI::Bool(item,"get_interactable")) continue;
        if (click) {
            void *pointer=PointerEvent();
            void *eventArgs[]={pointer};
            if (pointer && UI::Invoke(item,click,eventArgs)) return true;
        }
        if (press && UI::Invoke(item,press)) return true;
    }
    return false;
}
static bool ClickRow(void *row,unsigned level,int &budget) {
    if (!row || !budget || !UI::Visible(row)) return false;
    --budget;
    if (ClickNode(row,true)) return true;
    if (level>=3) return false;
    int count=Children(row);
    for (int i=0;i<count && budget;++i)
        if (ClickRow(ChildAt(row,i),level+1,budget)) return true;
    return false;
}
static bool ClickFirst(void *list,const char *kind) {
    if (!UI::Visible(list)) return false;
    int count=Children(list);
    for (int i=0;i<count;++i) {
        auto row=ChildAt(list,i);
        if (!UI::Visible(row)) continue;
        int budget=16;
        bool ok=ClickRow(row,0,budget);
        if (diagnosticsEnabled && reports<80) {
            ++reports;
            Log(@"interaction kind=%s visible=%d row=%d dispatched=%d",kind,count,i,ok);
        }
        // Never move to another choice in the same tick, even on failure.
        return true;
    }
    return false;
}
static void World() {
    static void *panelType;
    static unsigned pickup,dialog;
    if (!panelType) {
        auto type=FindClass("Assembly-CSharp.dll","MoleMole","MonoInteePanel");
        if (!FindFieldOffset(type,"_pickupPanel","MonoReusableList",pickup) ||
            !FindFieldOffset(type,"_dialogPanel","MonoReusableList",dialog)) return;
        panelType=ManagedTypeObject(type);
    }
    auto panels=FindSceneComponents(panelType);
    if (diagnosticsEnabled && reports<3) {
        ++reports;
        Log(@"interaction touch mode=%d panels=%llu",static_cast<int>(CurrentInputMode()),panels.count);
    }
    for (uint64_t i=0;i<panels.count;++i) {
        auto panel=panels.items[i];
        if (!HasType(panel,"MonoInteePanel") || !ActiveSceneComponent(panel)) continue;
        for (unsigned offset:{pickup,dialog}) {
            auto list=UI::Read<void *>(panel,offset);
            if (!HasType(list,"MonoReusableList") || !ActiveSceneComponent(list)) continue;
            auto rows=UI::Property(list,"get_transform");
            if (ClickFirst(rows,offset==pickup ? "pickup" : "talk")) return;
        }
    }
}
static void Dialogue(void *talk,void *choices) {
    if (UI::Visible(choices)) {
        ClickFirst(choices,"choice");
        return;
    }
    if (ClickNode(talk,false)) return;
    for (const char *name:{"BtnNext","BtnClick","BtnTalk","BtnNextPage","GrpContent/BtnNext","BtnContinue"}) {
        if (ClickNode(UI::Child(talk,name),false)) return;
    }
    auto parent=UI::Property(talk,"get_parent");
    if ([UI::Text(UI::Property(parent,"get_name")) isEqual:@"TalkDialog"]) ClickNode(parent,false);
}
static bool Due() {
    double now=CACurrentMediaTime();
    if (now<nextAttempt) return false;
    nextAttempt=now+AutoInteractionPulse::interval;
    return true;
}
}
