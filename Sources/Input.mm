#import "Options.hpp"
#import "ControllerGlyphs.hpp"
#import "Game.hpp"
#import "InputState.hpp"
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <mutex>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmInputContinuation;
__attribute__((visibility("hidden"))) void *gpmControllerContinuation;
void GPMOriginalInputUpdate(char *);
bool GPMOriginalControllerLayout(int, void *);
}

namespace PadMode {
namespace {

std::mutex stateLock;
InputState state;
std::atomic<InputMode> liveMode{InputMode::Touch};
std::atomic<unsigned> availableDevices;
bool inputReady;
bool hasWorld;
bool hasGameplayHUD;
bool gameCursorVisible;
bool housingEditorVisible;
bool paimonMenuVisible;
bool materialSelectionVisible;
bool loadingScreenVisible;
double nextLoadingScan;
double watchLoadingUntil;
bool enteredWorld;
std::atomic<bool> foreground;
ShortcutState quickKeys;
std::atomic<bool> textInput;
bool requestLock;
double nextPointerRetry;
PointerUse pointerUse = PointerUse::System;
double lastMousePress = -100;
double escapeMenuUntil;
uint64_t directTouchTicket;
bool settingsPointerPress;
enum class MouseSource : unsigned { GameController = 1, UIKit = 2 };
std::array<unsigned, 3> mouseSources;
bool needsZero;
bool deliverDesktopInput;
uint64_t inputFocusRevision;
int touchLayout = -1;
unsigned controllerButtons;
std::atomic<unsigned> nativeFrames;
bool activePatch;
UIHoverGestureRecognizer *hover;
CADisplayLink *pointerDisplayLink;
__weak UIViewController *pointerHost;
void (*originalEvents)(UIApplication *, SEL, UIEvent *);
BOOL (*originalPointerLock)(UIViewController *, SEL);
UIViewController *(*originalPointerLockChild)(UIViewController *, SEL);
void *getWidth, *getHeight, *getCursorLock, *getCursorVisible;
int unityWidth, unityHeight;
double nextRefresh;
uint64_t selectionTicket;

template <typename T>
T Field(void *object, size_t offset) {
    return *reinterpret_cast<T *>(static_cast<char *>(object) + offset);
}

int ReadInt(void *method, int fallback = 0) {
    void *value = Call(method);
    return value ? Field<int>(value, 16) : fallback;
}

void *Property(void *object, const char *getter) {
    return object ? Call(FindMethod(Field<void *>(object, 0), getter, 0), object) : nullptr;
}

struct Owners {
    char *input = nullptr;
    char *ui = nullptr;
};

struct MouseModule {
    void *module = nullptr;
    void *hybrid = nullptr;
    bool allowTouch = false;
    bool forceActive = false;
    bool virtualCursor = false;
} mouseModule;

Owners ResolveOwners() {
    const auto &members = GameMembers();
    char *statics = *GameAddress<char **>(GameSymbol::OwnerStatics);
    if (!statics) return {};
    char *owner = Field<char *>(statics, members.inputOwnerStatic);
    char *ui = Field<char *>(statics, members.uiOwnerStatic);
    if (!HasType(owner, GameNames().inputOwner) || !HasType(ui, GameNames().uiOwner)) return {};
    static void *verifiedOwner;
    static void *verifiedUI;
    void *ownerType = Field<void *>(owner, 0);
    void *uiType = Field<void *>(ui, 0);
    if (verifiedOwner != ownerType || verifiedUI != uiType) {
        if (!HasField(ownerType, members.hybrid, "MihoyoHybridInput") ||
            !HasField(ownerType, members.module, "MihoyoStandaloneInputModule") ||
            !HasField(ownerType, members.inputMode, GameNames().inputMode) ||
            !HasField(uiType, members.uiLayout, GameNames().uiLayout)) return {};
        verifiedOwner = ownerType;
        verifiedUI = uiType;
    }
    return {owner, ui};
}

bool ReadBool(void *object, const char *getter, bool &value) {
    void *result = Property(object, getter);
    if (!HasType(result, "Boolean")) return false;
    value = Field<bool>(result, 16);
    return true;
}

bool WriteBool(void *object, const char *setter, bool value) {
    if (!object) return false;
    void *arguments[] = {&value};
    bool ok = false;
    Call(FindMethod(Field<void *>(object, 0), setter, 1), object, arguments, &ok);
    return ok;
}

bool EnableDevice(void *device, const char *type) {
    bool enabled = false;
    if (!HasType(device, type) || !ReadBool(device, "get_enabled", enabled)) return false;
    return enabled || (WriteBool(device, "set_enabled", true) && ReadBool(device, "get_enabled", enabled) && enabled);
}

void RestoreDesktopDevices(Owners owner) {
    const auto &members = GameMembers();
    if (!HasField(Field<void *>(owner.input, 0), members.gameInput, GameNames().gameInput)) return;
    void *input = Field<void *>(owner.input, members.gameInput);
    if (!HasType(input, GameNames().gameInput) ||
        !HasField(Field<void *>(input, 0), members.player, "Player")) return;
    void *player = Field<void *>(input, members.player);
    if (!HasType(player, "Player") ||
        !HasField(Field<void *>(player, 0), members.controllerHelper, "ControllerHelper")) return;
    void *controllers = Field<void *>(player, members.controllerHelper);
    if (!HasType(controllers, "ControllerHelper")) return;
    bool hasKeyboard = true, hasMouse = true;
    if (ReadBool(controllers, "get_hasKeyboard", hasKeyboard) && !hasKeyboard)
        WriteBool(controllers, "set_hasKeyboard", true);
    if (ReadBool(controllers, "get_hasMouse", hasMouse) && !hasMouse)
        WriteBool(controllers, "set_hasMouse", true);
    const bool keyboard = EnableDevice(Property(controllers, "get_Keyboard"), "Keyboard");
    const bool mouse = EnableDevice(Property(controllers, "get_Mouse"), "Mouse");
    const bool module = EnableDevice(Field<void *>(owner.input, members.module), "MihoyoStandaloneInputModule");
    static int previous = -1;
    int ready = keyboard | (mouse << 1) | (module << 2);
    if (ready != previous) {
        previous = ready;
        Log(@"desktop input devices keyboard=%d mouse=%d module=%d", keyboard, mouse, module);
    }
}

void ConfigureMouseModule(Owners owner, bool desktop) {
    const auto &members = GameMembers();
    void *module = Field<void *>(owner.input, members.module);
    void *hybrid = Field<void *>(owner.input, members.hybrid);
    if (mouseModule.module && (module != mouseModule.module || hybrid != mouseModule.hybrid))
        mouseModule = {};
    if (!HasType(module, "MihoyoStandaloneInputModule") || !HasType(hybrid, "MihoyoHybridInput")) return;
    if (!desktop) {
        if (!mouseModule.module) return;
        WriteBool(module, "set_allowTouchInput", mouseModule.allowTouch);
        WriteBool(module, "set_forceModuleActive", mouseModule.forceActive);
        WriteBool(hybrid, "set_useVirtualCursor", mouseModule.virtualCursor);
        mouseModule = {};
        return;
    }
    if (!mouseModule.module) {
        MouseModule previous{module, hybrid};
        if (!ReadBool(module, "get_allowTouchInput", previous.allowTouch) ||
            !ReadBool(module, "get_forceModuleActive", previous.forceActive) ||
            !ReadBool(hybrid, "get_useVirtualCursor", previous.virtualCursor)) return;
        mouseModule = previous;
    }
    bool touch = false, force = true, virtualCursor = false;
    const bool ok = ReadBool(module, "get_allowTouchInput", touch) &&
        ReadBool(module, "get_forceModuleActive", force) && ReadBool(hybrid, "get_useVirtualCursor", virtualCursor) &&
        (!touch || WriteBool(module, "set_allowTouchInput", false)) &&
        (force || WriteBool(module, "set_forceModuleActive", true)) &&
        (!virtualCursor || WriteBool(hybrid, "set_useVirtualCursor", false));
    if (!ok)
        ConfigureMouseModule(owner, false);
}

bool DesktopInput(UIWindow *window) {
    return foreground && enteredWorld && !textInput && liveMode == InputMode::KeyboardMouse &&
        window.isKeyWindow && !window.rootViewController.presentedViewController;
}

bool DesktopInput() { return DesktopInput(GameWindow()); }

void ClearInput() {
    const bool deliver = DesktopInput();
    escapeMenuUntil = 0;
    std::lock_guard guard(stateLock);
    state.cancel();
    ++inputFocusRevision;
    needsZero = true;
    deliverDesktopInput = deliver;
}

void SynchronizeDelivery() {
    const bool deliver = DesktopInput();
    std::lock_guard guard(stateLock);
    if (deliver == deliverDesktopInput) return;
    state.cancel();
    ++inputFocusRevision;
    needsZero = true;
    deliverDesktopInput = deliver;
}

bool HasDesktopMouse() { return (availableDevices.load() & 2) != 0; }

CGPoint PointerPoint(UIView *view, bool *known = nullptr) {
    const CGRect bounds = view.bounds;
    std::lock_guard guard(stateLock);
    if (known) *known = state.hasPosition;
    return CGPointMake(CGRectGetMinX(bounds) + state.x * CGRectGetWidth(bounds),
                       CGRectGetMinY(bounds) + (1 - state.y) * CGRectGetHeight(bounds));
}

void DrawDesktopPointer() {
    if (pointerDisplayLink && !pointerDisplayLink.paused) pointerDisplayLink.paused = YES;
    UIView *view = pointerHost.viewIfLoaded;
    bool known;
    const CGPoint point = PointerPoint(view, &known);
    UpdateDesktopPointer(view, pointerUse, point, known);
}

void SchedulePointerRedraw() {
    if (pointerDisplayLink.paused) pointerDisplayLink.paused = NO;
    else if (!pointerDisplayLink) DrawDesktopPointer();
}

void RefreshPointerLockIfNeeded() {
    if (!requestLock) return;
    const double now = CACurrentMediaTime();
    if (now < nextPointerRetry) return;
    UIViewController *controller = pointerHost;
    UIWindow *window = controller.viewIfLoaded.window;
    UIWindowScene *scene = window.windowScene;
    if (!window.isKeyWindow || scene.activationState != UISceneActivationStateForegroundActive ||
        !scene.pointerLockState || scene.pointerLockState.locked) return;
    nextPointerRetry = now + 1;
    [controller setNeedsUpdateOfPrefersPointerLocked];
}

void UpdatePointerRequest() {
    UIView *view = pointerHost.viewIfLoaded;
    UIPointerLockState *lock = view.window.windowScene.pointerLockState;
    const bool phone = view.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
    PointerUse next = PointerUse::System;
    const bool usesGamePointer = pointerHost && DesktopInput() && HasDesktopMouse();
    bool changed;
    {
        std::lock_guard guard(stateLock);
        if (usesGamePointer) {
            const bool openingPaimon = CACurrentMediaTime() < escapeMenuUntil;
            const bool nativeMenu = openingPaimon || paimonMenuVisible || housingEditorVisible || materialSelectionVisible;
            const bool cameraActive = !nativeMenu && !MapPageActive() &&
                hasWorld && (hasGameplayHUD || !gameCursorVisible);
            const bool optionHeld = state.delivered[307] || state.delivered[308];
            const bool systemPosition = !phone || state.systemPointerPosition.has_value();
            next = loadingScreenVisible ? PointerUse::Camera :
                GamePointerUse(pointerUse, cameraActive, nativeMenu, optionHeld, state.delivered[9], systemPosition);
        }
        changed = next != pointerUse;
        state.setPointerUse(pointerUse, next);
        pointerUse = next;
    }
    const bool acceptsAbsolute = AcceptsAbsolutePointer(next, lock.locked);
    if (hover.enabled != acceptsAbsolute) hover.enabled = acceptsAbsolute;
    DrawDesktopPointer();
    const bool requested = lock && WantsPointerLock(next);
    if (requestLock != requested) {
        requestLock = requested;
        nextPointerRetry = 0;
        [pointerHost setNeedsUpdateOfPrefersPointerLocked];
        Log(@"pointer lock requested=%d actual=%d", requested, lock.locked);
    }
    if (changed) {
        constexpr const char *names[] = {"system", "camera", "menu", "option", "shortcut", "native-menu"};
        bool known;
        const CGPoint point = PointerPoint(view, &known);
        Log(@"pointer use=%s visible=%d known=%d position=%.1f,%.1f lock=%d",
            names[static_cast<unsigned>(next)], ShowsGamePointer(next) && known, known, point.x, point.y, lock.locked);
        if (next == PointerUse::System && liveMode == InputMode::KeyboardMouse) {
            UIWindow *window = GameWindow();
            Log(@"pointer system foreground=%d text_input=%d key_window=%d native_panel=%d mouse=%d",
                foreground.load(), textInput.load(), window.isKeyWindow, window.rootViewController.presentedViewController != nil,
                HasDesktopMouse());
        }
    }
}

BOOL PrefersGameplayPointerLock(UIViewController *controller, SEL selector) {
    if (controller == pointerHost && liveMode == InputMode::KeyboardMouse) {
#if defined(GPM_DEVICE_TESTS)
        static int lastPreference = -1;
        if (lastPreference != requestLock) {
            lastPreference = requestLock;
            Log(@"UIKit read game pointer preference=%d", requestLock);
        }
#endif
        return requestLock;
    }
    return originalPointerLock ? originalPointerLock(controller, selector) : NO;
}

UIViewController *PointerLockChild(UIViewController *controller, SEL selector) {
    if (controller == pointerHost && requestLock) return nil;
    return originalPointerLockChild ? originalPointerLockChild(controller, selector) : nil;
}

int LayoutForMode(InputMode mode) {
    if (mode == InputMode::Touch) return touchLayout >= 0 ? touchLayout : 0;
    return mode == InputMode::KeyboardMouse ? 1 : 2;
}

bool GameSelectedMode(Owners owner, InputMode mode) {
    return owner.input && Field<int>(owner.input, GameMembers().inputMode) == static_cast<int>(mode) &&
        Field<int>(owner.ui, GameMembers().uiLayout) == LayoutForMode(mode);
}

void FinishInputMode(Owners owner, InputMode mode) {
    liveMode = mode;
    ++selectionTicket;
    ClearInput();
    ConfigureMouseModule(owner, mode == InputMode::KeyboardMouse);
    if (mode == InputMode::KeyboardMouse) {
        hasGameplayHUD = hasWorld && GameplayHUDVisible();
        RestoreDesktopDevices(owner);
    }
    UpdatePointerRequest();
    RefreshTouchButton(mode);
    RestoreHUDPadding(mode);
    Log(@"input mode=%s layout=%d", InputName(), LayoutForMode(mode));
}

bool SetInputMode(InputMode mode) {
    UIWindow *window = GameWindow();
    if (!inputReady || !foreground || !enteredWorld || textInput || !window.isKeyWindow ||
        window.rootViewController.presentedViewController) return false;
    if (mode == liveMode) return true;
    Owners owner = ResolveOwners();
    if (!owner.input) return false;
    void *entry = FindMethod(Field<void *>(owner.input, 0), GameNames().layoutSwitch, 2);
    if (MethodCode(entry) != GameAddress<void *>(GameSymbol::SwitchInputLayout)) return false;
    int selected = static_cast<int>(mode);
    int layout = LayoutForMode(mode);
    if (layout < 0 || layout > 3) return false;
    RememberHUDPadding(liveMode);
    if (liveMode == InputMode::KeyboardMouse) {
        ConfigureMouseModule(owner, false);
    }
    void *args[] = {&layout, &selected};
    bool ok;
    void *result = Call(entry, owner.input, args, &ok);
    if (!ok || !result || !Field<bool>(result, 16) || !GameSelectedMode(owner, mode)) {
        if (liveMode == InputMode::KeyboardMouse) ConfigureMouseModule(owner, true);
        return false;
    }
    FinishInputMode(owner, mode);
    return true;
}

void KeyboardButton(int key, bool down);
void MouseButton(int key, bool down, MouseSource source);

bool RecentMousePress(double now) {
    if (now - lastMousePress < 0.045) return true;
    for (GCMouse *mouse in GCMouse.mice) {
        GCMouseInput *input = mouse.mouseInput;
        if (input.leftButton.pressed || input.rightButton.pressed || input.middleButton.pressed) return true;
    }
    return false;
}

void RecognizeFingerTouch() {
    if (liveMode != InputMode::KeyboardMouse || !HasDesktopMouse()) {
        SetInputMode(InputMode::Touch);
        return;
    }
    // UIKit can report a mouse click as a direct contact before the mouse
    // button callback runs. Let that callback claim this short event window.
    const double began = CACurrentMediaTime();
    const uint64_t candidate = ++directTouchTicket;
    const uint64_t selection = selectionTicket;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (candidate == directTouchTicket && selection == selectionTicket &&
            lastMousePress < began - 0.045) SetInputMode(InputMode::Touch);
    });
}

