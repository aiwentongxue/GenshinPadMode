#pragma once
// Adapted from Paimonia f75e3c2 for the verified mainland iOS 1277 client.
static NSString *StreamText(void *string) { return UI::Text(string,65536); }
static NSString *StreamName(void *object) { return UI::Text(UI::Property(object,"get_name"),128); }
#include "RegionalStreaming.hpp"
#include "GrassDistance.hpp"

namespace NativeSceneDetail {
using namespace SceneDetailPolicy;
using NativeDomainMap::Address;
using NativeDomainMap::Read;

constexpr struct RatioField {
    const char *name;
    size_t offset;
} ratioFields[]{
    {"layerLoadRatio", 0x2c},
    {"lodLevelRatio", 0x34},
    {"cityOrLayerHlodLevelRatio", 0x38},
    {"sectorHlodLevelRatio", 0x3c},
    {"layerHlodDistRatio", 0x40},
    {"cityOrSectorHlodDistRatio", 0x44},
    {"grassLayerLoadRatio", 0x68},
};
static_assert(std::size(ratioFields) == AssetRatios::Fields{}.size());

struct Bindings {
    void *profileClass, *profileType, *find, *instanceID;
    void *findInstance, *activeScene, *sceneCount, *qualityLevel;

    explicit operator bool() const { return profileType && find && instanceID; }
};

using StreamingProfileInit = void (*)(void *, const void *);
using RegionalProfilePath = void *(*)(void *, const void *);
static std::atomic<StreamingProfileInit> originalStreamingProfileInit{nullptr};
static std::atomic<RegionalProfilePath> originalRegionalProfilePath{nullptr};
static std::atomic<uint64_t> assetRevision{0};
static std::atomic<void *> lastRegionalProfile{nullptr};
static AssetDiscovery discovery;
using AssetIdentity = std::pair<int32_t, uintptr_t>;
static std::map<AssetIdentity, AssetRatios> modifiedProfiles;

static void InitStreamingProfile(void *profile, const void *method) {
    originalStreamingProfileInit.load(std::memory_order_acquire)(profile, method);
    assetRevision.fetch_add(1, std::memory_order_relaxed);
}

static void *ReadRegionalProfilePath(void *profile, const void *method) {
    if (profile != lastRegionalProfile.exchange(profile, std::memory_order_relaxed))
        assetRevision.fetch_add(1, std::memory_order_relaxed);
    return originalRegionalProfilePath.load(std::memory_order_acquire)(profile, method);
}

template<class Function>
static void ObserveAssetMethod(void *method, const uint32_t (&prefix)[4],
                               Function replacement, std::atomic<Function> &original) {
    const auto code = MethodAddress(method);
    const auto slide = gameSlide;
    if (code && RuntimeImageRange(code - slide, sizeof(prefix), false))
        BindKnown(reinterpret_cast<void *>(code), reinterpret_cast<void *>(replacement),
                                 prefix, original);
}

static void ObserveAssetLoads(void *streaming) {
    void *regional = NativeDomainMap::Class("SECTR_RatioConfigPlatformProfile");
    constexpr uint32_t initPrefix[]{0xd101c3ff, 0xa90267fa, 0xa9035ff8, 0xa90457f6};
    constexpr uint32_t pathPrefix[]{0xd10143ff, 0xa90257f6, 0xa9034ff4, 0xa9047bfd};
    ObserveAssetMethod(TypedMethod(streaming, "Init", "Void", {}), initPrefix,
                       InitStreamingProfile, originalStreamingProfileInit);
    if (regional)
        ObserveAssetMethod(TypedMethod(regional, "GetRatioConfigPathOfCurrentStreamingProfile", "String", {}),
                           pathPrefix, ReadRegionalProfilePath, originalRegionalProfilePath);
    if (diagnosticsEnabled)
        Log(@"scene_detail observes_loads streaming=%d regional=%d", originalStreamingProfileInit.load() != nullptr,
            originalRegionalProfilePath.load() != nullptr);
}

static Bindings Resolve() {

    void *profile = NativeDomainMap::Class("SECTR_StreamingProfile");
    if (!profile) return {};
    for (const auto &field : ratioFields)
        if (!HasManagedField(profile, field.name, field.offset, "Single")) return {};
    auto *resources = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Resources");
    auto *object = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Object");
    auto *manager = FindClass("UnityEngine.CoreModule.dll", "UnityEngine.SceneManagement", "SceneManager");
    auto *quality = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "QualitySettings");
    const Bindings bindings{profile, TypeObject("Assembly-CSharp.dll", "", "SECTR_StreamingProfile"),
        FindTypeArgumentMethod(resources, "FindObjectsOfTypeAll"),
        object ? TypedMethod(object, "GetInstanceID", "Int32", {}) : nullptr,
        object ? TypedMethod(object, "FindObjectFromInstanceID", "Object", {"Int32"}) : nullptr,
        manager ? TypedMethod(manager, "GetActiveScene", "Scene", {}) : nullptr,
        manager ? TypedMethod(manager, "get_sceneCount", "Int32", {}) : nullptr,
        quality ? TypedMethod(quality, "GetQualityLevel", "Int32", {}) : nullptr};
    if (bindings) ObserveAssetLoads(profile);
    return bindings;
}

