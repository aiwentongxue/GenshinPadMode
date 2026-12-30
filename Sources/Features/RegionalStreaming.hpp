#pragma once
// Adapted from Paimonia f75e3c2 for the verified mainland iOS 1277 client.

namespace NativeFontaineStreaming {
using NativeDomainMap::Address;
using NativeDomainMap::Read;

struct Layout {
    uintptr_t loader, configStore, platformRead;
    uint32_t clearConfig, storeConfig, loadPlatform, callGetPath;
    size_t platformOffset, configOffset;
};

// The loader releases and reacquires the game's resource reference. The two
// clients keep the selected ratio asset and its platform table in different fields.
static constexpr Layout mainland73{0x103fffa50, 0x103fffb80, 0x1040002e8,
    0xf9002a7f, 0xf9002a60, 0xf9403660, 0x9748eee7, 0x68, 0x50};

using Loader = void (*)(void *);
static std::atomic<Loader> originalLoader{nullptr};
static const Layout *layout;
static std::map<void *, uintptr_t> owners;

struct WeakHandles {
    void *type, *allocate, *getTarget, *release;
    explicit operator bool() const { return allocate && getTarget && release; }
};

static const WeakHandles &Handles() {
    static const WeakHandles handles = [] {
        void *type = FindClass("mscorlib.dll", "System.Runtime.InteropServices", "GCHandle");
        if (!type) return WeakHandles{};

        return WeakHandles{type, TypedMethod(type, "Alloc", "GCHandle", {"Object", "GCHandleType"}),
            TypedMethod(type, "get_Target", "Object", {}), TypedMethod(type, "Free", "Void", {})};
    }();
    return handles;
}

static NSString *ConfigName(void *owner) {
    const auto object = Read<uintptr_t>(reinterpret_cast<uintptr_t>(owner) + layout->configOffset);
    void *type = Read<void *>(object);
    if (!type || strcmp(ClassName(type), "SECTR_StreamingProfileRatioConfig")) return nil;
    return StreamName(reinterpret_cast<void *>(object));
}

static bool IsFontaineRatio(NSString *name) {
    return [name isEqualToString:@"FD_Underwater_Mobile_Vd"] || [name isEqualToString:@"FD_Underwater_PC_Vd"];
}

static void *PlatformProfile(void *owner) {
    return Read<void *>(reinterpret_cast<uintptr_t>(owner) + layout->platformOffset);
}

static void *Target(uintptr_t handle) {
    return Call(Handles().getTarget, &handle);
}

static auto Forget(std::map<void *, uintptr_t>::iterator entry) {
    uintptr_t handle = entry->second;
    VoidCall(Handles().release, &handle);
    return owners.erase(entry);
}

static void ObserveLoad(void *owner) {
    originalLoader.load(std::memory_order_acquire)(owner);
    if (!NSThread.isMainThread || !owner) return;
    void *profile = PlatformProfile(owner);
    void *type = Read<void *>(reinterpret_cast<uintptr_t>(profile));
    if (!type || strcmp(ClassName(type), "SECTR_RatioConfigPlatformProfile")) return;
    NSString *name = ConfigName(owner);
    if (!IsFontaineRatio(name) || !Handles()) return;

    if (auto entry = owners.find(owner); entry != owners.end()) {
        if (Target(entry->second) == owner) return;
        Forget(entry);
    }
    // Streaming owners are managed objects, so keep weak handles across scene changes.
    constexpr size_t maxOwners = 32;
    if (owners.size() >= maxOwners) {
        for (auto entry = owners.begin(); entry != owners.end();) {
            if (!Target(entry->second)) entry = Forget(entry);
            else ++entry;
        }
        if (owners.size() >= maxOwners) return;
    }
    uint32_t weak = 0; // System.Runtime.InteropServices.GCHandleType.Weak
    void *arguments[] = {owner, &weak};
    const auto boxed = reinterpret_cast<uintptr_t>(Call(Handles().allocate, nullptr, arguments));
    if (Read<void *>(boxed) != Handles().type) return;
    const auto handle = Read<uintptr_t>(boxed + 16);
    if (!handle) return;
    owners.emplace(owner, handle);
    if (diagnosticsEnabled) Log(@"scene_detail underwater_config_observed asset=%@", name);
}

static void Install() {
    const auto *candidate = (Mainland73() ? &mainland73 : nullptr);
    if (!candidate) return;
    constexpr uint32_t prefix[]{0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
    const auto target = Address(candidate->loader, sizeof(prefix));
    if (!target || Read<uint32_t>(Address(candidate->loader + 0x4c)) != candidate->clearConfig ||
        Read<uint32_t>(Address(candidate->configStore)) != candidate->storeConfig ||
        Read<uint32_t>(Address(candidate->platformRead)) != candidate->loadPlatform ||
        Read<uint32_t>(Address(candidate->platformRead + 8)) != candidate->callGetPath) return;
    layout = candidate;
    const bool installed = BindKnown(reinterpret_cast<void *>(target),
        reinterpret_cast<void *>(ObserveLoad), prefix, originalLoader);
    if (diagnosticsEnabled) Log(@"scene_detail underwater_loader installed=%d", installed);
}

static bool Reload(void *profile, NSString *wanted, bool restoring = false) {
    const auto load = originalLoader.load(std::memory_order_acquire);
    if (!load || !IsFontaineRatio(wanted)) return true;
    bool loaded = true;
    for (auto entry = owners.begin(); entry != owners.end();) {
        void *owner = Target(entry->second);
        if (owner != entry->first) {
            entry = Forget(entry);
            continue;
        }
        if (PlatformProfile(owner) != profile) {
            ++entry;
            continue;
        }
        NSString *current = ConfigName(owner);
        if (!IsFontaineRatio(current) && !(restoring && !current)) {
            entry = Forget(entry);
            continue;
        }
        if (![current isEqualToString:wanted]) {
            load(owner);
            NSString *actual = ConfigName(owner);
            loaded &= [actual isEqualToString:wanted];
            if (diagnosticsEnabled)
                Log(@"scene_detail underwater_config_reloaded requested=%@ asset=%@", wanted, actual);
        }
        ++entry;
    }
    return loaded;
}
}
