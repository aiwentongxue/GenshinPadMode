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
        return !(lastScene == scene) || now >= nextAudit;
    }

    void DidScan(SceneAssets scene, double now, bool observesLoads) {
        lastScene = scene;
        // The verified load paths, scene changes and cached-object checks drive
        // updates. Clients without both load notifications still discover by polling.
        nextAudit = observesLoads && scene.IsKnown() ? std::numeric_limits<double>::infinity() : now + 4.0;
    }
};

// If the game replaces a field while an override is active, its new value
// becomes the baseline. A disabled layer stays disabled.
constexpr float VegetationScale(Preset preset) {
    return std::array<float,4>{1.f,1.2f,1.5f,1.8f}[static_cast<size_t>(preset)];
}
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
        // Match streaming to the active draw distance without reviving
        // a layer that is disabled by the scene.
        if (preset!=Preset::native && baseline.back()>0 && baseline.back()<=3)
            current.back()=std::max(baseline.back(),VegetationScale(preset));
        return applied = current;
    }
};

inline int GrassQualityLevel(int native, Preset preset, uint64_t memory) {
    if (memory < 9 * GiB) return native;
    if (preset == Preset::veryHigh) return std::max(native, 5);
    if (preset == Preset::high) return std::max(native, 4);
    return native;
}

using GrassRanges = std::array<int32_t, 6>;

inline GrassRanges GrassViewRanges(const GrassRanges &baseline,Preset preset) {
    GrassRanges ranges=baseline;
    if (preset==Preset::native) return ranges;
    // Never scale our last override. Cap additional visibility in mobile
    // distance units and leave scene-specific or disabled entries intact.
    for (int &entry:ranges) {
        if (entry<=0 || entry>180) continue;
        entry=std::min(200,int(std::lround(float(entry)*VegetationScale(preset))));
    }
    return ranges;
}

inline float GrassLodDetail(Preset preset, uint64_t memory) {
    if (preset==Preset::native) return 1.f;
    return std::min(VegetationScale(preset),memory>=9*GiB ? 1.8f : 1.25f);
}

// The mobile client has a per-camera range rather than a global mesh LOD bias.
// Respect a disabled range and never shrink a special camera's native range.
struct CameraRange {
    float original=0, applied=0;
    static bool equal(float a,float b) { return std::abs(a-b)<.0001f; }
    float target(float current,Preset preset) {
        if (!std::isfinite(current) || current<=0) return current;
        if (!applied || !equal(current,applied)) {
            original=current;
            applied=0;
        }
        if (preset==Preset::native) return original;
        // The 1277 iOS world camera reports a baseline of 100.0. Never
        // interpret an arbitrary cinematic distance as a unit ratio.
        if (equal(original,100.f)) {
            constexpr std::array<float,4> percent{100.f,120.f,150.f,180.f};
            return percent[static_cast<size_t>(preset)];
        }
        if (original>=2) return original;
        return std::min(2.f,original*VegetationScale(preset));
    }
    void readBack(float observed) {
        if (std::isfinite(observed) && observed>0)
            applied=equal(observed,original) ? 0 : observed;
    }
};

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
        if (!enabled[i] || native[i]==0 || farthest>180.f) continue;
        // Do not let the per-patch LOD cutoff undo the extended ranges.
        // Keep transitions ordered when the high tier reaches the cap.
        native[i]*=std::min(detail,200.f/farthest);
    }
    return native;
}

}