static Bindings &SceneBindings() {
    static Bindings bindings;
    if (!bindings && NativeDomainMap::HasDrawable() && UIOwner()) bindings = Resolve();
    return bindings;
}

static bool IsMobileProfile(NSString *name) {
    return [@[@"iOSDefault", @"iOSDefault_VeryLow", @"iOSDefault_Low", @"iOSDefault_Middle",
              @"iOSDefault_High", @"iOSDefault_VeryHigh"] containsObject:name ?: @""];
}

static AssetRatios::Fields ReadRatios(uintptr_t object) {
    AssetRatios::Fields result;
    for (size_t i = 0; i < result.size(); ++i) result[i] = Read<float>(object + ratioFields[i].offset);
    return result;
}

static bool ValidRatios(const AssetRatios::Fields &current) {
    return current[0] > 0 &&
        std::all_of(current.begin(), current.end(), [](float value) { return std::isfinite(value); });
}

static void ApplyRatios(uintptr_t object, AssetRatios &state, const AssetRatios::Fields &current, Preset preset) {
    const auto desired = state.Update(current, preset);
    if (desired == current) return;
    for (size_t field = 0; field < desired.size(); ++field) {
        if (current[field] != desired[field])
            *reinterpret_cast<float *>(object + ratioFields[field].offset) = desired[field];
    }
    if (diagnosticsEnabled)
        Log(@"scene_detail profile=%@ preset=%d load=%.2f lod=%.2f city=%.2f sector=%.2f "
            @"layer_distance=%.2f sector_distance=%.2f grass=%.2f",
            StreamName(reinterpret_cast<void *>(object)), static_cast<int>(preset),
            desired[0], desired[1], desired[2], desired[3], desired[4], desired[5], desired[6]);
}

static bool SyncProfiles(Preset preset) {
    const auto &bindings = SceneBindings();
    if (!bindings) return false;
    void *arguments[] = {bindings.profileType};
    const auto array = reinterpret_cast<uintptr_t>(Call(bindings.find, nullptr, arguments));
    const auto count = Read<uint64_t>(array + 0x18);
    if (!array || count > 256) return false;
    decltype(modifiedProfiles) currentProfiles;
    unsigned matched = 0;
    for (uint64_t i = 0; i < count; ++i) {
        const auto object = Read<uintptr_t>(array + 0x20 + i * sizeof(uintptr_t));
        if (Read<void *>(object) != bindings.profileClass) continue;
        void *profile = reinterpret_cast<void *>(object);
        NSString *name = StreamName(profile);
        if (!IsMobileProfile(name)) continue;
        const auto instance = static_cast<int32_t>(NativeDomainMap::UInt(
            Call(bindings.instanceID, profile)));
        if (!instance) continue;
        const auto current = ReadRatios(object);
        if (!ValidRatios(current)) continue;
        ++matched;
        const auto key = std::make_pair(instance, object);
        const auto previous = modifiedProfiles.find(key);
        if (preset == Preset::native && previous == modifiedProfiles.end()) continue;
        auto state = previous == modifiedProfiles.end() ? AssetRatios(current) : previous->second;
        ApplyRatios(object, state, current, preset);
        if (preset != Preset::native) currentProfiles.emplace(key, state);
    }
    modifiedProfiles.swap(currentProfiles);
    return matched > 0;
}

// These region assets map platform profiles to separate streamer
// configurations. Changing the root profile alone still selects the mobile
// asset in the underwater portions of Fontaine.
struct RegionChange {
    NSArray *baseline;
    NSArray *applied;
};
static std::map<AssetIdentity, RegionChange> changedRegions;

static NSDictionary *ReadRegion(void *method, void *object) {
    void *arguments[] = {object};
    NSString *json = StreamText(Call(method, nullptr, arguments));
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length || data.length > 65536) return nil;
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
}

