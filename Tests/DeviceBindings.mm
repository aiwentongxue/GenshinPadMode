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
    auto methods=GameAddress<void *(*)(void *,void **)>(GameSymbol::ClassMethods);
    auto methodName=GameAddress<const char *(*)(void *)>(GameSymbol::MethodName);
    auto argc=GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    for (const char *name:{"QualitySettings","LODGroup","Terrain","Camera","MiHoYoGrassGlobalConfigurator"}) {
        auto cls=FindClass(!strcmp(name,"Terrain")?"UnityEngine.TerrainModule.dll":"UnityEngine.CoreModule.dll",
                           "UnityEngine",name);
        if (!cls) continue;
        void *iter=nullptr;
        for (int i=0;i<400;++i) {
            auto method=methods(cls,&iter);
            if (!method) break;
            auto fn=methodName(method);
            if (fn && (strcasestr(fn,"lod") || strcasestr(fn,"distance") || strcasestr(fn,"tree")))
                Log(@"scene API %s.%s/%u",name,fn,argc(method));
        }
    }
    done = true;
}
}
