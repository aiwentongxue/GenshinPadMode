#import "Game.hpp"
#include <cmath>
#include <string>

namespace PadMode {
namespace {

struct Vector { float x, y; };
struct Padding { Vector min, max; bool valid; };
struct Layer { const char *path; Padding keyboard; Padding touch; };
Layer layers[] = {
    {"Pages", {}, {}}, {"Dialogs", {}, {}}, {"Dialogs/DialogLayer(Clone)", {}, {}},
    {"SpecialDialogs", {}, {}}, {"SuspendBars", {}, {}}, {"Layer2", {}, {}}
};
__weak UIWindow *recordedWindow;
CGSize recordedSize;
UIEdgeInsets recordedInsets;
uint64_t revision;

void *Type(void *object) { return object ? *static_cast<void **>(object) : nullptr; }
void *Get(void *object, const char *name) { return Call(FindMethod(Type(object), name, 0), object); }

bool True(void *value) {
    return HasType(value, "Boolean") && *reinterpret_cast<bool *>(static_cast<char *>(value) + 16);
}

bool Named(void *object, const char16_t *name) {
    void *value = Get(object, "get_name");
    if (!HasType(value, "String")) return false;
    auto *bytes = static_cast<char *>(value);
    int length = *reinterpret_cast<int *>(bytes + 16);
    return length == (int)std::char_traits<char16_t>::length(name) &&
        !memcmp(bytes + 20, name, (size_t)length * sizeof(char16_t));
}

void *Child(void *root, const char *path) {
    const auto string = GameAddress<void *(*)(const char *)>(GameSymbol::StringNew);
    void *args[] = {string(path)};
    return Call(FindMethod(Type(root), "Find", 1), root, args);
}

bool ReadVector(void *target, const char *property, Vector &vector) {
    void *value = Get(target, property);
    if (!HasType(value, "Vector2")) return false;
    memcpy(&vector, static_cast<char *>(value) + 16, sizeof(vector));
    return std::isfinite(vector.x) && std::isfinite(vector.y) &&
        fabs(vector.x) < 4096 && fabs(vector.y) < 4096;
}

bool Same(Vector a, Vector b) { return fabs(a.x - b.x) < .02 && fabs(a.y - b.y) < .02; }

Padding Read(void *transform) {
    Vector a{}, b{};
    Padding result{};
    if (HasType(transform, "RectTransform") &&
        ReadVector(transform, "get_anchorMin", a) && ReadVector(transform, "get_anchorMax", b) &&
        Same(a, {0, 0}) && Same(b, {1, 1}) &&
        ReadVector(transform, "get_offsetMin", result.min) &&
        ReadVector(transform, "get_offsetMax", result.max)) result.valid = true;
    return result;
}

void *Root() {
    static void *element, *find;
    if (!element || !find) {
        element = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "Canvas"));
        auto *resources = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Resources");
        find = FindTypeArgumentMethod(resources, "FindObjectsOfTypeAll");
    }
    void *args[] = {element};
    auto *array = element && find ? static_cast<char *>(Call(find, nullptr, args)) : nullptr;
    if (!array) return nullptr;
    uint64_t count = *reinterpret_cast<uint64_t *>(array + 24);
    if (count > 4096) return nullptr;
    void *match = nullptr;
    auto *objects = reinterpret_cast<void **>(array + 32);
    for (uint64_t index = 0; index < count; ++index) {
        void *canvas = objects[index];
        if (!Named(canvas, u"Canvas") || !True(Get(canvas, "get_isRootCanvas")) ||
            !True(Get(canvas, "get_isActiveAndEnabled"))) continue;
        void *root = Get(canvas, "get_transform");
        if (!root || !Read(Child(root, "Pages")).valid) continue;
        if (match) return nullptr;
        match = root;
    }
    return match;
}

bool Overscan(Padding value, Padding native) {
    if (!value.valid) return false;
    if (Same(value.min, {68, 32}) && Same(value.max, {-68, -32})) return true;
    return native.valid && Same(value.min, {native.min.x + 68, native.min.y + 32}) &&
        Same(value.max, {native.max.x - 68, native.max.y - 32});
}

bool PrepareLayout(void *root) {
    UIWindow *window = GameWindow();
    const CGSize size = NativeOutput();
    const UIEdgeInsets insets = window.safeAreaInsets;
    if (!root || !window || size.width <= 0 || size.height <= 0) return false;
    if (window != recordedWindow || !CGSizeEqualToSize(size, recordedSize) ||
        !UIEdgeInsetsEqualToEdgeInsets(insets, recordedInsets)) {
        recordedWindow = window;
        recordedSize = size;
        recordedInsets = insets;
        for (auto &layer : layers) { layer.keyboard = {}; layer.touch = {}; }
    }
    return true;
}

Padding &Baseline(Layer &layer, InputMode mode) {
    return mode == InputMode::Touch ? layer.touch : layer.keyboard;
}

void RunRestore(uint64_t ticket, InputMode mode, unsigned attempt) {
    if (ticket != revision || CurrentInputMode() != mode ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    void *root = Root();
    if (PrepareLayout(root)) {
        for (auto &layer : layers) {
            void *target = Child(root, layer.path);
            Padding actual = Read(target);
            Padding wanted = Baseline(layer, mode);
            if (!Overscan(actual, wanted)) continue;
            if (!wanted.valid && (mode == InputMode::KeyboardMouse || UIEdgeInsetsEqualToEdgeInsets(recordedInsets, UIEdgeInsetsZero)))
                wanted = {{0, 0}, {0, 0}, true};
            if (!wanted.valid) continue;
            void *mins[] = {&wanted.min}, *maxs[] = {&wanted.max};
            Call(FindMethod(Type(target), "set_offsetMin", 1), target, mins);
            Call(FindMethod(Type(target), "set_offsetMax", 1), target, maxs);
            Padding check = Read(target);
            if (check.valid && Same(check.min, wanted.min) && Same(check.max, wanted.max))
                Log(@"%s HUD padding restored layer=%s from=%.0f,%.0f %.0f,%.0f to=%.0f,%.0f %.0f,%.0f",
                    mode == InputMode::Touch ? "touch" : "keyboard", layer.path,
                    actual.min.x, actual.min.y, actual.max.x, actual.max.y,
                    check.min.x, check.min.y, check.max.x, check.max.y);
        }
    }
    if (attempt < 6)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            RunRestore(ticket, mode, attempt + 1);
        });
}

}  // namespace

void RememberHUDPadding(InputMode mode) {
    if (mode == InputMode::Controller) return;
    void *root = Root();
    if (!PrepareLayout(root)) return;
    for (auto &layer : layers) {
        Padding value = Read(Child(root, layer.path));
        Padding &saved = Baseline(layer, mode);
        if (value.valid && !Overscan(value, saved)) saved = value;
    }
}

void RestoreHUDPadding(InputMode mode) {
    const uint64_t ticket = ++revision;
    if (mode != InputMode::Controller) RunRestore(ticket, mode, 0);
}

}  // namespace PadMode