bool SimulatedMouseContact(UITouch *touch, UIWindow *window) {
    if (touch.type != UITouchTypeDirect || !HasDesktopMouse()) return false;
    const CGSize bounds = window.screen.bounds.size;
    const CGFloat edge = std::max(bounds.width, bounds.height);
    // The iPad's simulated primary click uses a fixed 5%-of-screen radius.
    // UIKit supplies ordinary mouse events and physical buttons separately.
    return edge > 0 && touch.majorRadiusTolerance == 0 && std::abs(touch.majorRadius - edge * 0.05) < 0.15;
}

void RecordAbsolutePointer(UIView *view, CGPoint point, bool locked, bool redraw = true) {
    CGRect bounds = view.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    {
        std::lock_guard guard(stateLock);
        if (!state.recordAbsolutePointer(pointerUse, locked,
                (point.x - CGRectGetMinX(bounds)) / bounds.size.width,
                1 - (point.y - CGRectGetMinY(bounds)) / bounds.size.height)) return;
    }
    if (redraw) SchedulePointerRedraw();
#if defined(GPM_DEVICE_TESTS)
    static unsigned samples;
    if (samples++ < 8) Log(@"qa pointer position use=menu system=%.1f,%.1f", point.x, point.y);
#endif
}

const char *NativeMouseGestureTarget() {
    if (ScanHousingEditor()) return "housing";
    float x, y;
    {
        std::lock_guard guard(stateLock);
        if (!state.hasPosition || unityWidth <= 0 || unityHeight <= 0) return nullptr;
        x = state.x * unityWidth;
        y = state.y * unityHeight;
    }
    return StartsMaterialSelection(x, y) ? "materials" : nullptr;
}

