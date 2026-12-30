// Adapted from Paimonia f75e3c2, WideAngleRuntime.h and VolumetricLights.h.
simd_float4 SceneLightValue(void *getter, void *receiver, const char *type, size_t size) {
    void *box = getter ? Call(getter, receiver) : nullptr;
    simd_float4 value{};
    if (strcmp(ClassName(UI::Type(box)), type) == 0)
        memcpy(&value, static_cast<const char *>(box) + 16, size);
    return value;
}
// Called on Unity's main thread at the same cadence as the sky/ambient
// sampler. GetLights uses the engine's visible layer list, not an object
// hierarchy walk. Do not retain managed objects across samples.
static MFXFogLights ReadFogLights(simd_float3 eye) {
    struct Accessors {
        void *list, *transform, *position, *range, *color, *intensity, *forward, *angle, *active;
    };
    static const Accessors get = [] {
        void *light = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Light");
        void *transform = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Transform");
        return Accessors{FindMethod(light, "GetLights", 2), FindMethod(light, "get_transform", 0),
            FindMethod(transform, "get_position", 0), FindMethod(light, "get_range", 0), FindMethod(light, "get_color", 0),
            FindMethod(light, "get_intensity", 0), FindMethod(transform, "get_forward", 0), FindMethod(light, "get_spotAngle", 0),
            FindMethod(light, "get_isActiveAndEnabled", 0)};
    }();
    MFXFogLights result{};
    if (!get.list || !get.transform || !get.position || !get.range || !get.intensity || !get.color) return result;
    // Retain a broad pool, including lamps to the side of the current
    // camera. The renderer selects visible sources every frame, even
    // between two Unity samples.
    float weights[MFXFogCandidateCount]{};
    for (int kind : {0, 2}) { // Unity LightType.Spot / Point. The sun is in the separate environment.
        int layer = 0;
        void *arguments[] = {&kind, &layer};
        void *array = Call(get.list, nullptr, arguments);
        if (strcmp(ClassName(UI::Type(array)), "Light[]") != 0) continue;
        const auto *header = static_cast<const uintptr_t *>(array);
        if (header[2] || header[3] > 1024) continue;
        auto *entries = static_cast<void **>(array) + 4;
        for (uintptr_t i = 0; i < header[3]; ++i) {
            void *light = entries[i];
            if (strcmp(ClassName(UI::Type(light)), "Light") != 0) continue;
            void *transform = Call(get.transform, light);
            if (strcmp(ClassName(UI::Type(transform)), "Transform") != 0) continue;
            simd_float4 origin = SceneLightValue(get.position, transform, "Vector3", 12);
            const float distance = simd_distance(eye, origin.xyz);
            const bool spot = kind == 0;
            if (!(distance < 220.0f)) continue;
            const float radius = SceneLightValue(get.range, light, "Single", 4).x;
            if (!(radius >= 1.0f && radius <= 100.0f)) continue;
            const float power = SceneLightValue(get.intensity, light, "Single", 4).x;
            if (!(power > 0.02f && std::isfinite(power))) continue;
            if (get.active) {
                void *flag = Call(get.active, light);
                if (strcmp(ClassName(UI::Type(flag)), "Boolean") || !static_cast<uint8_t *>(flag)[16]) continue;
            }
            simd_float4 axis = {0, 0, 0, -1};
            if (spot) {
                const float angle = SceneLightValue(get.angle, light, "Single", 4).x;
                if (!(angle >= 1 && angle < 175)) continue;
                axis = SceneLightValue(get.forward, transform, "Vector3", 12);
                axis.w = cosf(angle * (float)(M_PI / 360));
            }
            const float weight = std::sqrt(std::min(6.f, power)) * std::min(5.f, radius) /
                (std::max(distance, 8.f) * std::max(1.f, radius / 16.f));
            if (weight <= weights[MFXFogCandidateCount - 1]) continue;
            simd_float4 color = SceneLightValue(get.color, light, "Color", 16);
            origin.w = radius;
            color.w = power;
            int j = MFXFogCandidateCount - 1;
            for (; j > 0 && weight > weights[j - 1]; --j) {
                weights[j] = weights[j - 1];
                result.sources[j] = result.sources[j - 1];
            }
            result.sources[j] = {origin, axis, color};
            weights[j] = weight;
        }
    }
    return result;
}
void PublishLightingEnvironment(const float *view) {
    const bool fog = PaimoniaVolumetricFogState()==1;
    if (!fog && PaimoniaGlobalIlluminationState()!=1) return;
    static bool sampledFog;
    static void *sampledCamera;
    static simd_float3 sampledPosition;
    static CFTimeInterval nextSample;
    // World-to-view translation can be recovered without another managed call.
    const simd_float3 translation = {view[12], view[13], view[14]};
    const simd_float3 position = {
        -simd_dot((simd_float3){view[0], view[1], view[2]}, translation),
        -simd_dot((simd_float3){view[4], view[5], view[6]}, translation),
        -simd_dot((simd_float3){view[8], view[9], view[10]}, translation)
    };
    const CFTimeInterval now = CACurrentMediaTime();
    if (sampledCamera == world.object && sampledFog == fog && now < nextSample &&
        simd_distance(position, sampledPosition) < 4) return;
    sampledFog = fog;
    sampledCamera = world.object;
    sampledPosition = position;
    nextSample = now + 0.25;
    struct Methods {
        void *sky, *ground, *sun, *color, *intensity, *transform, *forward;
    };
    static const Methods methods = [] {
        void *settings = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "RenderSettings");
        void *light = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Light");
        void *transform = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Transform");
        return Methods{FindMethod(settings, "get_ambientSkyColor", 0), FindMethod(settings, "get_ambientGroundColor", 0),
            FindMethod(settings, "get_sun", 0), FindMethod(light, "get_color", 0), FindMethod(light, "get_intensity", 0),
            FindMethod(light, "get_transform", 0), FindMethod(transform, "get_forward", 0)};
    }();
    MFXLightingEnvironment environment{};
    environment.sky = SceneLightValue(methods.sky, nullptr, "Color", sizeof(float) * 4);
    environment.ground = SceneLightValue(methods.ground, nullptr, "Color", sizeof(float) * 4);
    void *sun = methods.sun ? Call(methods.sun, nullptr) : nullptr;
    if (strcmp(ClassName(UI::Type(sun)), "Light") == 0) {
        environment.sunlight = SceneLightValue(methods.color, sun, "Color", sizeof(float) * 4);
        environment.sunlight.w = SceneLightValue(methods.intensity, sun, "Single", sizeof(float)).x;
        void *transform = methods.transform ? Call(methods.transform, sun) : nullptr;
        if (strcmp(ClassName(UI::Type(transform)), "Transform") == 0)
            environment.sunDirection = -SceneLightValue(methods.forward, transform, "Vector3", sizeof(float) * 3);
    }
    PaimoniaPublishLightingEnvironment(&environment, world.object);
    if (fog) {
        const auto lights = ReadFogLights(position);
        PaimoniaPublishFogLightsV2(&lights, world.object);
    }
}
void PublishLightingCamera() {
    static void *getView, *gpuProjection;
    if (!getView || !gpuProjection) {
        void *cameraClass = *static_cast<void **>(world.object);
        void *gl = FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "GL");
        getView = FindMethod(cameraClass, "get_worldToCameraMatrix", 0);
        gpuProjection = gl ? FindMethod(gl, "GetGPUProjectionMatrix", 2) : nullptr;
    }
    if (!getView || !gpuProjection) return;
    Projection projection;
    if (!ReadProjection(world.getProjection, projection)) return;
    bool renderTexture = true;
    void *arguments[] = {projection.elements, &renderTexture};
    void *adjusted = Call(gpuProjection, nullptr, arguments);
    void *view = Call(getView, world.object);
    if (strcmp(ClassName(UI::Type(adjusted)), "Matrix4x4") || strcmp(ClassName(UI::Type(view)), "Matrix4x4")) return;
    const auto *projectionValues = reinterpret_cast<const float *>(static_cast<const char *>(adjusted) + 16);
    const auto *viewValues = reinterpret_cast<const float *>(static_cast<const char *>(view) + 16);
    PaimoniaPublishLightingCameraForView(projectionValues, viewValues, world.object);
    PublishLightingEnvironment(viewValues);
}
