#pragma once
#include <utility>
// Adapted from Paimonia f75e3c2. Physical keys retain ownership of their release.

struct AutoInteractionPulse {
    enum class Key : int { none = 0, interact = 102, advanceDialogue = 32 };
    struct Change {
        Key key = Key::none;
        bool down = false;
    };

    static constexpr double interval = 0.2;
    // The dialogue action is consumed after the input update. Keep the
    // press alive across multiple frames, including at 120 Hz.
    static constexpr double minimumHold = 0.055;

    Key pressedKey = Key::none;
    double deadline = 0;
    double releaseAt = 0;

    Change update(double now, Key wanted, bool fHeld, bool spaceHeld) {
        const bool allowed = wanted != Key::none && !(wanted == Key::interact ? fHeld : spaceHeld);
        if (!allowed) deadline = 0;
        if (pressedKey != Key::none) {
            const bool physicallyHeld = (pressedKey == Key::interact ? fHeld : spaceHeld);
            if (!physicallyHeld && wanted == pressedKey && now < releaseAt) return {};
            const Key previous = std::exchange(pressedKey, Key::none);
            // A physical key owns its release, including across a page change.
            return physicallyHeld ? Change{} : Change{previous, false};
        }
        if (!allowed || now < deadline) return {};
        const double next = deadline + interval;
        deadline = next > now ? next : now + interval;
        pressedKey = wanted;
        releaseAt = now + minimumHold;
        return {wanted, true};
    }
};