// UIPresses and GCKeyboard can describe the same switch. Ownership is
// resolved here, before either path can change the current device layout.
bool QuickKey(int key, bool down, unsigned source, bool modified) {
    auto action = ActionForKey(key);
    if (!Mainland73() || action==QuickAction::None) return false;
    bool allowed = foreground && !textInput && enteredWorld && !modified &&
        !GameWindow().rootViewController.presentedViewController;
    if (allowed && source==2) {
        std::lock_guard guard(stateLock);
        for (int modifier=303; modifier<=310; ++modifier)
            if (state.physical[modifier]) allowed=false;
    }
    if (quickKeys.update(action,down,source,CACurrentMediaTime(),allowed)) {
        const bool result=RunQuickAction(action);
        if (result || !modified) ShowActionResult(action,result);
        Log(@"quick key=%d mode=%d handled=%d",key,static_cast<int>(liveMode.load()),result);
    }
    return allowed;
}

bool HandleKeyboardEvent(UIPressesEvent *event) {
    static bool ownsEscape;
    bool handledEscape = false, handledQuick = false, otherPresses = false;
    for (UIPress *press in event.allPresses) {
        if (press.phase == UIPressPhaseStationary) continue;
        UIKey *uiKey = press.key;
        const int key = uiKey ? UnityKey(static_cast<int>(uiKey.keyCode)) : 0;
        const bool began = press.phase == UIPressPhaseBegan;
        const bool ended = press.phase == UIPressPhaseEnded || press.phase == UIPressPhaseCancelled;
        if (Mainland73() && ActionForKey(key)!=QuickAction::None) {
            constexpr UIKeyModifierFlags flags = UIKeyModifierCommand | UIKeyModifierControl |
                UIKeyModifierShift | UIKeyModifierAlternate;
            if ((began || ended) && QuickKey(key,began,1,(uiKey.modifierFlags & flags)!=0)) handledQuick=true;
            else otherPresses=true;
            continue;
        }
        if (foreground && !textInput && (began || ended)) KeyboardButton(key, began);
        if (key != 27) {
            otherPresses = true;
            continue;
        }
        if (began) {
            constexpr UIKeyModifierFlags modifiers = UIKeyModifierCommand | UIKeyModifierControl |
                UIKeyModifierShift | UIKeyModifierAlternate;
            ownsEscape = DesktopInput() && HasDesktopMouse() && (uiKey.modifierFlags & modifiers) == 0;
        }
        if (ownsEscape) handledEscape = true;
        else otherPresses = true;
        if (ended) ownsEscape = false;
    }
    const bool consumed = (handledEscape || handledQuick) && !otherPresses;
    if (consumed && handledEscape) Log(@"game escape UIKit event consumed");
    return consumed;
}

