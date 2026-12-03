#pragma once

#include <algorithm>
#include <array>
#include <cstddef>
#include <deque>
#include <optional>
#include <utility>
#include <vector>

namespace PadMode {

enum class PointerUse { System, Camera, Menu, Option, Shortcut, NativeMenu };

constexpr PointerUse GamePointerUse(PointerUse previous, bool cameraActive, bool nativeMenu,
                                    bool optionHeld, bool tabHeld, bool systemPosition = true) {
    if (tabHeld) return PointerUse::Shortcut;
    if (cameraActive) return optionHeld ? PointerUse::Option : PointerUse::Camera;
    if (systemPosition && (nativeMenu || previous == PointerUse::System || previous == PointerUse::NativeMenu))
        return PointerUse::NativeMenu;
    return PointerUse::Menu;
}

constexpr bool UsesRelativePointerPosition(PointerUse use) {
    return use == PointerUse::Menu || use == PointerUse::Option || use == PointerUse::Shortcut;
}

constexpr bool WantsPointerLock(PointerUse use) {
    return use == PointerUse::Camera || UsesRelativePointerPosition(use);
}

constexpr bool UsesSystemPointerPosition(PointerUse use) {
    return use == PointerUse::NativeMenu;
}

constexpr bool ShowsGamePointer(PointerUse use) {
    return UsesSystemPointerPosition(use) || UsesRelativePointerPosition(use);
}

constexpr bool AcceptsAbsolutePointer(PointerUse use, bool systemLocked) {
    return use != PointerUse::System && !systemLocked;
}

constexpr bool SendsRelativeMotion(PointerUse use) {
    return use == PointerUse::Camera || use == PointerUse::Shortcut;
}

constexpr std::pair<float, float> GameWheelAxes(float x, float y, PointerUse use, bool mapVisible) {
    // A vertical mouse wheel can arrive on GameController's X axis on iPad.
    // Native dialogue selection and camera/map zoom read the vertical axis.
    const bool needsVerticalWheel = use == PointerUse::Camera || use == PointerUse::Menu || mapVisible;
    return needsVerticalWheel && y == 0 ? std::pair<float, float>{0, x} : std::pair<float, float>{x, y};
}

struct InteractionWheel {
    std::deque<int> steps;
    double lastInput = 0;
    bool releaseFrame = false;
    int lastMenuDirection = 0;

    static constexpr double staleAfter = 0.25;
    static constexpr double repeatWithin = 0.055;

    void clear() {
        steps.clear();
        releaseFrame = false;
        lastMenuDirection = 0;
    }

    bool push(float delta, double now) {
        if (!delta) return false;
        if (now - lastInput > staleAfter) clear();
        lastInput = now;
        if (steps.size() >= 12) return false;
        steps.push_back(delta > 0 ? 1 : -1);
        return true;
    }

    bool pushMenuStep(float delta, double now) {
        const int direction = delta > 0 ? 1 : -1;
        // Coalesce closely spaced reports for a single wheel notch.
        if (direction == lastMenuDirection && now - lastInput < repeatWithin) return false;
        if (!push(delta, now)) return false;
        lastMenuDirection = direction;
        return true;
    }

    bool pending() const { return !steps.empty() || releaseFrame; }

    int take(double now) {
        if (now - lastInput > staleAfter) clear();
        // Separate notches so the game's selection logic can release the axis.
        if (std::exchange(releaseFrame, false) || steps.empty()) return 0;
        const int step = steps.front();
        steps.pop_front();
        releaseFrame = true;
        return step;
    }
};

// Unity's legacy input enum uses HID-independent key codes.
constexpr int UnityKey(int hid) {
    if (hid >= 4 && hid <= 29) return 'a' + hid - 4;
    if (hid >= 30 && hid <= 38) return '1' + hid - 30;
    if (hid == 39) return '0';
    if (hid >= 58 && hid <= 69) return 282 + hid - 58;
    if (hid >= 104 && hid <= 106) return 294 + hid - 104;
    switch (hid) {
        case 40: return 13; case 41: return 27; case 42: return 8;
        case 43: return 9; case 44: return 32; case 45: return '-';
        case 46: return '='; case 47: return '['; case 48: return ']';
        case 49: return '\\'; case 51: return ';'; case 52: return '\'';
        case 53: return '\x60'; case 54: return ','; case 55: return '.';
        case 56: return '/'; case 79: return 275; case 80: return 276;
        case 81: return 274; case 82: return 273;
        case 224: return 306; case 225: return 304; case 226: return 308;
        case 227: return 310; case 228: return 305; case 229: return 303;
        case 230: return 307; case 231: return 309;
        default: return 0;
    }
}

struct InputState {
    static constexpr int KeyCount = 330;
    std::array<bool, KeyCount> physical{};
    std::array<bool, KeyCount> delivered{};
    std::array<bool, KeyCount> committed{};
    std::array<bool, KeyCount> blocked{};
    std::vector<std::pair<int, bool>> edges;
    float dx = 0, dy = 0, wheelX = 0, wheelY = 0;
    InteractionWheel interactionWheel;
    bool hasPosition = false;
    float x = 0.5f, y = 0.5f;
    std::optional<std::pair<float, float>> systemPointerPosition;

