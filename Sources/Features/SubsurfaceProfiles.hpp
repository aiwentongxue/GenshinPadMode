// Adapted from Paimonia f75e3c2, native_subsurface_materials.h.
#pragma once

namespace NativeSubsurfaceMaterials {
using NativeDomainMap::Read;

struct Bindings {
    void *materialClass, *materialType, *find, *hasProperty, *getFloat, *getTexture, *nativeTexture;
    int32_t profileID, enableID, mainTextureID;
};

static void *MaterialPropertyMethod(void *type,const char *key,const char *result) {
    return TypedMethod(type,key,result,{"Int32"});
}

static Bindings Resolve() {
    constexpr const char *core = "UnityEngine.CoreModule.dll";
    void *material = FindClass(core, "UnityEngine", "Material");
    void *shader = FindClass(core, "UnityEngine", "Shader");
    void *texture = FindClass(core, "UnityEngine", "Texture");
    if (!material || !shader || !texture) return {};
    void *idMethod = TypedMethod(shader, "PropertyToID", "Int32", {"String"});
    if (!idMethod) return {};
    auto propertyID = [&](const char *name) {
        void *value = UI::String(name);
        void *arguments[] = {value};
        return static_cast<int32_t>(NativeDomainMap::UInt(Call(idMethod, nullptr, arguments)));
    };
    auto *resources = FindClass(core, "UnityEngine", "Resources");
    // Use the engine's integer-ID overloads to avoid allocating managed
    // strings for every loaded material.
    auto hasProperty = MaterialPropertyMethod(material, "HasProperty", "Boolean");
    if (!hasProperty) hasProperty = TypedMethod(material, "HasPropertyImpl", "Boolean", {"Int32"});
    auto getFloat = MaterialPropertyMethod(material, "GetFloatImpl", "Single");
    if (!getFloat) getFloat = MaterialPropertyMethod(material, "GetFloat", "Single");
    auto getTexture = MaterialPropertyMethod(material, "GetTextureImpl", "Texture");
    if (!getTexture) getTexture = MaterialPropertyMethod(material, "GetTexture", "Texture");
    return {material, TypeObject(core, "UnityEngine", "Material"),
        FindTypeArgumentMethod(resources, "FindObjectsOfTypeAll"), hasProperty,
        getFloat, getTexture,
        TypedMethod(texture, "GetNativeTexturePtr", "IntPtr", {}),
        propertyID("_CustomSSSProfile"), propertyID("_EnableSSS"), propertyID("_MainTex")};
}

static void Tick() {
    static bool wasActive;
    if (!PaimoniaSubsurfaceNeedsMaterials()) {
        if (wasActive) PaimoniaPublishSubsurfaceProfiles(nullptr, nullptr, 0);
        wasActive = false;
        return;
    }
    if (!NativeDomainMap::HasDrawable() || !WorldPage() || !IsWorldCamera(MainCamera())) return;
    static Bindings bindings = Resolve();
    if (!bindings.materialType || !bindings.find || !bindings.hasProperty || !bindings.getFloat ||
        !bindings.getTexture || !bindings.nativeTexture) {
        static bool logged;
        if (diagnosticsEnabled && !logged) Log(@"subsurface_materials unavailable metadata");
        logged = true;
        return;
    }

    // A texture shared by two materials is eligible only when both use the
    // same diffusion profile. Avoid mistaking the other draw for skin.
    struct TextureUse {
        uint8_t code;
        bool ambiguous;
    };
    std::map<void *, TextureUse> assignments;
    void *arguments[] = {bindings.materialType};
    const auto array = reinterpret_cast<uintptr_t>(Call(bindings.find, nullptr, arguments));
    const auto count = Read<uint64_t>(array + 0x18);
    if (!array || count > 16000) return;
    int32_t profileID = bindings.profileID;
    int32_t enableID = bindings.enableID;
    int32_t mainTextureID = bindings.mainTextureID;
    void *profileArgument[] = {&profileID};
    void *enableArgument[] = {&enableID};
    void *textureArgument[] = {&mainTextureID};
    // All elements come from this live, bounded Material query. Consume
    // them synchronously on the Unity thread. Don't retain managed pointers
    // between frames or issue three mach_vm_read calls for every material.
    auto materials = reinterpret_cast<void *const *>(array + 0x20);
    auto hasProperty = [&](void *material, void **arguments) {
        const auto box = static_cast<const uint8_t *>(Call(bindings.hasProperty, material, arguments));
        return box && box[16] == 1;
    };
    for (uint64_t i = 0; i < count; ++i) {
        void *material = materials[i];
        if (!material || *static_cast<void *const *>(material) != bindings.materialClass) continue;
        if (!hasProperty(material, profileArgument) || !hasProperty(material, textureArgument)) continue;
        const auto box = reinterpret_cast<uintptr_t>(Call(bindings.getFloat, material, profileArgument));
        float value = box ? Read<float>(box + 16) : 0;
        if (!std::isfinite(value) || value < 0 || value > 15 || floorf(value) != value) continue;
        if (value > 0 && hasProperty(material, enableArgument)) {
            const auto enabled = reinterpret_cast<uintptr_t>(Call(bindings.getFloat, material, enableArgument));
            const float flag = enabled ? Read<float>(enabled + 16) : 0;
            if (!std::isfinite(flag) || flag <= 0.5f) value = 0;
        }
        void *texture = Call(bindings.getTexture, material, textureArgument);
        if (!texture) continue;
        const auto code = static_cast<uint8_t>(value);
        auto [it, inserted] = assignments.emplace(texture, TextureUse{code, false});
        if (!inserted && it->second.code != code) it->second.ambiguous = true;
    }

    std::vector<const void *> textures;
    std::vector<uint8_t> codes;
    for (const auto &[texture, use] : assignments) {
        if (use.ambiguous || !use.code) continue;
        const auto box = reinterpret_cast<uintptr_t>(Call(bindings.nativeTexture, texture));
        const auto metal = box ? Read<const void *>(box + 16) : nullptr;
        if (!metal) continue;
        textures.push_back(metal);
        codes.push_back(use.code);
        if (codes.size() == 128) break;
    }
    PaimoniaPublishSubsurfaceProfiles(textures.data(), codes.data(), codes.size());
    if (diagnosticsEnabled) {
        static size_t previous = SIZE_MAX;
        if (previous != codes.size()) Log(@"subsurface_materials eligible=%zu scanned=%llu", codes.size(), count);
        previous = codes.size();
    }
    wasActive = true;
}

// An NSTimer can fire inside Unity's nested display-link wait. Asking
// GetNativeTexturePtr to synchronise with the render thread there can stall
// the entire game. Do the lookup in the engine's own frame callback instead.
static CFTimeInterval nextScan;

static void Install() {
    nextScan = CACurrentMediaTime() + 5;
}

static void BeforeCanvas() {
    if (!NSThread.isMainThread || nextScan == 0) return;
    const auto now = CACurrentMediaTime();
    if (now < nextScan) return;
    nextScan = now + 5;
    Tick();
}
}