void SendEvent(UIApplication *application, SEL selector, UIEvent *event) {
    if ([event isKindOfClass:UIPressesEvent.class] && HandleKeyboardEvent((UIPressesEvent *)event)) return;
    if (foreground && !textInput && event.type == UIEventTypeTouches) {
        static NSMapTable<UITouch *, NSNumber *> *mouseTouches = [NSMapTable weakToStrongObjectsMapTable];
        static NSHashTable<UITouch *> *nativeMouseTouches = [NSHashTable weakObjectsHashTable];
        UIWindow *window = GameWindow();
        const bool readyMouse = HasDesktopMouse();
        bool pointer = false, nativeTouch = false;
        for (UITouch *touch in event.allTouches) {
            if (touch.window != window) { nativeTouch = true; continue; }
            UIView *view = touch.view;
            while (view && ![view.accessibilityIdentifier hasPrefix:@"GPM."]) view = view.superview;
            const bool began = touch.phase == UITouchPhaseBegan;
            const bool ended = touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled;
            NSNumber *button = [mouseTouches objectForKey:touch];
            const bool simulated = began && SimulatedMouseContact(touch, window);
            const bool pointerContact = touch.type == UITouchTypeIndirectPointer || button != nil || simulated ||
                (touch.type != UITouchTypePencil && event.buttonMask != 0);
            const bool mouse = pointerContact || (touch.type != UITouchTypePencil && readyMouse && began &&
                RecentMousePress(CACurrentMediaTime()));
#if defined(GPM_DEVICE_TESTS)
            if (began && enteredWorld) {
                static unsigned observations;
                if (++observations <= 240)
                    Log(@"contact type=%ld buttons=%lu radius=%.3f tolerance=%.3f force=%.3f mouse=%d simulated=%d plugin=%d lock=%d",
                        (long)touch.type, (unsigned long)event.buttonMask, touch.majorRadius, touch.majorRadiusTolerance,
                        touch.force, mouse, simulated, view != nil, window.windowScene.pointerLockState.locked);
            }
#endif
            const bool locked = window.windowScene.pointerLockState.locked;
            if (pointerContact && DesktopInput() && AcceptsAbsolutePointer(pointerUse, locked) &&
                (began || touch.phase == UITouchPhaseMoved || ended)) {
                UIView *host = pointerHost.view;
                const CGPoint point = [touch locationInView:host];
                RecordAbsolutePointer(host, point, locked);
                const bool primary = simulated || (event.buttonMask & UIEventButtonMaskPrimary) != 0;
                if (began && primary && !view && UsesSystemPointerPosition(pointerUse) && !MapPageActive() &&
                    CGRectContainsPoint(host.bounds, point)) {
                    if (const char *target = NativeMouseGestureTarget()) {
                        [nativeMouseTouches addObject:touch];
                        Log(@"native mouse gesture started target=%s", target);
                    }
                }
            }
            // The owner of Began also receives moves and the terminal phase.
            if ([nativeMouseTouches containsObject:touch]) {
                if (ended) [nativeMouseTouches removeObject:touch];
                nativeTouch = true;
                continue;
            }
            if (ended && button) {
                MouseButton(button.intValue, false, MouseSource::UIKit);
                [mouseTouches removeObjectForKey:touch];
            }
            const bool useNativePosition = !locked && pointerUse != PointerUse::Option && pointerUse != PointerUse::Menu;
            if (view && (!mouse || useNativePosition)) { nativeTouch = true; continue; }
            if (mouse && readyMouse && enteredWorld && !window.rootViewController.presentedViewController) {
                pointer = true;
                if (began && SetInputMode(InputMode::KeyboardMouse)) {
                    const UIEventButtonMask mask = event.buttonMask;
                    const int key = (mask & UIEventButtonMaskPrimary) ? 323 :
                        (mask & UIEventButtonMaskSecondary) ? 324 :
                        (mask & UIEventButtonMaskForButtonNumber(3)) ? 325 : 323;
                    [mouseTouches setObject:@(key) forKey:touch];
                    MouseButton(key, true, MouseSource::UIKit);
                }
                continue;
            }
            nativeTouch = true;
            if (began && touch.type == UITouchTypePencil) SetInputMode(InputMode::Touch);
            if (began && touch.type == UITouchTypeDirect) RecognizeFingerTouch();
        }
        // GameController already queues the physical mouse button for Unity.
        // Avoid also delivering the same click through the mobile touch path.
        if (pointer && !nativeTouch && DesktopInput() && readyMouse) return;
    }
    originalEvents(application, selector, event);
}

void KeyboardButton(int key, bool down) {
    if (!key) return;
    if (down) SetInputMode(InputMode::KeyboardMouse);
    SynchronizeDelivery();
    bool delivered;
    {
        std::lock_guard guard(stateLock);
        delivered = state.update(key, down, deliverDesktopInput);
        if (key == 'f' && down && delivered) state.interactionWheel.clear();
    }
    if (key == 27 && delivered) {
        nextRefresh = 0;
        if (down && (pointerUse == PointerUse::Camera || pointerUse == PointerUse::Option)) {
            escapeMenuUntil = CACurrentMediaTime() + 0.5;
            UpdatePointerRequest();
        }
    }
    if (delivered && (key == 307 || key == 308)) nextRefresh = 0;
    if (key == 9 || key == 307 || key == 308) UpdatePointerRequest();
}