static bool WriteRegion(void *method, void *object, NSArray *rows) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"ratioConfigList": rows} options:0 error:nullptr];
    NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!json) return false;
    void *text = UI::String(json.UTF8String);
    if (!text) return false;
    void *arguments[] = {text, object};
    return VoidCall(method, nullptr, arguments);
}

static NSArray *RegionalRows(NSArray *baseline, Preset preset) {
    if (preset == Preset::native) return baseline;
    NSArray *names = @[@"", @"PC_Middle", @"PC_High", @"PC_VeryHigh"];
    NSString *platform = names[static_cast<size_t>(preset)];
    NSString *path = nil;
    NSString *backlist = nil;
    for (id row in baseline) {
        if (![row isKindOfClass:NSDictionary.class]) return baseline;
        if (![row[@"platformName"] isEqual:platform]) continue;
        if (![row[@"ratioConfigName"] isKindOfClass:NSString.class] ||
            ![row[@"ratioConfigNameBacklist"] isKindOfClass:NSString.class]) return baseline;
        path = row[@"ratioConfigName"];
        backlist = row[@"ratioConfigNameBacklist"];
    }
    if (![path isEqualToString:@"FD_Underwater_PC_Vd"]) return baseline;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:baseline.count];
    for (NSDictionary *row in baseline) {
        id name = row[@"platformName"];
        if ([name isKindOfClass:NSString.class] && IsMobileProfile(name) &&
            [row[@"ratioConfigName"] isEqual:@"FD_Underwater_Mobile_Vd"]) {
            NSMutableDictionary *replacement = [row mutableCopy];
            replacement[@"ratioConfigName"] = path;
            replacement[@"ratioConfigNameBacklist"] = backlist;
            [result addObject:replacement];
        } else {
            [result addObject:row];
        }
    }
    return result;
}

static void SyncRegionalProfiles(Preset preset) {
    if (preset == Preset::native && changedRegions.empty()) return;
    const auto &bindings = SceneBindings();
    if (!bindings) return;

    static auto *cls = NativeDomainMap::Class("SECTR_RatioConfigPlatformProfile");
    static auto *type = TypeObject("Assembly-CSharp.dll", "", "SECTR_RatioConfigPlatformProfile");
    static auto *json = FindClass("UnityEngine.JSONSerializeModule.dll", "UnityEngine", "JsonUtility");
    static auto *toJSON = json ? TypedMethod(json, "ToJson", "String", {"Object"}) : nullptr;
    static auto *overwrite = json ? TypedMethod(json, "FromJsonOverwrite", "Void", {"String", "Object"}) : nullptr;
    static auto *path = cls ? TypedMethod(cls, "GetRatioConfigPathOfCurrentStreamingProfile", "String", {}) : nullptr;
    if (!cls || !type || !toJSON || !overwrite || !path) return;

    void *arguments[] = {type};
    const auto array = reinterpret_cast<uintptr_t>(Call(bindings.find, nullptr, arguments));
    const auto count = Read<uint64_t>(array + 0x18);
    if (!array || count > 256) return;
    decltype(changedRegions) currentRegions;
    for (uint64_t i = 0; i < count; ++i) {
        const auto address = Read<uintptr_t>(array + 0x20 + i * sizeof(uintptr_t));
        if (Read<void *>(address) != cls) continue;
        void *object = reinterpret_cast<void *>(address);
        NSString *name = StreamName(object);
        if (![name hasPrefix:@"FD_Underwater_"] && ![name hasPrefix:@"FD42_Underwater_"]) continue;
        const auto instance = static_cast<int32_t>(NativeDomainMap::UInt(Call(bindings.instanceID, object)));
        if (!instance) continue;
        const auto key = std::make_pair(instance, address);
        const auto saved = changedRegions.find(key);
        if (preset == Preset::native && saved == changedRegions.end()) continue;
        NSArray *rows = ReadRegion(toJSON, object)[@"ratioConfigList"];
        if (![rows isKindOfClass:NSArray.class] || rows.count > 32) {
            if (saved != changedRegions.end()) currentRegions.emplace(key, saved->second);
            continue;
        }
        NSArray *baseline = saved != changedRegions.end() && [rows isEqual:saved->second.applied]
            ? saved->second.baseline : rows;
        NSArray *wanted = RegionalRows(baseline, preset);
        if (![wanted isEqual:rows]) {
            if (!WriteRegion(overwrite, object, wanted)) {
                if (saved != changedRegions.end()) currentRegions.emplace(key, saved->second);
                continue;
            }
            NSString *config = StreamText(Call(path, object));
            if (!NativeFontaineStreaming::Reload(object, config) && WriteRegion(overwrite, object, rows)) {
                NSString *previous = StreamText(Call(path, object));
                NativeFontaineStreaming::Reload(object, previous, true);
                if (saved != changedRegions.end()) currentRegions.emplace(key, saved->second);
                continue;
            }
            if (diagnosticsEnabled)
                Log(@"scene_detail underwater=%@ preset=%d active_config=%@", name, static_cast<int>(preset), config);
        }
        if (![wanted isEqual:baseline]) currentRegions.emplace(key, RegionChange{baseline, wanted});
    }
    changedRegions.swap(currentRegions);
}

