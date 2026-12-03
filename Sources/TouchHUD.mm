#import "Game.hpp"
#include <algorithm>
#include <cmath>
#include <vector>

namespace PadMode {
namespace {

NSString *const walkRunPath = @"GrpMainPage/GrpMainBtn/GrpMainToggle/GrpRightPanel/BtnToggleMove";

void *Type(void *object) { return object ? *static_cast<void **>(object) : nullptr; }

void *Get(void *object, const char *name) {
    return Call(FindMethod(Type(object), name, 0), object);
}

int Integer(void *value) {
    return HasType(value, "Int32") ? *reinterpret_cast<int *>(static_cast<char *>(value) + 16) : 0;
}

#if defined(GPM_DEVICE_TESTS)
bool Boolean(void *value, bool fallback = false) {
    return HasType(value, "Boolean") ? *reinterpret_cast<bool *>(static_cast<char *>(value) + 16) : fallback;
}

NSString *Name(void *object) {
    auto *value = static_cast<char *>(Get(object, "get_name"));
    if (!value) return nil;
    int size = *reinterpret_cast<int *>(value + 16);
    if (size < 1 || size > 64) return nil;
    NSString *name = [NSString stringWithCharacters:reinterpret_cast<const unichar *>(value + 20) length:size];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-()[]"];
    return [name rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound ? name : nil;
}
#endif

void *HUD() {
    void *klass = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "GameObject");
    void *find = FindMethod(klass, "Find", 1);
    if (!find) return nullptr;
    const auto string = GameAddress<void *(*)(const char *)>(GameSymbol::StringNew);
    for (const char *name : {"InLevelMainPage", "InLevelMainPage(Clone)"}) {
        void *args[] = {string(name)};
        if (void *page = Call(find, nullptr, args)) return Get(page, "get_transform");
    }
    return nullptr;
}

void *Child(void *node, NSString *path) {
    if (!node) return nullptr;
    const auto string = GameAddress<void *(*)(const char *)>(GameSymbol::StringNew);
    void *args[] = {string(path.UTF8String)};
    return Call(FindMethod(Type(node), "Find", 1), node, args);
}

bool SetCanvasVisibility(void *group, bool visible) {
    if (!HasType(group, "CanvasGroup")) return false;
    float opacity = visible ? 1 : 0;
    void *alpha[] = {&opacity};
    void *flag[] = {&visible};
    bool alphaOK, inputOK;
    Call(FindMethod(Type(group), "set_alpha", 1), group, alpha, &alphaOK);
    Call(FindMethod(Type(group), "set_blocksRaycasts", 1), group, flag, &inputOK);
    return alphaOK && inputOK;
}

#if defined(GPM_DEVICE_TESTS)
struct Point { float x, y, z; };
struct ScreenPoint { float x, y; };

void *Component(void *object, void *type) {
    if (!type) return nullptr;
    void *args[] = {type};
    return Call(FindTypeArgumentMethod(Type(object), "GetComponent"), object, args);
}

void Inspect(void *root) {
    void *rootObject = Get(Get(root, "get_root"), "get_gameObject");
    void *canvasType = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "Canvas"));
    void *canvas = Component(rootObject, canvasType);
    void *camera = Get(canvas, "get_worldCamera");
    void *rect = FindClass("UnityEngine.UIModule.dll", "UnityEngine", "RectTransformUtility");
    void *project = FindMethod(rect, "WorldToScreenPoint", 2);
    void *imageType = ManagedTypeObject(FindClass("UnityEngine.UI.dll", "UnityEngine.UI", "Image"));
    CGSize extent = NativeOutput();
    Log(@"hud projection camera=%@ size=%.0fx%.0f", Name(camera) ?: @"-", extent.width, extent.height);