    void centerPointer() {
        x = y = 0.5f;
        hasPosition = true;
    }

    void setPointerUse(PointerUse previous, PointerUse next) {
        if (next != previous) {
            dx = dy = 0;
            interactionWheel.clear();
        }
        const bool keepVisiblePosition = (next == PointerUse::Menu && ShowsGamePointer(previous)) ||
            (next == PointerUse::Option && previous == PointerUse::Shortcut);
        if (next == PointerUse::System) {
            hasPosition = false;
            systemPointerPosition.reset();
        } else if (UsesSystemPointerPosition(next)) {
            hasPosition = systemPointerPosition.has_value();
            if (hasPosition) {
                x = systemPointerPosition->first;
                y = systemPointerPosition->second;
            }
        } else if (!hasPosition || (next != previous && !keepVisiblePosition)) {
            centerPointer();
        }
    }

    bool recordAbsolutePointer(PointerUse use, bool systemLocked, float horizontal, float vertical) {
        if (!AcceptsAbsolutePointer(use, systemLocked)) return false;
        systemPointerPosition.emplace(std::clamp(horizontal, 0.0f, 1.0f), std::clamp(vertical, 0.0f, 1.0f));
        if (!UsesSystemPointerPosition(use)) return false;
        const bool changed = !hasPosition || x != systemPointerPosition->first || y != systemPointerPosition->second;
        x = systemPointerPosition->first;
        y = systemPointerPosition->second;
        hasPosition = true;
        return changed;
    }

    bool movePointer(PointerUse use, float horizontal, float vertical) {
        if (!UsesRelativePointerPosition(use)) return false;
        x = std::clamp(x + horizontal, 0.0f, 1.0f);
        y = std::clamp(y + vertical, 0.0f, 1.0f);
        hasPosition = true;
        return true;
    }

    bool update(int key, bool down, bool accepting) {
        if (key <= 0 || key >= KeyCount || down == physical[key]) return false;
        physical[key] = down;
        if (!down) blocked[key] = false;
        if (!accepting || blocked[key] || delivered[key] == down) return false;
        delivered[key] = down;
        edges.emplace_back(key, down);
        return true;
    }

    std::vector<std::pair<int, bool>> takeFrameEdges(bool accepting) {
        std::vector<std::pair<int, bool>> result;
        std::array<bool, KeyCount> handled{};
        auto pending = edges.begin();
        for (const auto edge : edges) {
            const auto [key, down] = edge;
            if (!accepting && down) continue;
            if (handled[key]) {
                *pending++ = edge;
                continue;
            }
            handled[key] = true;
            committed[key] = down;
            result.push_back(edge);
        }
        edges.erase(pending, edges.end());
        return result;
    }

    void cancel() {
        edges.clear();
        for (int key = 1; key < KeyCount; ++key) {
            if (committed[key]) edges.emplace_back(key, false);
            delivered[key] = false;
            blocked[key] = physical[key];
        }
        dx = dy = wheelX = wheelY = 0;
        interactionWheel.clear();
        systemPointerPosition.reset();
        hasPosition = false;
    }

    void forget(int first, int end) {
        cancel();
        for (int key = first; key < end; ++key) {
            physical[key] = false;
            blocked[key] = false;
        }
    }
};

}  // namespace PadMode
