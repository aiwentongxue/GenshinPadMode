#pragma once

#import <UIKit/UIKit.h>
#include <array>
#include <cstdint>

namespace PadMode {

// Addresses are from the CN 7.2.0 build 1257 profile in Paimonia and GDM.
// The packaging script pins the executable UUID, architecture and hook bytes.
inline constexpr uintptr_t InputUpdateAddress = 0x10F31C9C0;
inline constexpr uintptr_t ControllerLayoutAddress = 0x1022E8F38;
inline constexpr uintptr_t InputSlots = 0x11633FF00;

extern intptr_t gameSlide;
extern bool supportedGame;

template <typename T>
T GameAddress(uintptr_t address) {
    return reinterpret_cast<T>(address + gameSlide);
}

void Log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
bool IdentifyGame();
void *FindClass(const char *image, const char *space, const char *name);
void *FindMethod(void *type, const char *name, int arguments);
void *Call(void *method, void *object = nullptr, void **arguments = nullptr, bool *ok = nullptr);
bool HasType(void *object, const char *name);
bool HasField(void *type, unsigned offset, const char *name);
bool FindFieldOffset(void *type, const char *fieldName, const char *fieldType, unsigned &offset);
void *ManagedTypeObject(void *type);
void *FindSingleArgumentMethod(void *type, const char *name, const char *argumentType);
void *FindTypeArgumentMethod(void *type, const char *name);
struct SceneComponents {
    void *const *items = nullptr;
    uint64_t count = 0;
};
SceneComponents FindSceneComponents(void *typeObject);
bool ActiveSceneComponent(void *object);
void *MainCamera();
bool IsWorldCamera(void *camera);
UIWindow *GameWindow();
CGSize NativeOutput();
UIView *GameRenderView();

enum class InputMode : int { Touch = 0, KeyboardMouse = 2, Controller = 3 };
void InitializeInput();
void InitializeDeviceMenu();
void InitializeDesktopPointer();
#if defined(GPM_DEVICE_TESTS)
void ShowPointerLockProbe(bool testCenter);
UIWindow *GameWindowDuringPointerProbe();
#endif
void InitializeShortcutWheel();
void InitializeMapDrag();
bool ScanMapPage();
void SetMapPageActive(bool active);
bool MapPageActive();
bool ScanHousingEditor();
bool ScanPaimonMenu();
bool ScanMaterialSelection();
bool StartsMaterialSelection(float x, float y);
bool ScanMultipleInteractionOptions();
bool ScanLoadingScreen();

struct MapPointerFrame {
    uint64_t frame, focusRevision;
    bool eligible, held;
    float x, y, width, height;
};
MapPointerFrame CurrentMapPointer();
void StartInput();
const char *InputName();
bool InputReady();
InputMode CurrentInputMode();
bool InputDeviceAvailable(InputMode mode);
void SelectInputFromMenu(InputMode mode);
void RefreshTouchButton(InputMode mode);
void InspectTouchHUD();
bool GameplayHUDVisible();
bool ShortcutPointerPosition(float &x, float &y);
enum class PointerUse;
void UpdateDesktopPointer(UIView *view, PointerUse use, CGPoint position, bool positionKnown);
void TrackSystemPointer(UIView *view, CGPoint position, bool redraw);
bool HandleSettingsPointer(CGPoint point, bool pressed);
void RememberHUDPadding(InputMode mode);
void RestoreHUDPadding(InputMode mode);

void StartGraphics();
void InitializeGraphics();
inline constexpr std::array<int, 7> RenderScalePercentages{0, 50, 60, 70, 80, 90, 100};
void SetRenderScale(int percentage);
int RenderScale();
bool GraphicsReady();
void SetFrameRate(int target);
int FrameRate();
bool CanRequest120();
void SetSpatial(bool enabled);
bool Spatial();
bool SpatialAvailable();
NSString *Diagnostics();
void StartSettings();
void InitializeUIDVisibility();
void StartUIDVisibility();
bool UIDHidden();
void SetUIDHidden(bool hidden);

}  // namespace PadMode
