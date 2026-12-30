#import "Options.hpp"
#import "Game.hpp"
#import <QuartzCore/QuartzCore.h>
#include <algorithm>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmUIDCanvasStatics;
__attribute__((visibility("hidden"))) uintptr_t gpmUIDCanvasMemberOffset;
__attribute__((visibility("hidden"))) void *gpmUIDCanvasContinuation;
void GPMOriginalUIDCanvas(void *method);
}

namespace PadMode {
namespace {

constexpr GameSymbol canvasRenderAddress = GameSymbol::UIDCanvas;
NSString *const preference = @"GPM.HideUID";
bool hidesUID;
double nextRestore;

struct UIDLabel {
    const char *name;
    const char *path;
    int hiddenInstance = 0;
};

UIDLabel labels[] = {
    {"watermark", "/BetaWatermarkCanvas(Clone)/Panel/TxtUID"},
    {"profile-label", "/Canvas/Pages/PlayerProfilePage/GrpProfile/Right/GrpPlayerCard/UID/Layout/UIDLabel"},
    {"profile-value", "/Canvas/Pages/PlayerProfilePage/GrpProfile/Right/GrpPlayerCard/UID/Layout/PlayerID"},
};

void UpdateUIDVisibility() {
    if (!NSThread.isMainThread || !InputReady()) return;
    if (!hidesUID) {
        if (std::none_of(std::begin(labels), std::end(labels), [](const UIDLabel &label) {
                return label.hiddenInstance != 0;
            })) return;
        const double now = CACurrentMediaTime();
        if (now < nextRestore) return;
        nextRestore = now + 0.2;
    }

    static void *findObject, *getComponent, *textType;
    if (!findObject || !getComponent || !textType) {
        void *gameObject = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "GameObject");
        findObject = FindSingleArgumentMethod(gameObject, "Find", "String");
        getComponent = FindTypeArgumentMethod(gameObject, "GetComponent");
        textType = ManagedTypeObject(FindClass("UnityEngine.UI.dll", "UnityEngine.UI", "Text"));
        if (!findObject || !getComponent || !textType) return;
    }
    const auto string = GameAddress<void *(*)(const char *)>(GameSymbol::StringNew);
    for (auto &label : labels) {
        if (!hidesUID && !label.hiddenInstance) continue;
        void *path[] = {string(label.path)};
        void *object = Call(findObject, nullptr, path);
        if (!object) continue;
        void *component[] = {textType};
        void *graphic = Call(getComponent, object, component);
        if (!graphic) continue;
        void *type = *static_cast<void **>(graphic);
        void *identity = Call(FindMethod(type, "GetInstanceID", 0), graphic);
        void *enabledMethod = FindMethod(type, "get_enabled", 0);
        void *value = Call(enabledMethod, graphic);
        if (!HasType(identity, "Int32") || !HasType(value, "Boolean")) continue;
        const int instance = *reinterpret_cast<const int *>(static_cast<const char *>(identity) + 16);
        if (!instance) continue;
        if (label.hiddenInstance != instance) label.hiddenInstance = 0;
        const bool enabled = *(static_cast<const char *>(value) + 16);
        if (enabled == !hidesUID) {
            if (enabled) label.hiddenInstance = 0;
            continue;
        }
        // Only restore text that the plugin disabled for this object.
        if (!hidesUID && !label.hiddenInstance) continue;
        bool show = !hidesUID;
        void *arguments[] = {&show};
        bool ok;
        Call(FindMethod(type, "set_enabled", 1), graphic, arguments, &ok);
        if (ok) {
            label.hiddenInstance = hidesUID ? instance : 0;
            Log(@"uid label=%s hidden=%d", label.name, hidesUID);
        }
    }
}

void RenderCanvas(void *method) {
    BeforeCanvas();
    UpdateUIDVisibility();
    GPMOriginalUIDCanvas(method);
}

}  // namespace

void InitializeUIDVisibility() {
    gpmUIDCanvasStatics = GameAddress<void *>(GameSymbol::OwnerStatics);
    gpmUIDCanvasMemberOffset = GameMembers().uidCanvas;
    gpmUIDCanvasContinuation = GameAddress<void *>(canvasRenderAddress, GameHookSize);
    GameHookSlot(GameHook::UIDCanvas) = reinterpret_cast<void *>(RenderCanvas);
}

void StartUIDVisibility() {
    hidesUID = [NSUserDefaults.standardUserDefaults boolForKey:preference];
    Log(@"uid preference loaded hidden=%d", hidesUID);
}

bool UIDHidden() { return hidesUID; }

void SetUIDHidden(bool hidden) {
    hidesUID = hidden;
    [NSUserDefaults.standardUserDefaults setBool:hidden forKey:preference];
    nextRestore = 0;
    BeforeCanvas();
    UpdateUIDVisibility();
}

}  // namespace PadMode
