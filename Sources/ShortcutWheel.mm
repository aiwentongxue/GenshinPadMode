#import "Game.hpp"
#include <cmath>
#include <cstring>

namespace PadMode {
struct WheelPosition { float x, y; };
}

extern "C" {
__attribute__((visibility("hidden"))) void *gpmShortcutWheelContinuation;
void GPMOriginalShortcutWheel(void *, PadMode::WheelPosition, void *);
}

namespace PadMode {
namespace {
constexpr uintptr_t wheelInputAddress = 0x108CACE6C;
constexpr size_t wheelInputSlot = 9;
constexpr size_t wheelDialogOffset = 568;
#if defined(GPM_DEVICE_TESTS)
constexpr size_t wheelSelectionOffset = 632;
#endif
constexpr size_t wheelModeOffset = 636;
constexpr size_t wheelPositionOffset = 644;
constexpr size_t wheelCursorOffset = 248;

struct WheelRect { float x, y, width, height; };

template <typename T>
T Field(void *object, size_t offset) {
    return *reinterpret_cast<T *>(static_cast<char *>(object) + offset);
}

void *Type(void *object) { return object ? Field<void *>(object, 0) : nullptr; }

void *Property(void *object, const char *name) {
    return Call(FindMethod(Type(object), name, 0), object);
}

void *CanvasCamera(void *parent) {
    static void *canvasType, *getComponent;
    if (!canvasType) canvasType = ManagedTypeObject(FindClass("UnityEngine.UIModule.dll", "UnityEngine", "Canvas"));
    if (!getComponent)
        getComponent = FindTypeArgumentMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Component"), "GetComponent");
    if (!canvasType || !getComponent) return nullptr;
    void *arguments[] = {canvasType};
    for (unsigned depth = 0; parent && depth < 20; ++depth, parent = Property(parent, "get_parent")) {
        if (void *canvas = Call(getComponent, parent, arguments)) {
            void *renderMode = Property(canvas, "get_renderMode");
            return renderMode && Field<int>(renderMode, 16) == 0 ? nullptr : Property(canvas, "get_worldCamera");
        }
    }
    return nullptr;
}

bool PositionInWheel(void *dialog, WheelPosition screen, WheelPosition &position) {
    static void *checkedDialog;
    static bool dialogValid;
    void *dialogType = Type(dialog);
    if (dialogType != checkedDialog) {
        checkedDialog = dialogType;
        dialogValid = HasType(dialog, "MonoInLevelVirtualDialDialog") &&
            HasField(dialogType, wheelCursorOffset, "RectTransform");
    }
    if (!dialogValid) return false;
    void *parent = Property(Field<void *>(dialog, wheelCursorOffset), "get_parent");
    if (!HasType(parent, "RectTransform")) return false;
    void *box = Property(parent, "get_rect");
    if (!HasType(box, "Rect")) return false;
    const auto rect = Field<WheelRect>(box, 16);
    if (rect.width <= 1 || rect.height <= 1) return false;
    static void *screenToLocal;
    if (!screenToLocal) {
        void *utility = FindClass("UnityEngine.UIModule.dll", "UnityEngine", "RectTransformUtility");
        if (!utility) utility = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "RectTransformUtility");
        screenToLocal = FindMethod(utility, "ScreenPointToLocalPointInRectangle", 4);
    }
    static void *previousParent, *camera;
    if (parent != previousParent) {
        previousParent = parent;
        camera = CanvasCamera(parent);
    }
    WheelPosition local{};
    void *arguments[] = {parent, &screen, camera, &local};
    void *result = Call(screenToLocal, nullptr, arguments);
    if (!HasType(result, "Boolean") || !Field<bool>(result, 16)) return false;
    position = {(local.x - rect.x) * 2 / rect.width - 1, (local.y - rect.y) * 2 / rect.height - 1};
    return std::isfinite(position.x) && std::isfinite(position.y);
}

void UpdateShortcutWheel(void *context, WheelPosition delta, void *method) {
    WheelPosition screen;
    if (!context || !NSThread.isMainThread || !ShortcutPointerPosition(screen.x, screen.y)) {
        GPMOriginalShortcutWheel(context, delta, method);
        return;
    }
    static void *checkedContext;
    static bool contextValid;
    void *type = Type(context);
    if (type != checkedContext) {
        checkedContext = type;
        contextValid = HasField(type, wheelModeOffset, "HBPCBEIMOCC") &&
            HasField(type, wheelDialogOffset, "MonoInLevelVirtualDialDialog") &&
            HasField(type, wheelPositionOffset, "Vector2");
        Log(@"shortcut wheel fields verified=%d", contextValid);
    }
    WheelPosition position;
    const bool mapped = contextValid && Field<int>(context, wheelModeOffset) == 2 &&
        PositionInWheel(Field<void *>(context, wheelDialogOffset), screen, position);
    if (mapped) {
        const auto previous = Field<WheelPosition>(context, wheelPositionOffset);
        delta = {position.x - previous.x, position.y - previous.y};
    }
    GPMOriginalShortcutWheel(context, delta, method);
#if defined(GPM_DEVICE_TESTS)
    if (mapped) {
        const int selection = Field<int>(context, wheelSelectionOffset);
        static int previousSelection = -2;
        if (previousSelection != selection) {
            previousSelection = selection;
            Log(@"shortcut wheel selection=%d location=%.3f,%.3f", selection, position.x, position.y);
        }
    }
#endif
}
}

void InitializeShortcutWheel() {
    gpmShortcutWheelContinuation = GameAddress<void *>(wheelInputAddress + 16);
    GameAddress<void **>(InputSlots)[wheelInputSlot] = reinterpret_cast<void *>(UpdateShortcutWheel);
}
}