void MouseMotion(float dx, float dy) {
    if (!std::isfinite(dx) || !std::isfinite(dy) || hypot(dx, dy) < 0.1) return;
    if (loadingScreenVisible) return;
    if ((liveMode != InputMode::KeyboardMouse || pointerUse == PointerUse::System) &&
        !SetInputMode(InputMode::KeyboardMouse)) return;
    UIView *view = pointerHost.viewIfLoaded;
    if (pointerUse == PointerUse::System || !DesktopInput(view.window)) return;
    RefreshPointerLockIfNeeded();
    if (!UsesRelativePointerPosition(pointerUse) && !SendsRelativeMotion(pointerUse)) return;
    const CGSize size = view.bounds.size;
    bool moved = false;
    {
        std::lock_guard guard(stateLock);
        if (size.width > 0 && size.height > 0)
            moved = state.movePointer(pointerUse, dx / size.width, dy / size.height);
        if (SendsRelativeMotion(pointerUse)) {
            state.dx = std::clamp(state.dx + dx, -4096.0f, 4096.0f);
            state.dy = std::clamp(state.dy + dy, -4096.0f, 4096.0f);
        }
    }
    if (moved) SchedulePointerRedraw();
#if defined(GPM_DEVICE_TESTS)
    if (pointerUse == PointerUse::Camera) {
        const bool locked = view.window.windowScene.pointerLockState.locked;
        static bool sampled[2]{};
        if (!sampled[locked]) {
            sampled[locked] = true;
            const CGPoint point = PointerPoint(view);
            Log(@"qa pointer motion use=camera lock=%d delta=%.1f,%.1f position=%.1f,%.1f",
                locked, dx, dy, point.x, point.y);
        }
    }
#endif
}

void MouseButton(int key, bool down, MouseSource source) {
    const unsigned flag = static_cast<unsigned>(source);
    unsigned &sources = mouseSources[key - 323];
    const bool previous = sources != 0;
    if (down) {
        sources |= flag;
        lastMousePress = CACurrentMediaTime();
    } else {
        sources &= ~flag;
    }
    down = sources != 0;
    if (down == previous) return;
    if (key == 323 && !down && settingsPointerPress) {
        settingsPointerPress = false;
        HandleSettingsPointer(PointerPoint(pointerHost.view), false);
        return;
    }
    if (key == 323 && down && DesktopInput() && ShowsGamePointer(pointerUse)) {
        bool known;
        const CGPoint point = PointerPoint(pointerHost.view, &known);
        if (known && HandleSettingsPointer(point, true)) {
            settingsPointerPress = true;
            return;
        }
    }
    KeyboardButton(key, down);
    if (key == 323 && down) RefreshPointerLockIfNeeded();
}

void AttachKeyboard(GCKeyboard *keyboard) {
    if (!keyboard) return;
    keyboard.handlerQueue = dispatch_get_main_queue();
    keyboard.keyboardInput.keyChangedHandler =
        ^(GCKeyboardInput *, GCControllerButtonInput *, GCKeyCode key, BOOL down) {
            const int code=UnityKey(static_cast<int>(key));
            if (Mainland73() && ActionForKey(code)!=QuickAction::None) {
                QuickKey(code,down,2,false);
                return;
            }
            KeyboardButton(code, down);
        };
    Log(@"keyboard connected");
}

void MouseScroll(float x, float y) {
    if (loadingScreenVisible || !std::isfinite(x) || !std::isfinite(y) || (x == 0 && y == 0)) return;
    if (!SetInputMode(InputMode::KeyboardMouse)) return;
    const double now = CACurrentMediaTime();
    const bool worldWheel = hasWorld && (pointerUse == PointerUse::Camera || pointerUse == PointerUse::Option);
    static double nextCheck;
    static bool options;
    if (!worldWheel || now >= nextCheck) {
        options = worldWheel && ScanMultipleInteractionOptions();
        nextCheck = worldWheel ? now + 0.05 : 0;
    }
    const bool selects = worldWheel && options;
    if (worldWheel) {
        static unsigned samples[2]{};
        if (samples[selects]++ < 8) Log(@"interaction wheel input options=%d raw=%.3f,%.3f", selects, x, y);
    }
    if (selects) {
        std::lock_guard guard(stateLock);
        state.wheelX = state.wheelY = 0;
        state.interactionWheel.push(y != 0 ? y : x, now);
        return;
    }
    const bool map = MapPageActive();
    const auto [horizontal, vertical] = GameWheelAxes(x, y, pointerUse, map);
    if (hasWorld && pointerUse == PointerUse::Menu && !map && y == 0) {
        bool queued;
        {
            std::lock_guard guard(stateLock);
            state.wheelX = state.wheelY = 0;
            queued = state.interactionWheel.pushMenuStep(vertical, now);
        }
        static unsigned samples;
        if (samples++ < 24) Log(@"game menu wheel raw=%.3f queued=%d time=%.3f", vertical, queued, now);
        return;
    }
    std::lock_guard guard(stateLock);
    state.interactionWheel.clear();
    state.wheelX = std::clamp(state.wheelX + horizontal, -10.0f, 10.0f);
    state.wheelY = std::clamp(state.wheelY + vertical, -10.0f, 10.0f);
}

void AttachMouse(GCMouse *mouse) {
    if (!mouse) return;
    mouse.handlerQueue = dispatch_get_main_queue();
    GCMouseInput *input = mouse.mouseInput;
    input.mouseMovedHandler = ^(GCMouseInput *, float x, float y) { MouseMotion(x, y); };
    input.scroll.valueChangedHandler = ^(GCControllerDirectionPad *, float x, float y) { MouseScroll(x, y); };
    NSArray *buttons = @[input.leftButton ?: NSNull.null, input.rightButton ?: NSNull.null,
                         input.middleButton ?: NSNull.null];
    [buttons enumerateObjectsUsingBlock:^(id button, NSUInteger index, BOOL *) {
        if (button == NSNull.null) return;
        [button setPressedChangedHandler:^(GCControllerButtonInput *, float, BOOL down) {
            MouseButton(323 + static_cast<int>(index), down, MouseSource::GameController);
        }];
    }];
    Log(@"mouse connected");
}

void RefreshDevices() {
    ObserveController(nil);
    const bool keyboard = GCKeyboard.coalescedKeyboard != nil;
    const bool mouse = GCMouse.mice.count > 0;
    bool controller = false;
    for (GCController *device in GCController.controllers)
        controller |= device.extendedGamepad != nil;
    unsigned state = static_cast<unsigned>(keyboard) | (static_cast<unsigned>(mouse) << 1) |
        (static_cast<unsigned>(controller) << 2);
    if (availableDevices.exchange(state) != state)
        Log(@"input devices keyboard=%d mouse=%d controller=%d", keyboard, mouse, controller);
}

unsigned ControllerActivity(GCController *controller) {
    GCExtendedGamepad *pad = controller.extendedGamepad;
    if (!pad) return 0;
    const bool inputs[] = {pad.buttonA.pressed, pad.buttonB.pressed, pad.buttonX.pressed,
        pad.buttonY.pressed, pad.leftShoulder.pressed, pad.rightShoulder.pressed,
        pad.leftTrigger.value > 0.26f, pad.rightTrigger.value > 0.26f,
        pad.dpad.up.pressed, pad.dpad.down.pressed, pad.dpad.left.pressed, pad.dpad.right.pressed,
        pad.buttonMenu.pressed, pad.buttonOptions.pressed,
        pad.leftThumbstickButton.pressed, pad.rightThumbstickButton.pressed,
        hypot(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value) > 0.27,
        hypot(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value) > 0.27};
    unsigned bits = 0;
    for (size_t i = 0; i < std::size(inputs); ++i) if (inputs[i]) bits |= 1u << i;
    return bits;
}

