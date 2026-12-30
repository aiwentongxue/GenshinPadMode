#pragma once
// Adapted from Paimonia f75e3c2, scoped to the validated iOS 1277 layout.

namespace NativeCameraDistance {
using NativeDomainMap::Address;

struct Profile {
    uintptr_t followUpdate, initializeRadius, nonDefaultRadiusMode;
    size_t configOffset;
    uint32_t configLoad, maxCall;
    size_t cachedRadius;
    size_t configInstruction, upperLimitCall;
};
constexpr Profile mainland73{0x105049870, 0x105046d0c, 0x1089b90f0, 0x18, 0xf9400e88, 0x9786a1a8, 0x168, 0x54, 0x764};
constexpr uint32_t followPrefix[] = {0x6dba23e9, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
constexpr uint32_t radiusPrefix[] = {0xd101c3ff, 0x6d012beb, 0x6d0223e9, 0xa9035ff8};
constexpr uint32_t radiusPrefix73[] = {0xd10203ff, 0x6d022beb, 0x6d0323e9, 0xa9045ff8};
constexpr uint32_t modePrefix[] = {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
constexpr size_t limits[] = {0x60, 0x64, 0x68, 0x6c, 0xa4, 0xa8, 0xac};
constexpr const char *limitNames[] = {
    "MAX_RADIUS_MOVING", "MAX_RADIUS_CLIMBING", "MAX_RADIUS_FLYING", "MAX_RADIUS_COMBAT",
    "SETTING_RADIUS_ADJUST_MAX_PC", "SETTING_RADIUS_ADJUST_MAX_PS4", "SETTING_RADIUS_ADJUST_MAX_MOBILE"
};

using FollowUpdate = void (*)(void *, double, void *, void *, void *, void *);
using InitializeRadius = void (*)(void *, double, void *, void *, void *);
using NonDefaultRadiusMode = bool (*)(uint64_t, uint32_t, uint32_t, void *);
static std::atomic<FollowUpdate> originalFollow{nullptr};
static std::atomic<InitializeRadius> originalInitialize{nullptr};
static std::atomic<void *> configClass{nullptr};
static std::atomic<float> maximum{0};
static std::atomic<float> reported{-1};

static const Profile *VerifiedProfile() {
    static const auto *profile = []() -> const Profile * {
        const auto *candidate = (Mainland73() ? &mainland73 : nullptr);
        if (!candidate) return nullptr;
        const auto &layout = *candidate;
        return Matches(layout.followUpdate, followPrefix) &&
               Matches(layout.initializeRadius, radiusPrefix73) &&
               Matches(layout.nonDefaultRadiusMode, modePrefix) &&
               NativeDomainMap::Read<uint32_t>(Address(layout.initializeRadius + layout.configInstruction)) == layout.configLoad &&
               NativeDomainMap::Read<uint32_t>(Address(layout.initializeRadius + layout.upperLimitCall)) == layout.maxCall
            ? candidate : nullptr;
    }();
    return profile;
}

// The native update continues to resolve zoom, damping and collisions.
// Change only the upper bounds read during the ordinary follow calculation.
class ScopedRadiusLimit {
public:
    ScopedRadiusLimit(void *camera, void *input) {
        const float requested = maximum.load(std::memory_order_relaxed);
        auto type = configClass.load(std::memory_order_acquire);
        const auto *profile = VerifiedProfile();
        if (requested == 0 || !type || !profile || !camera || !input) return;
        const auto *state = static_cast<const char *>(input);
        if (*reinterpret_cast<const int32_t *>(state + 0x13c) != 0 ||
            *reinterpret_cast<const int32_t *>(state + 0x34) != 0) return;
        uint64_t packedMode;
        memcpy(&packedMode, state + 0x4c4, sizeof(packedMode));
        auto hasOtherMode = reinterpret_cast<NonDefaultRadiusMode>(Address(profile->nonDefaultRadiusMode));
        if (hasOtherMode(packedMode, *reinterpret_cast<const uint32_t *>(state + 0x4cc), 0, nullptr)) return;

        auto *config = *reinterpret_cast<char **>(static_cast<char *>(camera) + profile->configOffset);
        if (!config || *reinterpret_cast<void **>(config) != type) return;
        const float minRadius = *reinterpret_cast<const float *>(config + 0x34);
        if (!std::isfinite(minRadius) || minRadius <= 0 || requested < minRadius) return;
        for (size_t i = 0; i < std::size(limits); ++i) {
            saved[i] = *reinterpret_cast<const float *>(config + limits[i]);
            if (!std::isfinite(saved[i]) || saved[i] < minRadius || saved[i] > 100) return;
        }
        activeConfig = config;
        for (auto offset : limits) *reinterpret_cast<float *>(config + offset) = requested;
    }

    ~ScopedRadiusLimit() {
        if (!activeConfig) return;
        for (size_t i = 0; i < std::size(limits); ++i)
            *reinterpret_cast<float *>(activeConfig + limits[i]) = saved[i];
    }

    explicit operator bool() const { return activeConfig != nullptr; }

private:
    char *activeConfig = nullptr;
    float saved[std::size(limits)]{};
};

static void Follow(void *camera, double elapsed, void *state, void *extra, void *context, void *method) {
    const ScopedRadiusLimit limit(camera, state);
    originalFollow.load(std::memory_order_acquire)(camera, elapsed, state, extra, context, method);
    const float selected = maximum.load(std::memory_order_relaxed);
    if (diagnosticsEnabled && (limit || !selected) && camera && reported.load() != selected &&
        reported.exchange(selected) != selected) {
        const auto *profile = VerifiedProfile();
        const auto radius = NativeDomainMap::Read<double>(reinterpret_cast<uintptr_t>(camera) + profile->cachedRadius);
        Log(@"camera_distance selected=%.2f native_follow_radius=%.3f", selected, radius);
    }
}

static void Initialize(void *camera, double elapsed, void *state, void *extra, void *method) {
    const ScopedRadiusLimit limit(camera, state);
    originalInitialize.load(std::memory_order_acquire)(camera, elapsed, state, extra, method);
}

static bool Ready() {
    if (!VerifiedProfile() || !originalFollow.load() || !originalInitialize.load() ||
        !NativeDomainMap::HasDrawable()) return false;
    if (configClass.load()) return true;
    auto type = FindClass("Assembly-CSharp.dll", "MoleMole", "PipelineCameraGlobalConfig");
    if (!type || !HasManagedField(type, "MIN_CAMERA_ZOOM_RADIUS", 0x34, "Single")) return false;
    for (size_t i = 0; i < std::size(limits); ++i)
        if (!HasManagedField(type, limitNames[i], limits[i], "Single")) return false;
    configClass.store(type, std::memory_order_release);
    return true;
}

static bool Prepare() {
    auto profile = VerifiedProfile();
    if (!profile) return false;
    return BindKnown(reinterpret_cast<void *>(Address(profile->followUpdate)),
        reinterpret_cast<void *>(Follow),followPrefix,originalFollow) &&
        BindKnown(reinterpret_cast<void *>(Address(profile->initializeRadius)),
        reinterpret_cast<void *>(Initialize),radiusPrefix73,originalInitialize);
}
}
