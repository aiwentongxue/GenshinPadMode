#pragma once
// Adapted from Paimonia f75e3c2, scoped to the validated iOS 1277 layout.

namespace NativeDomainMap {

// Validate the item action and map preview against the same scene.
struct Profile {
    uintptr_t moduleTable, sourceAction, findDungeon, dungeonScene, allocateContext;
    uintptr_t mapPoints, mapUnlocked, showMap, constructContext;
    size_t sceneModule, currentScene, sessionModule, dungeonRecord, dungeonID, worldMapModule, uiModule;
    uint32_t mapPointsBranch, findDungeonBranch, allocateContextBranch;
    uint32_t dungeonScenePrefix[5];
};
static constexpr Profile mainland73{
    0x116166d50, 0x10213bf94, 0x107d4bee4, 0x101b2b00c, 0x107d704f4,
    0x106572b9c, 0x10656a234, 0x1076696a4, 0x1081c7848,
    0x93b0, 0x228, 0xb290, 0x48, 0x2c, 0x9370, 0x9010,
    0x9510dae5, 0x15f6bafa, 0x15d5fcd7,
    {0xf9401008, 0xb4000088, 0xb9407100, 0x2a0003e0, 0x15809efd}
};
static constexpr uint32_t sourcePrefix73[] = {0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
static constexpr uint32_t teyvatScene = 3;

using SourceAction = void (*)(void *, uint32_t, void *);
static std::atomic<SourceAction> originalSource{nullptr};

template <class T>
static T Read(uintptr_t address) {
    T value{};
    vm_size_t received = 0;
    if (!address || vm_read_overwrite(mach_task_self(), address, sizeof(value),
            reinterpret_cast<vm_address_t>(&value), &received) != KERN_SUCCESS ||
        received != sizeof(value)) return {};
    return value;
}

static uintptr_t Address(uintptr_t address, size_t length = 4) {
    return reinterpret_cast<uintptr_t>(RuntimeImageRange(address, length, false));
}

static void *Class(const char *name) {
    return FindClass("Assembly-CSharp.dll", "", name);
}

static uintptr_t Module(uintptr_t table, uintptr_t offset, const char *name) {
    const auto object = Read<uintptr_t>(table + offset);
    const auto type = Class(name);
    return type && Read<void *>(object) == type ? object : 0;
}

static void *Method(void *type, const char *name, const char *result,
                    std::initializer_list<const char *> arguments, uintptr_t address) {
    const auto method = type ? TypedMethod(type, name, result, arguments) : nullptr;
    return method && MethodAddress(method) == Address(address) ? method : nullptr;
}

static uint32_t UInt(void *box) {
    return box ? Read<uint32_t>(reinterpret_cast<uintptr_t>(box) + 16) : 0;
}

static bool True(void *box) {
    return box && Read<uint8_t>(reinterpret_cast<uintptr_t>(box) + 16) == 1;
}

static const Profile *SceneProfile() {
    return (Mainland73() ? &mainland73 : nullptr);
}

static const char *MapPageName() { return "KHFBDBNAIDJ"; }
static const char *SceneClassName() { return "EHHKFENGJFD"; }

static const Profile *VerifiedProfile() {
    static const Profile *verified = []() -> const Profile * {
        const auto *profile = SceneProfile();
        if (!profile) return nullptr;
        const auto source = Address(profile->sourceAction, sizeof(sourcePrefix73));
        const auto dungeonScene = Address(profile->dungeonScene, sizeof(profile->dungeonScenePrefix));
        if (!source || !dungeonScene ||
            !EntryMatches(profile->sourceAction,sourcePrefix73,sizeof(sourcePrefix73)) ||
            memcmp(reinterpret_cast<const void *>(dungeonScene), profile->dungeonScenePrefix, sizeof(profile->dungeonScenePrefix)) ||
            Read<uint32_t>(Address(profile->sourceAction + (0x74))) != profile->mapPointsBranch ||
            Read<uint32_t>(Address(profile->findDungeon)) != profile->findDungeonBranch ||
            Read<uint32_t>(Address(profile->allocateContext)) != profile->allocateContextBranch) return nullptr;
        return profile;
    }();
    return verified;
}

static bool HasDrawable() {
    return Mainland73() && InputReady() && GameRenderView() && NSThread.isMainThread;
}

static uintptr_t ModuleTable(const Profile &profile) {
    return Read<uintptr_t>(reinterpret_cast<uintptr_t>(
        RuntimeImageRange(profile.moduleTable, sizeof(uintptr_t), true)));
}

static uint32_t CurrentScene(const Profile &profile, uintptr_t table) {
    if (!table) return 0;
    const auto sceneOwner = Module(table, profile.sceneModule, SceneClassName());
    if (!sceneOwner) return 0;
    // Smart reflections use only the scene ID. A change to the handbook
    // action must not disable scene detection or make us guess a scene.
    static void *verifiedType;
    void *type = Read<void *>(sceneOwner);
    if (!type) return 0;
    if (type != verifiedType) {
        if (!HasManagedField(type, "GDBMJIEEMLN", profile.currentScene, "UInt32")) return 0;
        verifiedType = type;
    }
    return Read<uint32_t>(sceneOwner + profile.currentScene);
}

static bool InDomain(const Profile &profile, uintptr_t table) {
    const auto scene = CurrentScene(profile, table);
    if (!scene || scene == teyvatScene) return false;

    // The dungeon record can persist after leaving. Compare its configured
    // scene with the actual scene before opening the handbook map preview.
    const auto session = Module(table, profile.sessionModule, "CEPKDLJFHFL");
    const auto record = session ? Read<uintptr_t>(session + profile.dungeonRecord) : 0;
    if (Mainland73() && (!record || Read<void *>(record) != Class("NKNECHCCKNN") ||
        !HasManagedField(Read<void *>(record), "OLIGGHKMMKJ", profile.dungeonID, "UInt32"))) return false;
    const auto dungeonID = record ? Read<uint32_t>(record + profile.dungeonID) : 0;
    if (!dungeonID) return false;
    const auto findDungeon = reinterpret_cast<void *(*)(uint32_t, void *)>(Address(profile.findDungeon));
    const auto readDungeonScene = reinterpret_cast<uint32_t (*)(void *)>(Address(profile.dungeonScene));
    void *config = findDungeon(dungeonID, nullptr);
    const auto configClass = Class("DKEFBAGJAIO");
    if (!configClass || Read<void *>(reinterpret_cast<uintptr_t>(config)) != configClass) return false;
    const auto configuredScene = readDungeonScene(config);
    if (diagnosticsEnabled) Log(@"domain_map_scene current=%u configured=%u", scene, configuredScene);
    return configuredScene == scene;
}

static bool Preview(const Profile &profile, uint32_t difficulty) {
    const auto table = ModuleTable(profile);
    if (!table || !InDomain(profile, table)) {
        if (diagnosticsEnabled) Log(@"domain map scene validation failed table=%d",table!=0);
        return false;
    }
    const auto worldMap = Module(table, profile.worldMapModule, "HIBDEMNDBOP");
    const auto dispatcher = Module(table, profile.uiModule, GameNames().uiOwner);
    if (!worldMap || !dispatcher) return false;

    const auto mapType = Read<void *>(worldMap);
    const auto points = Method(mapType, "GHDFDNJPHML", "List`1", {"UInt32"}, profile.mapPoints);
    const auto unlocked = Method(mapType, "DOMDLDKPILF", "Boolean", {"UInt32", "UInt32"}, profile.mapUnlocked);
    const auto showMap = Method(Read<void *>(dispatcher), "LIFLJLJAFDA", "Boolean",
        {"DPFJEKBHBOK", "Boolean", "JHHCLCHHGPC"}, profile.showMap);
    void *contextType = Class(MapPageName());
    const auto construct = Method(contextType, ".ctor", "Void",
        {"UInt32", "NPJLNDNNALO", "Boolean", "Single", "Boolean"}, profile.constructContext);
    if (!points || !unlocked || !showMap || !construct) return false;

    void *pointArguments[] = {&difficulty};
    void *matches = Call(points, reinterpret_cast<void *>(worldMap), pointArguments);
    if (UInt(UI::Property(matches, "get_Count")) != 1) return false;
    int32_t index = 0;
    void *indexArguments[] = {&index};
    const auto item = TypedMethod(*static_cast<void **>(matches), "get_Item", "UInt32", {"Int32"});
    uint32_t point = UInt(Call(item, matches, indexArguments));
    uint32_t scene = teyvatScene;
    void *permissionArguments[] = {&scene, &point};
    if (!point || !True(Call(unlocked, reinterpret_cast<void *>(worldMap), permissionArguments))) return false;

    // Use the same UI context as the Adventurer Handbook's map button.
    const auto allocate = reinterpret_cast<void *(*)(void *)>(Address(profile.allocateContext));
    void *context = allocate(contextType);
    if (!context || *static_cast<void **>(context) != contextType) return false;
    int32_t markKind = 1;
    bool selectMark = true;
    float zoom = 0.0f;
    bool focusPlayer = false;
    void *contextArguments[] = {&point, &markKind, &selectMark, &zoom, &focusPlayer};
    if (!VoidCall(construct, context, contextArguments)) return false;
    bool openFromPage = true;
    int32_t transition = 0;
    void *showArguments[] = {context, &openFromPage, &transition};
    return True(Call(showMap, reinterpret_cast<void *>(dispatcher), showArguments));
}

static void HandleSource(void *owner, uint32_t difficulty, void *method) {
    const auto *profile = VerifiedProfile();
    if (diagnosticsEnabled) Log(@"domain map target requested enabled=%d",Value(Option::DomainMap));
    if (profile && NSThread.isMainThread && Value(Option::DomainMap) && difficulty &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive && Preview(*profile, difficulty)) {
        if (diagnosticsEnabled) Log(@"domain_map_preview_opened");
        return;
    }
    if (auto source = originalSource.load(std::memory_order_acquire)) source(owner, difficulty, method);
}

static bool Install() {
    if (originalSource.load(std::memory_order_acquire)) return true;
    const auto *profile = VerifiedProfile();
    if (!NSThread.isMainThread || !profile || !HasDrawable() ||
        !Method(Class("OOECEKFNCEI"), "AGGOEAMHKBB", "Void", {"UInt32"}, profile->sourceAction)) return false;
    return BindKnown(reinterpret_cast<void *>(Address(profile->sourceAction, sizeof(sourcePrefix73))),
        reinterpret_cast<void *>(HandleSource), sourcePrefix73, originalSource);
}

}
