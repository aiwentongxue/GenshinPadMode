#pragma once
// Adapted from aiwentongxue/GenshinDesktopMode controller_sprite_policy.h.
#include <cstring>
#include "ControllerFamily.hpp"

namespace DesktopControllerSprites {
using DesktopControllerUI::Skin;
struct Glyph { const char *xbox, *colored, *white; };
static constexpr const char *category = "ART/UI/Atlas/InputKeyIcon/";
static constexpr Glyph glyphs[] = {
    {"UI_KeyXbox_0", "UI_KeyPs4_1", "UI_KeyPs5_1"}, // A / cross
    {"UI_KeyXbox_1", "UI_KeyPs4_2", "UI_KeyPs5_2"}, // B / circle
    {"UI_KeyXbox_2", "UI_KeyPs4_0", "UI_KeyPs5_0"}, // X / square
    {"UI_KeyXbox_3", "UI_KeyPs4_3", "UI_KeyPs5_3"}, // Y / triangle
    // Both PlayStation styles use the atlas's shared shoulder artwork.
    {"UI_KeyXbox_LB", "UI_KeyPs4_4", "UI_KeyPs4_4"}, // L1
    {"UI_KeyXbox_RB", "UI_KeyPs4_5", "UI_KeyPs4_5"}, // R1
    {"UI_KeyXbox_LT", "UI_KeyPs4_6", "UI_KeyPs4_6"}, // L2
    {"UI_KeyXbox_RT", "UI_KeyPs4_7", "UI_KeyPs4_7"}, // R2
    {"UI_KeyXbox_Start", "UI_KeyPs4_9", "UI_KeyPs5_Option"},
    {"UI_KeyXbox_Back", "UI_KeyPs4_13", "UI_KeyPs5_13"}, // View / touchpad
    {"UI_KeyCom_Up", "UI_KeyCom_Up", "UI_KeyCom_Ps5_Up"},
    {"UI_KeyCom_Right", "UI_KeyCom_Right", "UI_KeyCom_Ps5_Right"},
    {"UI_KeyCom_Down", "UI_KeyCom_Down", "UI_KeyCom_Ps5_Down"},
    {"UI_KeyCom_Left", "UI_KeyCom_Left", "UI_KeyCom_Ps5_Left"},
    {"UI_KeyCom_Horizontal", "UI_KeyCom_Horizontal", "UI_KeyCom_Ps5_Horizontal"},
    {"UI_KeyCom_Vertical", "UI_KeyCom_Vertical", "UI_KeyCom_Ps5_Vertical"},
};

inline const char *ForSkin(const Glyph &glyph, Skin skin) {
    switch (skin) {
        case Skin::Xbox: return glyph.xbox;
        case Skin::PSColored: return glyph.colored;
        case Skin::PSWhite: return glyph.white;
        case Skin::Native: return nullptr;
    }
    return nullptr;
}

inline const char *Replacement(const char *key, Skin skin) {
    if (!key || skin == Skin::Native) return nullptr;
    for (const auto &glyph : glyphs) {
        if (strcmp(key, glyph.xbox) && strcmp(key, glyph.colored) && strcmp(key, glyph.white)) continue;
        const char *replacement = ForSkin(glyph, skin);
        return strcmp(key, replacement) == 0 ? nullptr : replacement;
    }
    return nullptr;
}
}
