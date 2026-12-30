#import "MobileBindings.hpp"
#import "ANRProvider.hpp"

namespace PadMode {
// Only the typed UI and camera entry points required by the iOS build.
// Do not log player strings or system addresses.
void CheckBindings() {
    static bool done;
    if (!NSThread.isMainThread) return;
    static bool post;
    if (!post) {
        auto camera = MainCamera();
        if (IsWorldCamera(camera)) {
            if (auto layer = UI::PostProcessLayer(camera)) {
                auto callback = MethodCode(FindMethod(UI::Type(layer),"OnPreCull",0));
                if (callback) {
                    Log(@"abi OnPreCull/0=%#lx",reinterpret_cast<uintptr_t>(callback)-gameSlide);
                    post = true;
                }
            }
        }
    }
    if (done) return;
    auto custom = FindClass("Assembly-CSharp.dll", "MoleMole", "MonoDropdownExtention");
    if (!custom) return;
    auto base = GameAddress<void *(*)(void *)>(GameSymbol::ClassParent)(custom);
    if (!base) return;
    auto camera = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Camera");
    auto report = [](void *type, const char *name, int args){
        void *m = FindMethod(type,name,args);
        const auto p = reinterpret_cast<uintptr_t>(MethodCode(m));
        if (p) Log(@"abi %s/%d=%#lx", name,args,p-gameSlide);
    };
    report(custom,"Show",1);
    report(custom,"OnSelectConfirm",0);
    report(base,"RefreshShownValue",0);
    report(base,"set_value",1);
    report(base,"OnSelectItem",1);
    report(camera,"set_fieldOfView",1);
    report(camera,"get_fieldOfView",0);
    report(camera,"set_cullingMatrix_Injected",1);
    report(camera,"get_nearClipPlane",0);
    report(camera,"get_farClipPlane",0);
    report(FindClass("Assembly-CSharp.dll","","SECTR_StreamingProfile"),"Init",0);
    report(FindClass("Assembly-CSharp.dll","","SECTR_RatioConfigPlatformProfile"),
        "GetRatioConfigPathOfCurrentStreamingProfile",0);
    if (Mainland73()) {
        // Scope this diagnostic to the material panel's source button and
        // preview constructors. Never log titles or values from an item.
        auto methods=GameAddress<void *(*)(void *,void **)>(GameSymbol::ClassMethods);
        auto name=GameAddress<const char *(*)(void *)>(GameSymbol::MethodName);
        auto argc=GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
        auto param=GameAddress<void *(*)(void *,unsigned)>(GameSymbol::MethodParameter);
        auto ret=GameAddress<void *(*)(void *)>(GameSymbol::MethodResult);
        auto cls=GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
        for (const char *owner:{"OOECEKFNCEI","KHFBDBNAIDJ"}) {
            auto type=FindClass("Assembly-CSharp.dll","",owner);
            if (!type) continue;
            void *it=nullptr;
            for (int n=0;n<180;n++) {
                auto m=methods(type,&it);
                if (!m) break;
                unsigned count=argc(m);
                const bool item=owner[0]=='O';
                if (item ? (strcmp(ClassName(cls(ret(m))),"Void") || count>4) : strcmp(name(m),".ctor")) continue;
                auto types=[NSMutableArray array];
                for (unsigned i=0;i<count;i++)
                    [types addObject:[NSString stringWithUTF8String:ClassName(cls(param(m,i)))]];
                auto ptr=reinterpret_cast<uintptr_t>(MethodCode(m));
                if (ptr && RuntimeImageRange(ptr-gameSlide,4,false))
                    Log(@"source %s %s(%@)=%#lx",item?"material":"map",name(m),
                        [types componentsJoinedByString:@","],ptr-gameSlide);
            }
        }
    }
    done = true;
}
}
