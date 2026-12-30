#pragma once

#import <UIKit/UIKit.h>
#include "GameLayouts.hpp"
#include <array>
#include <cstdint>

namespace PadMode {

extern intptr_t gameSlide;
extern bool supportedGame;
extern const GameLayout *gameLayout;

template <typename T>
T GameAddress(GameSymbol symbol, size_t offset = 0) {
    return reinterpret_cast<T>(gameLayout->addresses[static_cast<size_t>(symbol)] + gameSlide + offset);
}

inline const ManagedLayout &GameMembers() { return gameLayout->managed; }
struct ManagedNames {
    const char *inputOwner, *uiOwner, *inputMode, *uiLayout, *gameInput, *layoutSwitch;
    const char *settings, *graphics, *applyCamera;
};

inline bool Mainland73() { return gameLayout && GameMembers().revision == 73; }

inline const ManagedNames &GameNames() {
    static constexpr ManagedNames v72{
        "MHCNPJOGAGH", "BOMCNPDGJOP", "HBPCBEIMOCC", "KIJKMLMBKCB", "JGAPEPKBJJP", "IGKCDAAKAOI",
        "ABOBEFKCDJB", "CNIOMGKAIJM", "OJIFNBMGEAE"};
    static constexpr ManagedNames v73{
        "OGFHCKBNINB", "IPMOMCBHCEE", "EHDECPHLIDJ", "OKOKFOPLPLP", "IAIBEHLKPBO", "JFDGFANEIDO",
        "JFPGPCKCLNB", "ODLENDHPHLL", "ENKIJKGJAAC"};
    return Mainland73() ? v73 : v72;
}

inline void *&GameHookSlot(GameHook hook) {
    return GameAddress<void **>(GameSymbol::InputSlots)[static_cast<size_t>(hook)];
}

inline void *MethodCode(void *method) {
    return method ? static_cast<void **>(method)[GameMembers().methodCodeWord] : nullptr;
}

#if defined(GPM_DEVICE_TESTS)
void Log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
#else
inline void Log(NSString *, ...) NS_FORMAT_FUNCTION(1, 2);
inline void Log(NSString *, ...) {}
#endif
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
void InitializeMobileBindings();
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
bool CanOfferSpatial();
void ObserveNativeSpatial();
void UpdateGraphicsOptions();
void ObserveGraphicsRow(void *dropdown);
NSString *Diagnostics();
void PresentMobileSettings(UIViewController *root);
void StartSettings();
void InitializeUIDVisibility();
void StartUIDVisibility();
bool UIDHidden();
void SetUIDHidden(bool hidden);

}  // namespace PadMode