static SceneAssets CurrentSceneAssets(const Bindings &bindings) {
    if (!bindings.activeScene || !bindings.sceneCount || !bindings.qualityLevel) return {};

    void *scene = Call(bindings.activeScene, nullptr);
    void *count = Call(bindings.sceneCount, nullptr);
    void *quality = Call(bindings.qualityLevel, nullptr);
    if (!scene || !count || !quality) return {};
    // Unity boxes Scene with its Int32 handle after the object header.
    return {static_cast<int32_t>(NativeDomainMap::UInt(scene)),
        static_cast<int32_t>(NativeDomainMap::UInt(count)), static_cast<int32_t>(NativeDomainMap::UInt(quality)),
        assetRevision.load(std::memory_order_relaxed)};
}

static bool IsAssetLoaded(const Bindings &bindings, const AssetIdentity &identity) {
    int32_t instance = identity.first;
    void *arguments[] = {&instance};
    return reinterpret_cast<uintptr_t>(Call(bindings.findInstance, nullptr, arguments)) == identity.second;
}

static bool RefreshLoadedProfiles(const Bindings &bindings, Preset preset) {
    if (!bindings.findInstance || modifiedProfiles.empty()) return false;
    for (const auto &[identity, change] : changedRegions)
        if (!IsAssetLoaded(bindings, identity)) return false;
    for (auto &[identity, state] : modifiedProfiles) {
        if (!IsAssetLoaded(bindings, identity) || Read<void *>(identity.second) != bindings.profileClass) return false;
        const auto current = ReadRatios(identity.second);
        if (!ValidRatios(current)) return false;
        ApplyRatios(identity.second, state, current, preset);
    }
    return true;
}

// Streaming profiles control the asset budget. Control the live world
// camera separately. Never dereference a saved camera after a scene change.
static std::map<AssetIdentity,CameraRange> ranges;
static void SyncCamera(Preset preset) {
    if (preset==Preset::native && ranges.empty()) return;
    auto camera=MainCamera();
    if (!IsWorldCamera(camera)) return;
    const auto &bindings=SceneBindings();
    if (!bindings.instanceID) return;
    const auto identity=std::make_pair(int32_t(NativeDomainMap::UInt(Call(bindings.instanceID,camera))),
                                       reinterpret_cast<uintptr_t>(camera));
    if (diagnosticsEnabled && !identity.first) {
        static bool reported=false;
        if (!reported) Log(@"scene_camera missing identity");
        reported=true;
    }
    if (!identity.first || (preset==Preset::native && !ranges.count(identity))) return;
    static auto type=FindClass("UnityEngine.CoreModule.dll","UnityEngine","Camera");
    static auto get=TypedMethod(type,"get_viewDistanceRatio","Single",{});
    static auto set=TypedMethod(type,"set_viewDistanceRatio","Void",{"Single"});
    auto read=[&]() {
        void *box=Call(get,camera);
        return HasType(box,"Single") ? UI::Read<float>(box,16) : 0.f;
    };
    if (!get || !set) {
        if (diagnosticsEnabled) {
            static bool reported=false;
            if (!reported) Log(@"scene_camera range unavailable get=%d set=%d",get!=nullptr,set!=nullptr);
            reported=true;
        }
        return;
    }
    float current=read();
    if (diagnosticsEnabled) {
        static int last=-1;
        if (last!=int(preset)) {
            last=int(preset);
            auto quality=FindClass("UnityEngine.CoreModule.dll","UnityEngine","QualitySettings");
            auto distance=Call(TypedMethod(quality,"get_shaderLODDistance","Single",{}),nullptr);
            auto stats=Call(TypedMethod(type,"get_TreeLeavesStatsEnable","Boolean",{}),camera);
            Log(@"scene_camera probe preset=%d range=%.4f shaderLOD=%.3f stats=%d",last,current,
                HasType(distance,"Single") ? UI::Read<float>(distance,16) : -1.f,
                HasType(stats,"Boolean") ? (int)UI::Read<uint8_t>(stats,16) : -1);
        }
    }
    if (!(current>0 && std::isfinite(current))) return;
    CameraRange &state=ranges[identity];
    float next=state.target(current,preset);
    if (!CameraRange::equal(current,next)) {
        void *args[]={&next};
        if (!VoidCall(set,camera,args)) {
            if (diagnosticsEnabled) {
                static bool reported=false;
                if (!reported) Log(@"scene_camera rejected %.3f",next);
                reported=true;
            }
            if (!state.applied) ranges.erase(identity);
            return;
        }
        auto observed=read();
        state.readBack(observed);
        if (diagnosticsEnabled)
            Log(@"scene_camera preset=%d native=%.3f previous=%.3f requested=%.3f observed=%.3f",
                int(preset),state.original,current,next,observed);
    }
    if (!state.applied) ranges.erase(identity);
}
static void NoteProfileScan(const Bindings &bindings) {
    discovery.DidScan(CurrentSceneAssets(bindings),CACurrentMediaTime(),
                      bindings.findInstance && originalStreamingProfileInit.load() && originalRegionalProfilePath.load());
}
static Preset active;
static double verifyAfter;
static NSString *const trialKey=@"GPM.Detail.Unconfirmed";

