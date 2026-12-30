#pragma once
// Adapted from Paimonia f75e3c2, scoped to the validated iOS 1277 layout.

namespace NativePaimonFollow {
using NativeDomainMap::Address;
using NativeDomainMap::Read;

struct Profile {
    const NativeDomainMap::Profile &world;
    uintptr_t sceneActors, lookupActor, lookupContext, appear, disappear, nativeFollowCall;
    uintptr_t initializeLookup;
    size_t lookupTypeOffset, registryOffset, activeOffset, storyOffset;
    uint32_t followCall[4];
    uint32_t lookupInitialization[7];
};

static constexpr Profile mainland73{
    NativeDomainMap::mainland73, 0x108b24ca0, 0x1091d7b60, 0x1162b3bf0,
    0x106934e38, 0x106935794, 0x108eb2624, 0x112cb12ec, 0x18, 0x90, 0x14f, 0x14c,
    {0x52800081, 0x52800002, 0x52800023, 0x976a0a02},
    {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0x5295ecd3, 0x5295ecc0, 0x9718f8f1, 0x9718f8f4}
};
static constexpr uint32_t lookupPrefix[] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd};
static constexpr uint32_t appearPrefix[] = {0xd10303ff, 0x6d023bef, 0x6d0333ed, 0x6d042beb};
static constexpr uint32_t disappearPrefix[] = {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
static constexpr uint32_t paimonActor = 0x01022000;
static constexpr int followMode = 4;

static bool enabled;
static uintptr_t ownedActor, ownedRegistry;

static const Profile *VerifiedProfile() {
    static const Profile *verified = []() -> const Profile * {
        const auto *profile = (Mainland73() ? &mainland73 : nullptr);
        if (!profile) return nullptr;
        return Matches(profile->sceneActors, lookupPrefix) &&
            Matches(profile->lookupActor, lookupPrefix) &&
            Matches(profile->appear, appearPrefix) &&
            Matches(profile->disappear, disappearPrefix) &&
            Matches(profile->nativeFollowCall, profile->followCall) ? profile : nullptr;
    }();
    return verified;
}

static uintptr_t CurrentActor(const Profile &profile, uintptr_t registry) {
    if (!Read<void *>(registry + profile.registryOffset)) return 0;
    const auto slot = reinterpret_cast<uintptr_t>(RuntimeImageRange(profile.lookupContext, sizeof(void *), true));
    if (!slot) return 0;
    auto context = Read<uintptr_t>(slot);
    static bool initializationAttempted;
    if (!context && enabled && !initializationAttempted) {
        initializationAttempted = true;
        // The game's own one-time initializer makes the actor lookup available before the menu is opened.
        if (Matches(profile.initializeLookup, profile.lookupInitialization)) {
            auto initialize = reinterpret_cast<void (*)()>(Address(profile.initializeLookup));
            initialize();
            context = Read<uintptr_t>(slot);
            if (diagnosticsEnabled) Log(@"paimon_follow lookup_initialized=%d", context != 0);
        }
    }
    if (!context || context % alignof(void *)) return 0;
    const auto typeContext = Read<uintptr_t>(context + profile.lookupTypeOffset);
    if (!typeContext || typeContext % alignof(void *) || !Read<void *>(typeContext + 0x10)) return 0;
    const auto find = reinterpret_cast<void *(*)(void *, uint32_t, void *)>(Address(profile.lookupActor));
    const auto actor = reinterpret_cast<uintptr_t>(find(reinterpret_cast<void *>(registry), paimonActor,
        reinterpret_cast<void *>(context)));
    const auto actorClass = NativeDomainMap::Class("NNHABMCIOMO");
    if (!actorClass || Read<void *>(actor) != actorClass ||
        !Read<void *>(actor + 0x28) || !Read<void *>(actor + 0x138) || !Read<void *>(actor + 0x140)) return 0;
    return actor;
}

static void Tick() {
    if (!enabled && !ownedActor) {
        return;
    }
    const auto *profile = VerifiedProfile();
    if (!profile || !WorldPage()) return;
    const auto table = Read<uintptr_t>(reinterpret_cast<uintptr_t>(
        RuntimeImageRange(profile->world.moduleTable, sizeof(void *), true)));
    const auto world = table ? NativeDomainMap::Module(table, profile->world.sceneModule, NativeDomainMap::SceneClassName()) : 0;
    if (!world || Read<uint32_t>(world + profile->world.currentScene) != NativeDomainMap::teyvatScene) {
        ownedActor = ownedRegistry = 0;
        return;
    }
    const auto getActors = reinterpret_cast<void *(*)()>(Address(profile->sceneActors));
    const auto registry = reinterpret_cast<uintptr_t>(getActors());
    const auto actor = registry ? CurrentActor(*profile, registry) : 0;
    if (actor != ownedActor || registry != ownedRegistry) ownedActor = ownedRegistry = 0;
    if (!actor) return;

    // Story scenes may take ownership of the same actor. Allow the game to
    // manage its animation and lifetime while that mode is active.
    if (Read<uint8_t>(actor + profile->storyOffset)) {
        ownedActor = ownedRegistry = 0;
        return;
    }
    const bool active = Read<uint8_t>(actor + profile->activeOffset);
    auto instance = reinterpret_cast<void *>(actor);
    if (!enabled) {
        if (active && ownedActor) {
            auto disappear = reinterpret_cast<void (*)(void *, int, bool)>(Address(profile->disappear));
            disappear(instance, followMode, true);
        }
        ownedActor = ownedRegistry = 0;
    } else if (!active) {
        auto appear = reinterpret_cast<void (*)(void *, int, bool, bool)>(Address(profile->appear));
        appear(instance, followMode, false, true);
        if (Read<uint8_t>(actor + profile->activeOffset)) {
            ownedRegistry = registry;
            ownedActor = actor;
            if (diagnosticsEnabled) Log(@"paimon_follow appeared=1");
        }
    }
}

}
