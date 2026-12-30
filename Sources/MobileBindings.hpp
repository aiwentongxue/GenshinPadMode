#pragma once
#import "GameUI.hpp"
#include <atomic>
#include <initializer_list>

namespace PadMode {
void SetVisibleCharacter(bool requested);

// All callbacks are compiled and signed with the app. Each entry defaults to
// the original implementation unless a module claims its verified slot.
template<class Function>
Function Native(GameHook hook) {
    size_t index = static_cast<size_t>(hook);
    if (!Mainland73() || index < CoreHookCount || index >= CoreHookCount+MobileHookCount) return nullptr;
    return reinterpret_cast<Function>(mobileOriginals[index-CoreHookCount]);
}

template<class Function>
bool Bind(GameHook hook, Function function) {
    if (!Native<Function>(hook) || !function) return false;
    void *&slot = GameHookSlot(hook);
    const auto original = reinterpret_cast<void *>(Native<Function>(hook));
    const auto replacement = reinterpret_cast<void *>(function);
    if (slot != original && slot != replacement) return false;
    __atomic_store_n(&slot, replacement, __ATOMIC_RELEASE);
    return true;
}

template<class Function>
bool BindKnown(void *entry, void *replacement, const uint32_t (&prefix)[4], std::atomic<Function> &original) {
    if (!Mainland73() || !entry || !replacement) return false;
    for (size_t index = 0; index < MobileHookCount; ++index) {
        if (GameAddress<void *>(gameHookSymbols[CoreHookCount+index]) != entry ||
            memcmp(mobileOriginalWords[index],prefix,16)) continue;
        GameHook hook = static_cast<GameHook>(CoreHookCount+index);
        original.store(Native<Function>(hook), std::memory_order_release);
        if (Bind(hook, reinterpret_cast<Function>(replacement))) return true;
        original.store(nullptr, std::memory_order_release);
    }
    return false;
}
bool EntryMatches(uintptr_t address, const void *expected, size_t length);
const void *RuntimeImageRange(uintptr_t address, size_t length, bool writable);
const char *ClassName(void *type);
bool HasManagedField(void *type, const char *name, unsigned offset, const char *expected);
void *TypedMethod(void *type, const char *name, const char *result, std::initializer_list<const char *> args);
void *UIOwner();
const char *CurrentPageName();
bool WorldPage();
} // namespace PadMode
