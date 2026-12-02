#import "Game.hpp"
#include "MapTouchState.hpp"
#include <atomic>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmMapGestureContinuation;
__attribute__((visibility("hidden"))) void *gpmTouchImageContinuation;
void GPMOriginalMapGestureUpdate(void *object, void *method);
void GPMOriginalTouchImage(int index, DesktopMapTouchState::Touch *touch);
}

namespace PadMode {
namespace {
constexpr uintptr_t gestureUpdate = 0x10023D66C;
constexpr uintptr_t touchImage = 0x10FE5CFC8;
constexpr uintptr_t engineTouchCount = 0x10EFF959C;
std::atomic<bool> mapVisible;
std::atomic<bool> gestureReady;
DesktopMapTouchState drag;
thread_local const DesktopMapTouchState::Snapshot *activeTouch;

bool ValidateMapGesture() {
    void *easy = FindClass("Assembly-CSharp-firstpass.dll", "HedgehogTeam.EasyTouch", "EasyTouch");
    void *input = FindClass("UnityEngine.InputLegacyModule.dll", "UnityEngine", "Input");
    void *touch = FindClass("UnityEngine.InputLegacyModule.dll", "UnityEngine", "Touch");
    if (!input) input = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Input");
    if (!touch) touch = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Touch");
    auto matches = [](void *method, uintptr_t address) {
        return method && *static_cast<void **>(method) == GameAddress<void *>(address);
    };
    return matches(FindMethod(easy, "Update", 0), gestureUpdate) &&
        matches(FindMethod(input, "get_touchCount", 0), 0x10ECB7F9C) &&
        matches(FindMethod(input, "GetTouch", 1), 0x10ECB7FA0) &&
        HasField(touch, 16, "Int32") && HasField(touch, 20, "Vector2") &&
        HasField(touch, 36, "Vector2") && HasField(touch, 52, "TouchPhase") &&
        HasField(touch, 80, "Single");
}

int TouchCount() {
    if (activeTouch) return activeTouch->count;
    return GameAddress<int (*)()>(engineTouchCount)();
}

void TouchImage(int index, DesktopMapTouchState::Touch *touch) {
    if (activeTouch && index == 0 && touch) {
        *touch = activeTouch->touch;
        return;
    }
    GPMOriginalTouchImage(index, touch);
}

void UpdateMapGesture(void *object, void *method) {
    if (!gestureReady.load()) {
        GPMOriginalMapGestureUpdate(object, method);
        return;
    }
    const auto pointer = CurrentMapPointer();
    static uint64_t previousFocus;
    const bool uninterrupted = pointer.focusRevision == previousFocus;
    previousFocus = pointer.focusRevision;
    const bool inside = pointer.x >= 0 && pointer.y >= 0 && pointer.x < pointer.width && pointer.y < pointer.height;
    const auto &sample = drag.sample(pointer.frame, NSProcessInfo.processInfo.systemUptime,
        mapVisible.load() && pointer.eligible, uninterrupted && pointer.eligible,
        pointer.held, inside, pointer.x, pointer.y);
    const auto *previous = activeTouch;
    activeTouch = sample.count ? &sample : nullptr;
    @try {
        GPMOriginalMapGestureUpdate(object, method);
    } @finally {
        activeTouch = previous;
    }
#if defined(GPM_DEVICE_TESTS)
    static int previousPhase = -1;
    const int phase = sample.count ? sample.touch.phase : -1;
    if (phase != previousPhase) {
        previousPhase = phase;
        Log(@"map drag phase=%d position=%.1f,%.1f", phase, pointer.x, pointer.y);
    }
#endif
}
}

bool ScanMapPage() {
    static void *pageType;
    if (!pageType) pageType = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", "MonoInLevelMapPage"));
    const auto pages = FindSceneComponents(pageType);
    for (uint64_t index = 0; index < pages.count; ++index) {
        void *page = pages.items[index];
        if (!HasType(page, "MonoInLevelMapPage") || !ActiveSceneComponent(page)) continue;
        static bool checked;
        if (!checked) {
            checked = true;
            gestureReady = ValidateMapGesture();
            Log(@"map gesture binding ready=%d", gestureReady.load());
        }
        return true;
    }
    return false;
}

void SetMapPageActive(bool active) {
    if (mapVisible.exchange(active) != active) Log(@"map page visible=%d", active);
}

bool MapPageActive() { return mapVisible.load(); }

void InitializeMapDrag() {
    gpmMapGestureContinuation = GameAddress<void *>(gestureUpdate + 16);
    gpmTouchImageContinuation = GameAddress<void *>(touchImage + 16);
    void **slots = GameAddress<void **>(InputSlots);
    slots[10] = reinterpret_cast<void *>(UpdateMapGesture);
    slots[11] = reinterpret_cast<void *>(TouchImage);
    slots[12] = reinterpret_cast<void *>(TouchCount);
}
}