void NativeInputUpdate(char *manager) {
    if (nativeFrames++ == 0) Log(@"native input update main_thread=%d", NSThread.isMainThread);
    const auto setKey = GameAddress<void (*)(void *, int, bool)>(GameSymbol::SetKey);
    std::vector<std::pair<int, bool>> edges;
    bool desktop, zero, position, fHeld, spaceHeld;
    int width, height;
    int interactionStep = 0;
    float x, y, dx, dy, sx, sy;
    {
        std::lock_guard guard(stateLock);
        desktop = deliverDesktopInput;
        edges = state.takeFrameEdges(desktop);
        fHeld = state.physical['f'];
        spaceHeld = state.physical[32];
        zero = std::exchange(needsZero, false);
        position = desktop && state.hasPosition;
        width = unityWidth;
        height = unityHeight;
        x = state.x; y = state.y;
        dx = std::exchange(state.dx, 0);
        dy = std::exchange(state.dy, 0);
        sx = std::exchange(state.wheelX, 0);
        sy = std::exchange(state.wheelY, 0);
        if (desktop && state.interactionWheel.pending()) {
            interactionStep = state.interactionWheel.take(CACurrentMediaTime());
            sy = static_cast<float>(interactionStep);
        }
    }
    for (auto [key, down] : edges) setKey(manager, key, down);
    if (desktop || zero) {
        *reinterpret_cast<float *>(manager + 0xC0) = desktop ? dx : 0;
        *reinterpret_cast<float *>(manager + 0xC4) = desktop ? dy : 0;
        *reinterpret_cast<float *>(manager + 0xC8) = desktop ? sx : 0;
        *reinterpret_cast<float *>(manager + 0xCC) = desktop ? sy : 0;
    }
    auto setPosition = [&] {
        if (!position || width <= 0 || height <= 0) return;
        *reinterpret_cast<float *>(manager + 0xD0) = x * width;
        *reinterpret_cast<float *>(manager + 0xD4) = y * height;
    };
    setPosition();
    DialogueInput(manager, foreground && !textInput, fHeld, spaceHeld);
    GPMOriginalInputUpdate(manager);
    setPosition();
    if (interactionStep) {
        static std::atomic<unsigned> samples;
        if (samples++ < 16) Log(@"interaction wheel delivered step=%d", interactionStep);
    }
#if defined(GPM_DEVICE_TESTS)
    static const bool trace = [NSProcessInfo.processInfo.environment[@"GPM_DEVICE_CHECKS"] isEqualToString:@"1"];
    if (trace && desktop) {
        const auto *held = Field<const uint32_t *>(manager, 0x68);
        unsigned active = 0;
        if (held) for (int key : {97, 100, 115, 119}) active = (active << 1) | ((held[key / 32] >> (key % 32)) & 1);
        static unsigned previous = 0, motionFrames = 0, wheelFrames = 0, buttonEvents = 0;
        if (active != previous) {
            Log(@"desktop movement unity_held=%u", active);
            previous = active;
        }
        if ((dx || dy) && ++motionFrames <= 10)
            Log(@"desktop mouse motion delivered delta=%.2f,%.2f pointer=%.3f,%.3f", dx, dy, x, y);
        if ((sx || sy) && ++wheelFrames <= 6) Log(@"desktop mouse wheel delivered delta=%.2f,%.2f", sx, sy);
        for (const auto &[key, down] : edges)
            if (key >= 323 && ++buttonEvents <= 16) Log(@"desktop mouse button delivered pressed=%d", down);
    }
#endif
}

bool DesktopControllerLayout(int layout, void *method) {
    // The game's desktop controller family uses layout 2. Keep the native
    // controller reader and bindings, while omitting its mobile canvas variant.
    if (layout == 2 && activePatch) return false;
    return GPMOriginalControllerLayout(layout, method);
}

bool MousePresent() {
    if (liveMode == InputMode::KeyboardMouse && (availableDevices.load() & 2) != 0) return true;
    return GameAddress<bool (*)()>(GameSymbol::HasMouse)();
}

void DeviceRemoved(NSNotification *event) {
    if ([event.name isEqualToString:GCKeyboardDidDisconnectNotification]) {
        quickKeys = {};
        StopDialogue();
    }
    RefreshDevices();
    {
        std::lock_guard guard(stateLock);
        if ([event.name isEqualToString:GCKeyboardDidDisconnectNotification])
            state.forget(1, 323);
        else if ([event.name isEqualToString:GCMouseDidDisconnectNotification] && !GCMouse.mice.count) {
            state.forget(323, InputState::KeyCount);
            mouseSources = {};
        } else
            state.cancel();
        ++inputFocusRevision;
        needsZero = true;
    }
    if ((liveMode == InputMode::Controller && !GCController.controllers.count) ||
        (liveMode == InputMode::KeyboardMouse && !GCKeyboard.coalescedKeyboard && !GCMouse.mice.count))
        SetInputMode(InputMode::Touch);
    UpdatePointerRequest();
}

}  // namespace

void TrackSystemPointer(UIView *view, CGPoint position, bool redraw) {
    UIView *host = pointerHost.viewIfLoaded;
    UIWindow *window = host.window;
    if (!DesktopInput(window) || view.window != window) return;
    const bool locked = window.windowScene.pointerLockState.locked;
    RecordAbsolutePointer(host, [host convertPoint:position fromView:view], locked, redraw);
}

}  // namespace PadMode

@interface GPMPointerObserver : NSObject
- (void)moved:(UIHoverGestureRecognizer *)gesture;
- (void)drawPointer:(CADisplayLink *)link;
@end

@implementation GPMPointerObserver
- (void)moved:(UIHoverGestureRecognizer *)gesture {
    using namespace PadMode;
    if (gesture.state != UIGestureRecognizerStateBegan &&
        gesture.state != UIGestureRecognizerStateChanged) return;
    TrackSystemPointer(gesture.view, [gesture locationInView:gesture.view], true);
}
- (void)drawPointer:(CADisplayLink *)link {
    link.paused = YES;
    PadMode::DrawDesktopPointer();
}
@end

