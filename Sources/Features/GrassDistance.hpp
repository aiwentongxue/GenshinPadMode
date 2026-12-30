#pragma once
// Adapted from Paimonia f75e3c2 for the verified mainland iOS 1277 client.

namespace NativeGrassDrawDistance {
using SceneDetailPolicy::GrassRanges;
using SceneDetailPolicy::Preset;
using NativeDomainMap::Address;
using NativeDomainMap::Read;

struct Profile {
    uintptr_t moduleTable;
    size_t graphicsSettings;
    size_t distanceConfig;
    uintptr_t setViewRange;
    uintptr_t copyViewRange;
    uint32_t setterBranch;
    uintptr_t setQuality;
    uint32_t qualityBranch;
    uintptr_t nativeQualityGetter;
    uintptr_t vegetationManagerSlot;
    uintptr_t copyLodConfig;
};

constexpr Profile mainland73{NativeDomainMap::mainland73.moduleTable, 0xd1e8, 0x186f0,
    0x10f1bde58, 0x10fecd9e4, 0x14343ee3, 0x10f1bdfa0, 0x14343de8, 0x10fecd764, 0x1168d25f0, 0x10feaa4fc};
constexpr size_t sourceRangesField = 0x28;
constexpr size_t cachedPointerField = 0x10;
constexpr size_t nativeRangesField = 0x188;
constexpr size_t nativeRangeCount = 0x198;
constexpr size_t arrayLength = 0x18;
constexpr size_t arrayElements = 0x20;
struct RangeOverride {
    uintptr_t configurator;
    uintptr_t native;
    GrassRanges source;
    GrassRanges baseline;
    GrassRanges applied;
};
static RangeOverride rangeOverride{};
static int appliedQuality = -1;
static bool refreshLod;
static std::atomic<float> lodDetail{1.0f};

struct LodConfig {
    SceneDetailPolicy::GrassLodDistances distances;
    SceneDetailPolicy::GrassLodFlags enabled;
};
static_assert(offsetof(LodConfig, enabled) == 0x14);

using CopyLodConfig = void (*)(void *, const LodConfig *);
static std::atomic<CopyLodConfig> originalCopyLodConfig{nullptr};

static void CopyLod(void *destination, const LodConfig *native) {
    const auto original = originalCopyLodConfig.load(std::memory_order_acquire);
    const float detail = lodDetail.load(std::memory_order_relaxed);
    if (!native || detail == 1.0f) return original(destination, native);
    // Both the global configurator and layers with their own LOD settings
    // use this copy. The native flags still select which meshes may be drawn.
    LodConfig config = *native;
    config.distances = SceneDetailPolicy::ScaleGrassLodDistances(config.distances, config.enabled, detail);
    if (diagnosticsEnabled && native->distances!=config.distances) {
        static std::atomic<float> reported;
        if (reported.exchange(detail)!=detail) Log(@"grass_lod copy detail=%.2f",detail);
    }
    original(destination, &config);
}

static const Profile *VerifiedProfile() {
    static const auto *profile = []() -> const Profile * {
        const auto *candidate = (Mainland73() ? &mainland73 : nullptr);
        if (!candidate) return nullptr;
        // Both supported engine builds copy the managed six-grade table to
        // the live configurator's native range buffer and mark it dirty.
        return Read<uint32_t>(Address(candidate->setViewRange)) == candidate->setterBranch &&
               Read<uint32_t>(Address(candidate->copyViewRange + 0x38)) == 0xb9419808 &&
               Read<uint32_t>(Address(candidate->copyViewRange + 0x60)) == 0xf940c408 ? candidate : nullptr;
    }();
    return profile;
}

static void InstallLod() {
    const auto *profile = VerifiedProfile();
    if (!profile) return;
    constexpr uint32_t copyPrefix[] = {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
    auto *target = reinterpret_cast<void *>(Address(profile->copyLodConfig, sizeof(copyPrefix)));
    if (target)
        BindKnown(target, reinterpret_cast<void *>(CopyLod), copyPrefix, originalCopyLodConfig);
}

static uintptr_t GameConfigurator(const Profile &profile, uintptr_t table) {
    const auto settings = Read<uintptr_t>(table + profile.graphicsSettings);
    void *type = Read<void *>(settings);
    static void *verifiedSettingsClass;
    static size_t grassConfiguratorField;
    if (!type) return 0;
    if (type != verifiedSettingsClass) {
        const size_t offset = MemberOffset(type, "mihoyoGrassConfig", "MiHoYoGrassGlobalConfigurator");
        if (offset < 16 || offset >= 8192 || offset % sizeof(void *)) return 0;
        grassConfiguratorField = offset;
        verifiedSettingsClass = type;
    }
    return Read<uintptr_t>(settings + grassConfiguratorField);
}

static bool NeedsRestore() {
    return rangeOverride.native || appliedQuality >= 0 || refreshLod ||
           lodDetail.load(std::memory_order_relaxed) != 1.0f;
}

static void SyncQuality(const Profile &profile, Preset preset, uint64_t memory) {
    using SceneDetailPolicy::GrassQualityLevel;
    if (appliedQuality < 0 && GrassQualityLevel(0, preset, memory) == 0) return;
    // The vegetation manager selects one distance from the table using the
    // current runtime grade.
    using QualitySetter = void (*)(int32_t);
    static const auto setQuality = [&profile]() -> QualitySetter {
        constexpr uint32_t setterBody73[] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd,
            0xaa0003f3, 0x97ff662a, 0xaa1303e1, 0xa9417bfd, 0xa8c24ff4, 0x17ffc4eb};
        const auto entry = Address(profile.setQuality);
        if (Read<uint32_t>(entry) != profile.qualityBranch ||
            !Matches(profile.nativeQualityGetter - sizeof(setterBody73), setterBody73) ||
            Read<uint32_t>(Address(profile.nativeQualityGetter + 0xc)) != 0xb940f800)
            return nullptr;
        return reinterpret_cast<QualitySetter>(entry);
    }();
    if (!setQuality) return;
    const auto manager = Read<uintptr_t>(reinterpret_cast<uintptr_t>(
        RuntimeImageRange(profile.vegetationManagerSlot, sizeof(uintptr_t), true)));
    if (!manager) return;
    constexpr size_t qualityField = 0xf8;
    const int current = Read<int>(manager + qualityField);
    if (current < 0 || current > 7) return;

    static uintptr_t lastManager;
    static int nativeQuality;
    if (lastManager != manager || current != appliedQuality) appliedQuality = -1;
    lastManager = manager;
    const int baseline = appliedQuality >= 0 ? nativeQuality : current;
    const int desired = GrassQualityLevel(baseline, preset, memory);
    if (diagnosticsEnabled) {
        static int last=-1;
        if (last!=desired) Log(@"grass_quality observed=%d native=%d target=%d",current,baseline,desired);
        last=desired;
    }
    if (current != desired) {
        setQuality(desired);
        if (Read<int>(manager + qualityField) != desired) return;
        if (diagnosticsEnabled)
            Log(@"grass_render_quality preset=%d native=%d applied=%d", static_cast<int>(preset), baseline, desired);
    }
    nativeQuality = baseline;
    appliedQuality = desired > baseline ? desired : -1;
}

static void Sync(Preset preset, uint64_t memory) {
    const bool enabled = preset != Preset::native;
    if (!NSThread.isMainThread || (!enabled && !NeedsRestore())) return;
    const auto *profile = VerifiedProfile();
    if (!profile) return;
    if (originalCopyLodConfig.load()) {
        const float desired = SceneDetailPolicy::GrassLodDetail(preset, memory);
        if (lodDetail.exchange(desired, std::memory_order_relaxed) != desired) refreshLod = true;
    }
    const auto table = Read<uintptr_t>(reinterpret_cast<uintptr_t>(
        RuntimeImageRange(profile->moduleTable, sizeof(uintptr_t), true)));
    if (!table) return;
    const auto configurator = GameConfigurator(*profile, table);
    const auto config = Read<uintptr_t>(table + profile->distanceConfig);
    if (!configurator || !config) return;

    static void *configClass = FindClass("Assembly-CSharp.dll", "MoleMole", "TerrainGrassViewDistanceConfig");
    static void *unityObject = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Object");
    static void *isLive = TypedMethod(unityObject, "op_Implicit", "Boolean", {"Object"});
    static const bool fieldsVerified =
        HasManagedField(configClass, "viewRangeArr", sourceRangesField, "Int32[]") &&
        HasManagedField(unityObject, "m_CachedPtr", cachedPointerField, "IntPtr");
    if (!fieldsVerified || Read<void *>(config) != configClass) return;
    void *configuratorClass = Read<void *>(configurator);
    static void *verifiedConfiguratorClass;
    static void *setViewRange;
    if (configuratorClass != verifiedConfiguratorClass || !setViewRange) {
        if (!configuratorClass || strcmp(ClassName(configuratorClass), "MiHoYoGrassGlobalConfigurator") ||
            strcmp(GameAddress<const char *(*)(void *)>(GameSymbol::ClassSpace)(configuratorClass), "UnityEngine")) return;
        void *method = TypedMethod(configuratorClass, "SetViewRange", "Void", {"Int32[]"});
        if (MethodAddress(method) != Address(profile->setViewRange)) return;
        verifiedConfiguratorClass = configuratorClass;
        setViewRange = method;
    }

    const auto source = Read<uintptr_t>(config + sourceRangesField);
    const auto native = Read<uintptr_t>(configurator + cachedPointerField);
    constexpr auto count = GrassRanges{}.size();
    if (!native || !source || Read<uint64_t>(source + arrayLength) != count ||
        Read<int32_t>(native + nativeRangeCount) != count) return;
    const auto liveRanges = Read<uintptr_t>(native + nativeRangesField);
    if (!liveRanges) return;
    const auto original = Read<GrassRanges>(source + arrayElements);
    const auto current = Read<GrassRanges>(liveRanges);
    // A new configurator or a native update supersedes the previous override.
    if (rangeOverride.configurator != configurator || rangeOverride.native != native ||
        rangeOverride.source != original || rangeOverride.applied != current)
        rangeOverride = {};
    if (*std::max_element(original.begin(), original.end()) <= 0 ||
        *std::max_element(current.begin(), current.end()) <= 0) return;
    auto baseline=rangeOverride.native ? rangeOverride.baseline : current;
    const auto desired=SceneDetailPolicy::GrassViewRanges(baseline,preset);
    if (current == desired && !refreshLod) {
        SyncQuality(*profile, preset, memory);
        return;
    }

    void *receiver = reinterpret_cast<void *>(configurator);
    void *liveArguments[] = {receiver};
    if (!isLive || !NativeDomainMap::True(Call(isLive, nullptr, liveArguments))) return;
    void *array = reinterpret_cast<void *>(source);
    if (desired != original) {
        static void *arrayClass = FindClass("mscorlib.dll", "System", "Array");
        static void *clone = TypedMethod(arrayClass, "Clone", "Object", {});
        array = Call(clone, array);
        const auto copy = reinterpret_cast<uintptr_t>(array);
        if (!copy || copy == source || Read<void *>(copy) != Read<void *>(source) ||
            Read<uint64_t>(copy + arrayLength) != count) return;
        memcpy(reinterpret_cast<void *>(copy + arrayElements), desired.data(), sizeof(desired));
    }
    void *arguments[] = {array};
    if (VoidCall(setViewRange, receiver, arguments) &&
        Read<GrassRanges>(Read<uintptr_t>(native + nativeRangesField)) == desired) {
        if (desired != current)
            rangeOverride = enabled ? RangeOverride{configurator, native, original, baseline, desired} : RangeOverride{};
        refreshLod = false;
        if (diagnosticsEnabled)
            Log(@"grass_draw_distance preset=%d previous_max=%d applied_max=%d ranges=%d,%d,%d,%d,%d,%d",
                static_cast<int>(preset), *std::max_element(current.begin(), current.end()),
                *std::max_element(desired.begin(), desired.end()),desired[0],desired[1],desired[2],
                desired[3],desired[4],desired[5]);
        SyncQuality(*profile, preset, memory);
    }
}
}
