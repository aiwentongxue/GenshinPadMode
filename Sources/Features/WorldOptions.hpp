#pragma once
#include <unordered_set>

namespace PadMode {
// The UI remains available between world-camera lifetimes. Only a verified
// gameplay scene may be written. A naturally fogless scene needs no restoration.
struct FogControl {
    enum class Change { none, hide, restore };
    std::unordered_set<int> owned;
    bool needsUpdate(bool hide) const { return hide || !owned.empty(); }
    Change plan(bool hide,int scene,bool fogOn) const {
        if (!scene) return Change::none;
        if (hide) return fogOn ? Change::hide : Change::none;
        return !fogOn && owned.count(scene) ? Change::restore : Change::none;
    }
    void confirmed(bool hide,int scene,bool changed) {
        if (!scene) return;
        if (!hide) owned.erase(scene);
        else if (changed) owned.insert(scene);
    }
};
}