static bool Ready() {
    return bool(SceneBindings());
}
static void Restore() {
    if (!modifiedProfiles.empty()) SyncProfiles(Preset::native);
    SyncRegionalProfiles(Preset::native);
    NativeGrassDrawDistance::Sync(Preset::native,0);
    SyncCamera(Preset::native);
}
static bool Apply(int index) {
    auto wanted=static_cast<Preset>(index);
    if (wanted==Preset::native) {
        active=wanted;
        Restore();
        [NSUserDefaults.standardUserDefaults removeObjectForKey:trialKey];
        verifyAfter=0;
        return true;
    }
    if (!Ready() || !IsWorldCamera(MainCamera()) || !Admit(wanted,os_proc_available_memory())) return false;
    [NSUserDefaults.standardUserDefaults setInteger:index forKey:trialKey];
    if (!SyncProfiles(wanted)) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:trialKey];
        return false;
    }
    active=wanted;
    verifyAfter=CACurrentMediaTime()+12;
    SyncRegionalProfiles(active);
    NoteProfileScan(SceneBindings());
    NativeGrassDrawDistance::Sync(active,NSProcessInfo.processInfo.physicalMemory);
    SyncCamera(active);
    return true;
}

static void PressureWarning() {
    if (active==Preset::native) return;
    Log(@"scene_detail restored after memory warning");
    SetOption(Option::SceneDetail,0);
}
static void Start() {
    if ([NSUserDefaults.standardUserDefaults integerForKey:trialKey]) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"GPM.Mobile.SceneDetail"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:trialKey];
        Log(@"scene_detail previous selection unconfirmed; restored native");
    }
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) { PressureWarning(); }];
}
static void Tick() {
    static bool installed;
    if (!installed && Ready()) {
        installed=true;
        NativeGrassDrawDistance::InstallLod();
        NativeFontaineStreaming::Install();
    }
    if (active==Preset::native) {
        if (!ranges.empty() || !modifiedProfiles.empty() || !changedRegions.empty() || NativeGrassDrawDistance::NeedsRestore()) Restore();
        return;
    }
    if (Pressure(os_proc_available_memory())) { PressureWarning(); return; }
    const auto &bindings=SceneBindings();
    if (!bindings || !IsWorldCamera(MainCamera())) return;
    const auto scene=CurrentSceneAssets(bindings);
    const auto now=CACurrentMediaTime();
    if (discovery.NeedsScan(scene,now) || (bindings.findInstance && !RefreshLoadedProfiles(bindings,active))) {
        if (!SyncProfiles(active)) return;
        SyncRegionalProfiles(active);
        NoteProfileScan(bindings);
        if (diagnosticsEnabled) Log(@"scene_detail active=%d profiles=%zu scan_ms=%.2f",int(active),
                                    modifiedProfiles.size(),(CACurrentMediaTime()-now)*1000);
    }
    NativeGrassDrawDistance::Sync(active,NSProcessInfo.processInfo.physicalMemory);
    SyncCamera(active);
    if (verifyAfter && now>=verifyAfter && !modifiedProfiles.empty()) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:trialKey];
        verifyAfter=0;
    }
}
}
