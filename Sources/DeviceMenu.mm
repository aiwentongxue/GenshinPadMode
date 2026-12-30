#import "Game.hpp"
#import "FrameGeneration.hpp"

extern "C" {
__attribute__((visibility("hidden"))) void *gpmControlRefreshContinuation;
__attribute__((visibility("hidden"))) void *gpmControlSelectionContinuation;
__attribute__((visibility("hidden"))) void *gpmDropdownShowContinuation;
void GPMOriginalControlRefresh(void *, void *);
void GPMOriginalControlSelection(void *, int, void *);
void GPMOriginalDropdownShow(void *, bool, void *);
}

namespace PadMode {
namespace {

constexpr GameSymbol refreshAddress = GameSymbol::ControlRefresh;
constexpr GameSymbol selectionAddress = GameSymbol::ControlSelection;
constexpr GameSymbol showAddress = GameSymbol::DropdownShow;
thread_local void *silentContext;

struct SilentSelection {
    void *prior;
    explicit SilentSelection(void *context) : prior(silentContext) { silentContext = context; }
    ~SilentSelection() { silentContext = prior; }
};

void *Type(void *object) { return object ? *static_cast<void **>(object) : nullptr; }

void *Reference(void *object, unsigned offset, const char *expected) {
    if (!HasField(Type(object), offset, expected)) return nullptr;
    return *reinterpret_cast<void **>(static_cast<char *>(object) + offset);
}

void *Get(void *object, const char *name) {
    return Call(FindMethod(Type(object), name, 0), object);
}

int Count(void *object) {
    void *value = Get(object, "get_Count");
    return HasType(value, "Int32") ? *reinterpret_cast<int *>(static_cast<char *>(value) + 16) : -1;
}

bool Invoke(void *object, void *method, void **args = nullptr) {
    bool ok = false;
    Call(method, object, args, &ok);
    return ok;
}

void *KeyboardSelectionMethod(void *context) {
    const auto next = GameAddress<void *(*)(void *, void **)>(GameSymbol::ClassMethods);
    const auto count = GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    const auto expected = GameAddress<void *>(GameSymbol::ControlKeyboard);
    void *iterator = nullptr;
    while (void *method = next(Type(context), &iterator)) {
        if (MethodCode(method) == expected && count(method) == 0) return method;
    }
    return nullptr;
}

void *DeviceDropdown(void *context) {
    if (!HasType(context, GameNames().settings)) return nullptr;
    void *row = Reference(context, GameMembers().deviceRow, "MonoDropdownSetting");
    void *dropdown = Get(row, "get_dropdown");
    return HasType(dropdown, "MonoDropdownExtention") ? dropdown : nullptr;
}

void *FindDeviceContext(void *dropdown) {
    if (!HasType(dropdown, "MonoDropdownExtention")) return nullptr;
    void *event = Reference(dropdown, 272, "DropdownEvent");
    void *calls = Reference(event, 16, "InvokableCallList");
    void *listeners = Reference(calls, 24, "List\x60" "1");
    const int count = Count(listeners);
    if (count < 1 || count > 16) return nullptr;
    void *itemMethod = FindMethod(Type(listeners), "get_Item", 1);
    for (int index = 0; index < count; ++index) {
        void *args[] = {&index};
        void *item = Call(itemMethod, listeners, args);
        void *action = Reference(item, 16, "UnityAction\x60" "1");
        for (unsigned layer = 0; action && layer < 4; ++layer) {
            void *target = Reference(action, 32, "Object");
            if (DeviceDropdown(target) == dropdown) return target;
            action = Reference(target, 16, "UnityAction\x60" "1");
        }
    }
    return nullptr;
}

void *StringOptionsMethod(void *dropdown) {
    const auto parent = GameAddress<void *(*)(void *)>(GameSymbol::ClassParent);
    const auto next = GameAddress<void *(*)(void *, void **)>(GameSymbol::ClassMethods);
    const auto name = GameAddress<const char *(*)(void *)>(GameSymbol::MethodName);
    const auto argc = GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    const auto parameter = GameAddress<void *(*)(void *, unsigned)>(GameSymbol::MethodParameter);
    const auto fromType = GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    void *type = Type(dropdown);
    for (unsigned depth = 0; type && depth < 8; ++depth, type = parent(type)) {
        void *iterator = nullptr;
        while (void *method = next(type, &iterator)) {
            if (strcmp(name(method), "AddOptions") || argc(method) != 1) continue;
            if (HasField(fromType(parameter(method, 0)), 16, "String[]")) return method;
        }
    }
    return nullptr;
}

int SelectedIndex() {
    const auto mode = CurrentInputMode();
    return mode == InputMode::KeyboardMouse ? 1 : mode == InputMode::Controller ? 2 : 0;
}

bool MenuHasThreeOptions(void *dropdown) {
    return Count(Get(dropdown, "get_options")) == 3;
}

bool SetIndex(void *context, void *dropdown) {
    int index = SelectedIndex();
    bool notify = false;
    void *args[] = {&index, &notify};
    void *type = Type(dropdown);
    void *setter = FindMethod(type, "SetValueWithoutNotify", 1);
    if (!setter) setter = FindMethod(type, "Set", 2);
    if (!setter) setter = FindMethod(type, "set_value", 1);
    const SilentSelection silent(context);
    return Invoke(dropdown, setter, args) &&
        Invoke(dropdown, FindMethod(type, "RefreshShownValue", 0));
}

bool RebuildMenu(void *context, void *dropdown) {
    if (!dropdown) return false;
    void *native = Reference(context, GameMembers().deviceOptions, "List\x60" "1");
    if (!HasField(Type(native), 16, "String[]")) return false;
    int count = Count(native);
    if (count != 1 && count != 2) return false;
    if (MenuHasThreeOptions(dropdown)) return SetIndex(context, dropdown);
    void *type = Type(native);
    int start = 0;
    void *rangeArgs[] = {&start, &count};
    void *copy = Call(FindMethod(type, "GetRange", 2), native, rangeArgs);
    if (Type(copy) != type || Count(copy) != count) {
        Log(@"input menu could not make a native string list");
        return false;
    }
    const auto string = GameAddress<void *(*)(const char *)>(GameSymbol::StringNew);
    void *keyboard = string("键盘鼠标");
    void *device = nullptr;
    int one = 1;
    if (count == 2) {
        void *args[] = {&one};
        device = Call(FindMethod(type, "get_Item", 1), native, args);
    }
    if (!device) device = string("手柄");
    if (!keyboard || !device) return false;
    void *add = FindMethod(type, "Add", 1);
    if (count == 2) {
        void *args[] = {&one, keyboard};
        if (!Invoke(copy, FindMethod(type, "set_Item", 2), args)) return false;
    } else {
        void *args[] = {keyboard};
        if (!Invoke(copy, add, args)) return false;
    }
    void *addArgs[] = {device};
    if (!Invoke(copy, add, addArgs) || Count(copy) != 3) return false;

    void *clear = FindMethod(Type(dropdown), "ClearOptions", 0);
    void *populate = StringOptionsMethod(dropdown);
    if (!clear || !populate) return false;
    const SilentSelection silent(context);
    void *options[] = {copy};
    if (!Invoke(dropdown, clear) || !Invoke(dropdown, populate, options)) {
        void *prior[] = {native};
        Invoke(dropdown, clear);
        Invoke(dropdown, populate, prior);
        return false;
    }
    const bool result = MenuHasThreeOptions(dropdown) && SetIndex(context, dropdown);
    if (result) Log(@"input menu options=touch,keyboard_mouse,controller selection=%d", SelectedIndex());
    return result;
}

void Refresh(void *context, void *method) {
    {
        const SilentSelection silent(context);
        GPMOriginalControlRefresh(context, method);
    }
    RebuildMenu(context, DeviceDropdown(context));
}

void Select(void *context, int index, void *method) {
    if (silentContext == context) return;
    void *dropdown = DeviceDropdown(context);
    if (!dropdown || !MenuHasThreeOptions(dropdown) || index < 0 || index > 2) {
        GPMOriginalControlSelection(context, index, method);
        return;
    }
    const auto selection = index == 0 ? InputMode::Touch : index == 1 ? InputMode::KeyboardMouse : InputMode::Controller;
    const bool available = InputDeviceAvailable(selection);
    Log(@"input menu selection index=%d requested=%d available=%d", index, static_cast<int>(selection), available);
    if (!available) {
        SetIndex(context, dropdown);
        SelectInputFromMenu(selection);
        return;
    }
    {
        const SilentSelection silent(context);
        int nativeIndex = index == 2 ? 1 : 0;
        if (selection == InputMode::KeyboardMouse) {
            if (!Invoke(context, KeyboardSelectionMethod(context))) {
                SetIndex(context, dropdown);
                Log(@"input menu native keyboard action unavailable");
                return;
            }
            // The game has already selected keyboard. Run its shared settings
            // refresh without choosing either of the two mobile options.
            nativeIndex = -1;
        }
        GPMOriginalControlSelection(context, nativeIndex, method);
    }
    SelectInputFromMenu(selection);
}

void Show(void *dropdown, bool force, void *method) {
    if (void *context = FindDeviceContext(dropdown)) RebuildMenu(context, dropdown);
    ObserveGraphicsRow(dropdown);
    auto expanded=PreviewFrameMenu(dropdown,true);
    GPMOriginalDropdownShow(dropdown, force, method);
}

}  // namespace

void InitializeDeviceMenu() {
    gpmControlRefreshContinuation = GameAddress<void *>(refreshAddress, GameHookSize);
    gpmControlSelectionContinuation = GameAddress<void *>(selectionAddress, GameHookSize);
    gpmDropdownShowContinuation = GameAddress<void *>(showAddress, GameHookSize);
    GameHookSlot(GameHook::ControlRefresh) = reinterpret_cast<void *>(Refresh);
    GameHookSlot(GameHook::ControlSelection) = reinterpret_cast<void *>(Select);
    GameHookSlot(GameHook::DropdownShow) = reinterpret_cast<void *>(Show);
}

}  // namespace PadMode