namespace PadMode {
namespace {

void InstallPointerLockPreferences(Class host) {
    if (!host) return;
    SEL selector = @selector(prefersPointerLocked);
    Method method = class_getInstanceMethod(host, selector);
    if (method && method_getImplementation(method) != (IMP)PrefersGameplayPointerLock) {
        originalPointerLock = reinterpret_cast<decltype(originalPointerLock)>(method_getImplementation(method));
        class_replaceMethod(host, selector, (IMP)PrefersGameplayPointerLock, method_getTypeEncoding(method));
    }
    selector = @selector(childViewControllerForPointerLock);
    method = class_getInstanceMethod(host, selector);
    if (method && method_getImplementation(method) != (IMP)PointerLockChild) {
        originalPointerLockChild = reinterpret_cast<decltype(originalPointerLockChild)>(method_getImplementation(method));
        class_replaceMethod(host, selector, (IMP)PointerLockChild, method_getTypeEncoding(method));
    }
}

void AttachPointer(UIViewController *controller) {
    if (!controller || controller == pointerHost) return;
    [hover.view removeGestureRecognizer:hover];
    pointerHost = controller;
    static GPMPointerObserver *observer = [GPMPointerObserver new];
    hover = [[UIHoverGestureRecognizer alloc] initWithTarget:observer action:@selector(moved:)];
    hover.cancelsTouchesInView = NO;
    hover.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
    hover.enabled = NO;
    [controller.view addGestureRecognizer:hover];
    Class host = object_getClass(controller);
    InstallPointerLockPreferences(host);
    UIWindow *window = controller.view.window ?: GameWindow();
    UIWindowScene *scene = window.windowScene;
    const CGSize windowSize = window.frame.size, screenSize = window.screen.bounds.size;
    Log(@"pointer host=%@ key=%d scene=%ld support=%d window=%.0fx%.0f screen=%.0fx%.0f",
        NSStringFromClass(host), window.isKeyWindow, (long)scene.activationState, scene.pointerLockState != nil,
        windowSize.width, windowSize.height, screenSize.width, screenSize.height);
    [controller setNeedsUpdateOfPrefersPointerLocked];
}

void RefreshInput() {
    if (!foreground || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    const double now = CACurrentMediaTime();
    if (enteredWorld && liveMode == InputMode::KeyboardMouse) {
        if (pointerUse == PointerUse::Menu || pointerUse == PointerUse::NativeMenu) watchLoadingUntil = now + 2.0;
        if ((loadingScreenVisible || !hasWorld || now < watchLoadingUntil) && now >= nextLoadingScan) {
            nextLoadingScan = now + 0.1;
            const bool visible = ScanLoadingScreen();
            if (visible != loadingScreenVisible) {
                loadingScreenVisible = visible;
                nextRefresh = 0;
                if (visible) {
                    std::lock_guard guard(stateLock);
                    state.dx = state.dy = state.wheelX = state.wheelY = 0;
                    state.interactionWheel.clear();
                }
                Log(@"game pointer loading=%d", visible);
                if (visible) UpdatePointerRequest();
            }
        }
        if (loadingScreenVisible) return;
    } else {
        loadingScreenVisible = false;
    }
    Owners owner = ResolveOwners();
    if (!owner.input) {
        if (enteredWorld) {
            enteredWorld = false;
            liveMode = InputMode::Touch;
            ClearInput();
            UpdatePointerRequest();
        }
        return;
    }
    int actual = Field<int>(owner.input, GameMembers().inputMode);
    if (actual == 0 && touchLayout < 0) touchLayout = Field<int>(owner.ui, GameMembers().uiLayout);
    if (now >= nextRefresh) {
        nextRefresh = now + 0.35;
        RefreshDevices();
        RefreshControllerGlyphs(owner.input);
        if (!getWidth) {
            void *screen = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Screen");
            getWidth = FindMethod(screen, "get_width", 0);
            getHeight = FindMethod(screen, "get_height", 0);
            void *cursor = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Cursor");
            getCursorLock = FindMethod(cursor, "get_lockState", 0);
            getCursorVisible = FindMethod(cursor, "get_visible", 0);
        }
        int width = ReadInt(getWidth), height = ReadInt(getHeight);
        {
            std::lock_guard guard(stateLock);
            unityWidth = width;
            unityHeight = height;
        }
        bool world = IsWorldCamera(MainCamera());
        hasGameplayHUD = world && liveMode == InputMode::KeyboardMouse && GameplayHUDVisible();
        const bool desktop = DesktopInput();
        SetMapPageActive(desktop && !hasGameplayHUD && ScanMapPage());
        void *visible = Call(getCursorVisible);
        gameCursorVisible = HasType(visible, "Boolean") && Field<bool>(visible, 16) && ReadInt(getCursorLock) != 1;
        const bool housing = desktop && (gameCursorVisible || !hasGameplayHUD) && ScanHousingEditor();
        if (housing != housingEditorVisible) Log(@"housing editor visible=%d", housing);
        housingEditorVisible = housing;
        const bool materials = desktop && !housing && (gameCursorVisible || !hasGameplayHUD) && ScanMaterialSelection();
        if (materials != materialSelectionVisible) Log(@"material selection visible=%d", materials);
        materialSelectionVisible = materials;
        const bool mayShowPaimon = gameCursorVisible || !hasGameplayHUD || now < escapeMenuUntil || paimonMenuVisible;
        const bool paimon = desktop && mayShowPaimon && ScanPaimonMenu();
        if (paimon != paimonMenuVisible) Log(@"paimon menu visible=%d", paimon);
        paimonMenuVisible = paimon;
        if (paimonMenuVisible || (gameCursorVisible && !hasGameplayHUD) || !world) escapeMenuUntil = 0;
        if (world != hasWorld) {
            hasWorld = world;
            if (world && !enteredWorld) {
                enteredWorld = true;
                ClearInput();
                if (actual == static_cast<int>(liveMode.load())) RememberHUDPadding(liveMode);
            }
            Log(@"gameplay camera=%d", world);
            if (world) RestoreHUDPadding(liveMode);
        }
        AttachPointer(GameWindow().rootViewController);
        if (liveMode == InputMode::KeyboardMouse) {
            ConfigureMouseModule(owner, true);
            RestoreDesktopDevices(owner);
        }
        if (enteredWorld) RefreshTouchButton(liveMode.load());
    }
    if (!inputReady && nativeFrames) {
        const auto initial = static_cast<InputMode>(actual);
        const bool known = initial == InputMode::Touch || initial == InputMode::KeyboardMouse ||
            initial == InputMode::Controller;
        if (known && GameSelectedMode(owner, initial)) {
            inputReady = true;
            if (initial != liveMode) FinishInputMode(owner, initial);
            Log(@"input ready native_touch_layout=%d initial=%s", LayoutForMode(InputMode::Touch), InputName());
        }
    }
    if (!enteredWorld || textInput) return;
    SynchronizeDelivery();
    unsigned buttons = 0;
    for (GCController *controller in GCController.controllers) {
        unsigned activity=ControllerActivity(controller);
        if (activity & ~controllerButtons) ObserveController(controller);
        buttons |= activity;
    }
    if ((buttons & ~controllerButtons) != 0) SetInputMode(InputMode::Controller);
    controllerButtons = buttons;
    UpdatePointerRequest();
}

}  // namespace

const char *InputName() {
    switch (liveMode) {
        case InputMode::Touch: return "touch";
        case InputMode::KeyboardMouse: return "keyboard_mouse";
        case InputMode::Controller: return "controller";
    }
}

bool InputReady() { return inputReady; }
InputMode CurrentInputMode() { return liveMode.load(); }

bool ShortcutPointerPosition(float &x, float &y) {
    std::lock_guard guard(stateLock);
    if (pointerUse != PointerUse::Shortcut || !state.hasPosition || unityWidth <= 0 || unityHeight <= 0) return false;
    x = state.x * unityWidth;
    y = state.y * unityHeight;
    return true;
}

MapPointerFrame CurrentMapPointer() {
    std::lock_guard guard(stateLock);
    return {nativeFrames.load(), inputFocusRevision, deliverDesktopInput && state.hasPosition,
        state.committed[323], state.x * unityWidth, state.y * unityHeight,
        static_cast<float>(unityWidth), static_cast<float>(unityHeight)};
}

bool InputDeviceAvailable(InputMode mode) {
    const unsigned mask = availableDevices.load();
    return mode == InputMode::Touch ||
        (mode == InputMode::KeyboardMouse && (mask & 3) != 0) ||
        (mode == InputMode::Controller && (mask & 4) != 0);
}

static void TryMenuSelection(InputMode selection, uint64_t ticket, unsigned attempt) {
    if (ticket != selectionTicket || !InputDeviceAvailable(selection)) return;
    Owners owner = ResolveOwners();
    if (GameSelectedMode(owner, selection)) {
        FinishInputMode(owner, selection);
        Log(@"input menu applied=1 mode=%s layout=%d", InputName(), LayoutForMode(selection));
        return;
    }
    if (attempt == 8) {
        const int actual = owner.input ? Field<int>(owner.input, GameMembers().inputMode) : -1;
        const int layout = owner.ui ? Field<int>(owner.ui, GameMembers().uiLayout) : -1;
        Log(@"input menu applied=0 requested=%d actual=%d layout=%d", static_cast<int>(selection), actual, layout);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        TryMenuSelection(selection, ticket, attempt + 1);
    });
}

void SelectInputFromMenu(InputMode mode) {
    dispatch_async(dispatch_get_main_queue(), ^{
        RefreshDevices();
        if (InputDeviceAvailable(mode)) {
            TryMenuSelection(mode, ++selectionTicket, 0);
            return;
        }
        UIViewController *root = GameWindow().rootViewController;
        if (!root || root.presentedViewController) return;
        NSString *name = mode == InputMode::Controller ? @"手柄" : @"键盘或鼠标";
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"连接控制设备"
            message:[NSString stringWithFormat:@"请先在设备上连接%@。", name] preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:alert animated:YES completion:nil];
    });
}

