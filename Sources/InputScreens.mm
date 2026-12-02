#import "Game.hpp"

namespace PadMode {
namespace {

void *ReadProperty(void *object, const char *name) {
    return object ? Call(FindMethod(*static_cast<void **>(object), name, 0), object) : nullptr;
}

unsigned VisibleRows(void *list) {
    if (!HasType(list, "MonoReusableList") || !ActiveSceneComponent(list)) return 0;
    void *transform = ReadProperty(list, "get_transform");
    void *countValue = ReadProperty(transform, "get_childCount");
    if (!HasType(countValue, "Int32")) return 0;
    const int count = *reinterpret_cast<const int *>(static_cast<const char *>(countValue) + 16);
    if (count < 1 || count > 128) return 0;
    void *getChild = FindMethod(*static_cast<void **>(transform), "GetChild", 1);
    if (!getChild) return 0;
    unsigned visible = 0;
    for (int index = 0; index < count && visible < 2; ++index) {
        void *arguments[] = {&index};
        void *child = Call(getChild, transform, arguments);
        void *object = ReadProperty(child, "get_gameObject");
        void *active = ReadProperty(object, "get_activeInHierarchy");
        if (HasType(active, "Boolean") && *(static_cast<const char *>(active) + 16)) ++visible;
    }
    return visible;
}

bool VisibleCanvas(void *transform, void *getComponent, void *canvasType, void *groupType) {
    bool hasCanvas = false;
    float alpha = 1;
    void *canvasArguments[] = {canvasType};
    void *groupArguments[] = {groupType};
    for (unsigned depth = 0; transform && depth < 12; ++depth) {
        if (void *canvas = Call(getComponent, transform, canvasArguments)) {
            if (!ActiveSceneComponent(canvas)) return false;
            hasCanvas = true;
        }
        if (void *group = Call(getComponent, transform, groupArguments)) {
            void *value = ReadProperty(group, "get_alpha");
            if (HasType(value, "Single"))
                alpha *= *reinterpret_cast<const float *>(static_cast<const char *>(value) + 16);
        }
        if (alpha <= 0.02f) return false;
        transform = ReadProperty(transform, "get_parent");
    }
    return hasCanvas;
}

}  // namespace

bool ScanMultipleInteractionOptions() {
    static void *panelType;
    static unsigned pickupOffset, dialogOffset;
    if (!panelType) {
        void *panelClass = FindClass("Assembly-CSharp.dll", "MoleMole", "MonoInteePanel");
        if (!FindFieldOffset(panelClass, "_pickupPanel", "MonoReusableList", pickupOffset) ||
            !FindFieldOffset(panelClass, "_dialogPanel", "MonoReusableList", dialogOffset)) return false;
        panelType = ManagedTypeObject(panelClass);
        if (panelType) Log(@"interaction wheel bound to native option lists");
    }
    const auto panels = FindSceneComponents(panelType);
    for (uint64_t index = 0; index < panels.count; ++index) {
        void *panel = panels.items[index];
        if (!HasType(panel, "MonoInteePanel") || !ActiveSceneComponent(panel)) continue;
        auto *bytes = static_cast<char *>(panel);
        const auto pickup = VisibleRows(*reinterpret_cast<void **>(bytes + pickupOffset));
        if (pickup >= 2 || pickup + VisibleRows(*reinterpret_cast<void **>(bytes + dialogOffset)) >= 2) return true;
    }
    return false;
}

bool ScanLoadingScreen() {
    static void *loadingType, *canvasType, *groupType, *getComponent;
    if (!loadingType)
        loadingType = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", "MonoLoadingCanvas"));
    const auto screens = FindSceneComponents(loadingType);
    if (!screens.count) return false;
    if (!canvasType)
        canvasType = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "Canvas"));
    if (!groupType)
        groupType = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "CanvasGroup"));
    if (!getComponent)
        getComponent = FindTypeArgumentMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Component"),
                                              "GetComponent");
    if (!canvasType || !groupType || !getComponent) return false;
    for (uint64_t index = 0; index < screens.count; ++index) {
        void *screen = screens.items[index];
        if (HasType(screen, "MonoLoadingCanvas") && ActiveSceneComponent(screen) &&
            VisibleCanvas(ReadProperty(screen, "get_transform"), getComponent, canvasType, groupType)) return true;
    }
    return false;
}

}  // namespace PadMode
