#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

namespace PadMode {
enum class Option : size_t {
    SceneDetail, IndirectLight, VolumetricFog, Reflection, Subsurface, Anisotropy,
    WideAngle, Distance, HideFog, ClearCharacter, RemoteCraft, RemoteExpedition,
    FollowPaimon, SkipTeamBar, DomainMap, ShortTeleport, Count
};
constexpr size_t OptionCount = static_cast<size_t>(Option::Count);
constexpr std::array<const char *, OptionCount> OptionKeys{
    "SceneDetail", "GI", "VolumetricFog", "Reflection", "Subsurface", "Anisotropy",
    "WideAngle", "Distance", "HideFog", "ClearCharacter", "RemoteCraft", "RemoteExpedition",
    "FollowPaimon", "SkipTeamBar", "DomainMap", "ShortTeleport"
};
static_assert(OptionCount == 16);
constexpr bool IsValid(Option id, int value) {
    if (static_cast<size_t>(id) >= OptionCount || value < 0) return false;
    if (!value) return true;
    switch (id) {
        case Option::SceneDetail: return value <= 3;
        case Option::Reflection: return value <= 2;
        case Option::Anisotropy: return value == 2 || value == 4 || value == 8 || value == 16;
        case Option::WideAngle: return value >= 45 && value <= 100;
        case Option::Distance: return value >= 60 && value <= 300; // decimetres
        default: return value == 1;
    }
}
enum class QuickAction : unsigned { Dialogue, Expedition, Craft, None };
constexpr QuickAction ActionForKey(int key) {
    return key == 290 ? QuickAction::Dialogue : key == 291 ? QuickAction::Expedition :
           key == 293 ? QuickAction::Craft : QuickAction::None;
}
struct ShortcutState {
    std::array<unsigned,3> held{};
    std::array<double,3> last{-1,-1,-1};
    bool update(QuickAction id, bool down, unsigned source, double now, bool allowed) {
        auto i = static_cast<unsigned>(id);
        if (i>=held.size()) return false;
        unsigned previous = held[i];
        held[i] = down ? previous|source : previous&~source;
        if (!allowed || !down || previous || now-last[i]<.10) return false;
        last[i] = now;
        return true;
    }
};
int Value(Option id);
bool SetOption(Option id, int value);
bool Ready(Option id);
void StartEnhancements();
void BeforeCanvas();
void ResetEnhancements();
bool RunQuickAction(QuickAction id);
void ShowActionResult(QuickAction id, bool success);
bool DialogueActive();
void StopDialogue();
void DialogueInput(void *manager, bool foreground, bool fHeld, bool spaceHeld);
}
