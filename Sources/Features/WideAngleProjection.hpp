#pragma once

#include <cmath>

namespace PaimoniaRender {

constexpr float minimumWideAngle = 45;
constexpr float maximumWideAngle = 100;

inline bool IsWideAngle(float degrees) {
    return std::isfinite(degrees) && degrees >= minimumWideAngle && degrees <= maximumWideAngle;
}

// The game may zoom while the override is active. Keep the most recent
// request for this camera, including angles outside the menu's input range.
struct WorldLens {
    float native = 0;
    float applied = 0;

    float request(float game, float desired) {
        if (!std::isfinite(game) || game <= 0 || game >= 180 || !IsWideAngle(desired)) {
            *this = {};
            return game;
        }
        // The game can read back the overridden lens and write it again
        // during the same update. That is not a new restoration target.
        if (!owns(game)) native = game;
        applied = desired;
        return applied;
    }

    bool owns(float current) const {
        return applied && std::abs(current - applied) < 0.001f;
    }
};

inline float VerticalProjectionScale(float degrees) {
    constexpr float radiansPerHalfDegree = 0.008726646259971648f;
    return 1 / std::tan(degrees * radiansPerHalfDegree);
}

struct Projection {
    float elements[16] = {};

    bool perspective() const {
        for (float value : elements) if (!std::isfinite(value)) return false;
        return elements[0] > 0 && elements[5] > 0 &&
            std::abs(std::abs(elements[11]) - 1) < 0.001f && std::abs(elements[15]) < 0.001f;
    }

    bool hasVerticalScale(float scale) const { return std::abs(elements[5] - scale) < 0.0001f; }

    void setVerticalScale(float scale) {
        elements[0] *= scale / elements[5];
        elements[5] = scale;
    }
};

}
