#pragma once
// Adapted from Paimonia f75e3c2 for the verified mainland iOS 1277 client.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <limits>

namespace SceneDetailPolicy {
enum class Preset : int32_t { native, medium, high, veryHigh };
constexpr uint64_t GiB = uint64_t{1} << 30;

struct Ratios {
    float scene, models, cityLod, sectorLod, layerDistance, sectorDistance;
};

inline constexpr std::array<Ratios, 4> profiles{{
    {}, // Leave the current in-game graphics profile in charge.
    {1.5f, 2.0f, 2.0f, 2.0f, 1.5f, 1.5f},
    {2.2f, 3.0f, 3.0f, 3.0f, 1.8f, 1.8f},
    {3.0f, 4.0f, 4.0f, 4.0f, 3.0f, 3.0f}
}};

// iOS process headroom is distinct from installed RAM. Retain a reserve
// for world transitions and release the overrides on OS memory pressure.
constexpr bool Admit(Preset preset, uint64_t available) {
    switch (preset) {
        case Preset::native: return true;
        case Preset::medium: return available >= GiB * 3 / 2;
        case Preset::high: return available >= GiB * 5 / 2;
        case Preset::veryHigh: return available >= GiB * 13 / 4;
    }
    return false;
}
constexpr bool Pressure(uint64_t available) { return available < GiB * 5 / 4; }

constexpr auto Values(Preset preset) {
    const Ratios ratios = profiles[static_cast<size_t>(preset)];
    return std::array<float, 6>{ratios.scene, ratios.models, ratios.cityLod, ratios.sectorLod,
        ratios.layerDistance, ratios.sectorDistance};
}

struct SceneAssets {
    int32_t activeScene = 0;
    int32_t loadedScenes = 0;
    int32_t qualityLevel = -1;
    uint64_t revision = 0;

    bool operator==(SceneAssets other) const {
        return activeScene == other.activeScene && loadedScenes == other.loadedScenes &&
            qualityLevel == other.qualityLevel && revision == other.revision;
    }

    bool IsKnown() const { return activeScene != 0 && loadedScenes > 0 && qualityLevel >= 0; }
};

struct AssetDiscovery {
    SceneAssets lastScene;
    double nextAudit = 0;

    bool NeedsScan(SceneAssets scene, double now) const {
        return !scene.IsKnown() || !(lastScene == scene) || now >= nextAudit;
    }

    void DidScan(SceneAssets scene, double now, bool observesLoads) {
        lastScene = scene;
        // The verified load paths, scene changes and cached-object checks drive
        // updates. Clients without both load notifications still discover by polling.
        nextAudit = observesLoads ? std::numeric_limits<double>::infinity() : now + 4.0;
    }
};

// If the game replaces a field while an override is active, its new value
// becomes the baseline. A disabled layer stays disabled.
struct AssetRatios {
    using Fields = std::array<float, 7>;
    Fields baseline{};
    Fields applied{};

    explicit AssetRatios(Fields fields) : baseline(fields), applied(fields) {}

    Fields Update(Fields current, Preset preset) {
        const auto requested = Values(preset);
        for (size_t i = 0; i < current.size(); ++i)
            if (current[i] != applied[i]) baseline[i] = current[i];

        current = baseline;
        for (size_t i = 0; i < requested.size(); ++i) {
            if (preset != Preset::native && std::isfinite(baseline[i]) && baseline[i] > 0)
                current[i] = requested[i];
        }
        // The grass streaming layer has its own scale, independent of scenery.
        // Normalize the known tripled value and preserve other asset settings.
        if (preset != Preset::native && baseline.back() == 3.0f)
            current.back() = 1.0f;
        return applied = current;
    }
};

inline int GrassQualityLevel(int native, Preset preset, uint64_t memory) {
    if (memory < 32 * GiB) return native;
    if (preset == Preset::veryHigh) return std::max(native, 5);
    if (preset == Preset::high) return std::max(native, 4);
    return native;
}

using GrassRanges = std::array<int32_t, 6>;

inline GrassRanges NormalizeGrassRanges(const GrassRanges &current) {
    constexpr GrassRanges standard{120, 95, 80, 60, 50, 38};
    GrassRanges normalized = current;
    for (size_t i = 0; i < current.size(); ++i) {
        if (current[i] == 0 || current[i] == standard[i]) continue;
        if (current[i] != 3 * standard[i]) return current;
        normalized[i] = standard[i];
    }
    return normalized;
}

inline float GrassLodDetail(Preset preset, uint64_t memory) {
    if (preset == Preset::native) return 1.0f;
    const float models = profiles[static_cast<size_t>(preset)].models;
    const float limit = memory >= 32 * GiB ? 4.0f : memory >= 10 * GiB ? 2.0f : 1.0f;
    return std::min(models, limit);
}

using GrassLodDistances = std::array<float, 5>;
using GrassLodFlags = std::array<uint8_t, 5>;

inline GrassLodDistances ScaleGrassLodDistances(GrassLodDistances native, const GrassLodFlags &enabled,
                                               float detail) {
    if (detail == 1.0f) return native;
    float farthest = 0.0f;
    for (size_t i = 0; i < native.size(); ++i) {
        if (!enabled[i]) continue;
        if (enabled[i] != 1 || !std::isfinite(native[i]) || native[i] < 0 || native[i] > 300.0f) return native;
        farthest = std::max(farthest, native[i]);
    }
    if (farthest == 0) return native;
    for (size_t i = 0; i < native.size(); ++i) {
        if (!enabled[i] || native[i] == 0 || native[i] == farthest) continue;
        // Move the detailed mesh transitions without expanding the distance
        // at which the engine stops drawing this layer.
        const float fraction = native[i] / farthest;
        native[i] *= detail / (1.0f + (detail - 1.0f) * fraction);
    }
    return native;
}

}