    struct Pending { void *node; NSString *parent; unsigned depth; };
    std::vector<Pending> queue{{root, @"", 0}};
    unsigned visited = 0, printed = 0;
    for (size_t cursor = 0; cursor < queue.size() && visited < 3600; ++cursor) {
        const auto pending = queue[cursor];
        void *node = pending.node;
        if (!node || pending.depth > 16) continue;
        ++visited;
        NSString *name = Name(node);
        if (pending.depth && !name) continue;
        NSString *path = !pending.depth ? @"" : pending.parent.length ?
            [pending.parent stringByAppendingFormat:@"/%@", name] : name;
        void *object = Get(node, "get_gameObject");
        if (!Boolean(Get(object, "get_activeInHierarchy"))) continue;
        if (pending.depth && HasType(node, "RectTransform") && printed < 140) {
            void *position = Get(node, "get_position");
            if (HasType(position, "Vector3")) {
                Point p{};
                memcpy(&p, static_cast<char *>(position) + 16, sizeof(p));
                ScreenPoint screen{-1, -1};
                void *args[] = {camera, &p};
                void *boxed = Call(project, nullptr, args);
                if (HasType(boxed, "Vector2"))
                    memcpy(&screen, static_cast<char *>(boxed) + 16, sizeof(screen));
                NSString *word = name.lowercaseString;
                const bool named = [word containsString:@"walk"] || [word containsString:@"run"] ||
                    [word containsString:@"stroll"] || [word containsString:@"sprint"] ||
                    [word containsString:@"movemode"];
                const bool region = screen.x >= extent.width * .77 && screen.y >= 0 && screen.y <= extent.height * .25;
                const bool fallback = screen.x < 0 && p.x >= 3.5f && p.y <= -2 && p.y >= -7;
                if (named || region || fallback) {
                    NSString *sprite = Name(Get(Component(object, imageType), "get_sprite"));
                    ++printed;
                    Log(@"hud node path=%@ screen=%.1f,%.1f world=%.2f,%.2f sprite=%@",
                        path, screen.x, screen.y, p.x, p.y, sprite ?: @"-");
                }
            }
        }
        int count = std::min(120, Integer(Get(node, "get_childCount")));
        void *getChild = FindMethod(Type(node), "GetChild", 1);
        for (int index = 0; index < count && queue.size() < 3800; ++index) {
            void *args[] = {&index};
            queue.push_back({Call(getChild, node, args), path, pending.depth + 1});
        }
    }
    Log(@"hud probe visited=%u matched=%u", visited, printed);
}
#endif

}  // namespace

bool GameplayHUDVisible() { return HUD() != nullptr; }

void InspectTouchHUD() {
#if defined(GPM_DEVICE_TESTS)
    void *transform = HUD();
    if (!transform) {
        Log(@"hud probe gameplay page unavailable");
        return;
    }
    Log(@"hud probe begin");
    Inspect(transform);
#endif
}

void RefreshTouchButton(InputMode mode) {
    static int objectID, groupID;
    static bool previousHidden;
    if (mode == InputMode::Touch && !previousHidden) return;
    void *widget = Child(HUD(), walkRunPath);
    if (!HasType(widget, "RectTransform")) return;
    void *object = Get(widget, "get_gameObject");
    const int currentID = Integer(Get(object, "GetInstanceID"));
    if (!currentID) return;
    void *type = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "CanvasGroup"));
    if (!type) return;
    void *args[] = {type};
    void *group = Call(FindTypeArgumentMethod(Type(object), "GetComponent"), object, args);
    if (!group && mode != InputMode::Touch) {
        group = Call(FindTypeArgumentMethod(Type(object), "AddComponent"), object, args);
        if (!HasType(group, "CanvasGroup")) return;
        objectID = currentID;
        groupID = Integer(Get(group, "GetInstanceID"));
        previousHidden = false;
    }
    if (!groupID || currentID != objectID || Integer(Get(group, "GetInstanceID")) != groupID) return;
    const bool hide = mode != InputMode::Touch;
    if (hide != previousHidden && SetCanvasVisibility(group, !hide)) {
        previousHidden = hide;
        Log(@"walk-run button hidden=%d mode=%s", hide, InputName());
    }
}

}  // namespace PadMode