void InitializeInput() {
    gpmInputContinuation = GameAddress<void *>(GameSymbol::InputUpdate, GameHookSize);
    gpmControllerContinuation = GameAddress<void *>(GameSymbol::ControllerLayout, GameHookSize);
    GameHookSlot(GameHook::InputUpdate) = reinterpret_cast<void *>(NativeInputUpdate);
    GameHookSlot(GameHook::ControllerLayout) = reinterpret_cast<void *>(DesktopControllerLayout);
    GameHookSlot(GameHook::MousePresentCall) = reinterpret_cast<void *>(MousePresent);
    activePatch = true;
    InstallPointerLockPreferences(objc_getClass("UnityDefaultViewController"));
}

void StartInput() {
    UIApplication *app = UIApplication.sharedApplication;
    pointerDisplayLink = [CADisplayLink displayLinkWithTarget:[GPMPointerObserver new] selector:@selector(drawPointer:)];
    pointerDisplayLink.paused = YES;
    [pointerDisplayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    foreground = app.applicationState == UIApplicationStateActive;
    Class cls = object_getClass(app);
    Method method = class_getInstanceMethod(cls, @selector(sendEvent:));
    if (method) {
        originalEvents = reinterpret_cast<decltype(originalEvents)>(method_getImplementation(method));
        class_replaceMethod(cls, @selector(sendEvent:), (IMP)SendEvent, method_getTypeEncoding(method));
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;
    [center addObserverForName:GCKeyboardDidConnectNotification object:nil queue:main usingBlock:^(NSNotification *n) {
        AttachKeyboard(n.object);
        RefreshDevices();
    }];
    [center addObserverForName:GCMouseDidConnectNotification object:nil queue:main usingBlock:^(NSNotification *n) {
        AttachMouse(n.object);
        RefreshDevices();
    }];
    [center addObserverForName:GCControllerDidConnectNotification object:nil queue:main usingBlock:^(NSNotification *) {
        RefreshDevices();
    }];
    for (NSNotificationName event in @[GCKeyboardDidDisconnectNotification, GCMouseDidDisconnectNotification,
                                       GCControllerDidDisconnectNotification])
        [center addObserverForName:event object:nil queue:main usingBlock:^(NSNotification *n) { DeviceRemoved(n); }];
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:main usingBlock:^(NSNotification *) {
        foreground = false;
        quickKeys = {};
        StopDialogue();
        ClearInput();
        for (int key = 323; key <= 325; ++key) MouseButton(key, false, MouseSource::UIKit);
        UpdatePointerRequest();
    }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:main usingBlock:^(NSNotification *) {
        foreground = true;
        SynchronizeDelivery();
        UpdatePointerRequest();
        for (GCController *controller in GCController.controllers) controllerButtons |= ControllerActivity(controller);
    }];
    [center addObserverForName:UIKeyboardWillShowNotification object:nil queue:main usingBlock:^(NSNotification *) {
        textInput = true;
        quickKeys = {};
        StopDialogue();
        ClearInput();
        UpdatePointerRequest();
    }];
    [center addObserverForName:UIKeyboardDidHideNotification object:nil queue:main usingBlock:^(NSNotification *) {
        textInput = false;
        SynchronizeDelivery();
    }];
    [center addObserverForName:UIPointerLockStateDidChangeNotification object:nil queue:main usingBlock:^(NSNotification *) {
        const BOOL locked = GameWindow().windowScene.pointerLockState.locked;
        if (locked) {
            std::lock_guard guard(stateLock);
            state.systemPointerPosition.reset();
        } else {
            nextPointerRetry = 0;
        }
        Log(@"pointer lock changed=%d", locked);
        UpdatePointerRequest();
        if (!locked && requestLock) dispatch_async(dispatch_get_main_queue(), ^{ RefreshPointerLockIfNeeded(); });
    }];
    AttachKeyboard(GCKeyboard.coalescedKeyboard);
    for (GCMouse *mouse in GCMouse.mice) AttachMouse(mouse);
    RefreshDevices();
    Log(@"assistive touch enabled=%d", UIAccessibilityIsAssistiveTouchRunning());
    [NSTimer scheduledTimerWithTimeInterval:1.0 / 45 repeats:YES block:^(NSTimer *) { RefreshInput(); }];
}

}  // namespace PadMode
