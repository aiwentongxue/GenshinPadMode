// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SceneLighting.metal.
#include <metal_stdlib>
#include "SceneLightingConstants.h"
using namespace metal;

struct Camera {
    float4x4 projection;
    float4x4 inverseProjection;
    float4x4 view;
    float4x4 inverseView;
    float4 probeVolumes[MFXProbeLevelCount];
    uint effects;
    uint materialInputs;
    uint visibilityAvailable;
};

struct History {
    float4x4 view;
    float4x4 viewProjection;
    float4 probeVolumes[MFXProbeLevelCount];
    uint ageMilliseconds;
    uint hasVisibility;
};

static float3 position(float2 uv, float depth, constant Camera &camera) {
    const float4 clip = float4(uv.x * 2 - 1, 1 - uv.y * 2, depth, 1);
    const float4 point = camera.inverseProjection * clip;
    return point.xyz / point.w;
}

static float2 screenPosition(float3 view, constant Camera &camera) {
    const float4 clip = camera.projection * float4(view, 1);
    const float2 ndc = clip.xy / clip.w;
    return ndc * float2(0.5, -0.5) + 0.5;
}

static float3 viewNormal(float3 packed, constant Camera &camera) {
    return normalize((camera.view * float4(packed * 2 - 1, 0)).xyz);
}

static bool inFrame(float2 uv) {
    return all(uv > 0.001) && all(uv < 0.999);
}

static bool validDepth(float depth) {
    return depth > 0.000001 && depth < 1;
}

static float2 projectedRadius(float radius, float viewDepth, constant Camera &camera) {
    const float2 scale = abs(float2(camera.projection[0].x, camera.projection[1].y));
    return 0.5 * radius * scale / max(viewDepth, 0.1);
}

static bool validNormal(float3 packed) {
    const float3 n = packed * 2 - 1;
    return abs(dot(n, n) - 1) <= 0.3;
}

static bool probeCell(float3 world, float4 volume, thread int3 &cell, thread float3 &within) {
    const float3 offset = (world - volume.xyz) / volume.w;
    if (!all(offset >= 0) || !all(offset < float(MFXProbeGridSize))) return false;
    cell = int3(offset);
    within = fract(offset);
    return true;
}

static uint probeOffset(int3 cell, uint level) {
    const uint index = (uint(cell.z) * MFXProbeGridSize + uint(cell.y)) * MFXProbeGridSize + uint(cell.x);
    return (level * MFXProbeCellCount + index) * MFXProbeWordCount;
}

// Resolve two broad directions from unoccluded sky pixels in this frame.
static void captureSky(float2 uv, float3 radiance, constant Camera &camera, device atomic_uint *probes) {
    const float3 viewRay = normalize(position(uv, 1.0, camera));
    const float3 direction = (camera.inverseView * float4(viewRay, 0)).xyz;
    if (direction.y < 0.025 || !all(isfinite(radiance)) || max(radiance.r, max(radiance.g, radiance.b)) < 0.03) return;
    const uint offset = MFXSkyProbeOffset + uint(uv.x >= 0.5) * MFXSkyProbeWordCount;
    const uint3 energy = uint3(clamp(radiance, 0.0, 3.0) * 1024);
    const uint3 packed = uint3(saturate(direction * 0.5 + 0.5) * 1024);
    for (uint axis = 0; axis < 3; ++axis) {
        atomic_fetch_add_explicit(probes + offset + axis, energy[axis], memory_order_relaxed);
        atomic_fetch_add_explicit(probes + offset + 3 + axis, packed[axis], memory_order_relaxed);
    }
    atomic_fetch_add_explicit(probes + offset + 6, 1u, memory_order_relaxed);
}

static void addProbeSample(device atomic_uint *probes, uint base, float3 energy, float3 facing,
                           float3 center, uint weight, uint area) {
    const uint3 light = uint3(energy * weight + 0.5);
    const uint3 normal = uint3(facing * weight + 0.5);
    const uint3 local = uint3(center * weight + 0.5);
    for (uint axis = 0; axis < 3; ++axis) {
        atomic_fetch_add_explicit(probes + base + axis, light[axis], memory_order_relaxed);
        atomic_fetch_add_explicit(probes + base + 3 + axis, normal[axis], memory_order_relaxed);
        atomic_fetch_add_explicit(probes + base + 6 + axis, local[axis], memory_order_relaxed);
    }
    atomic_fetch_add_explicit(probes + base + MFXProbeWeightWord, weight, memory_order_relaxed);
    atomic_fetch_add_explicit(probes + base + MFXProbeAreaWord, area, memory_order_relaxed);
}

// A floor on a cell face can move between two cells as a whole under subpixel
// projection jitter. Share only the centimetre next to a face. Divide the
// integer weight and area together so edges and corners conserve both.
static void depositProbe(device atomic_uint *probes, uint level, int3 cell, float3 within,
                         float cellWidth, float3 energy, float3 facing, uint patch) {
    constexpr float border = 0.01;
    const int3 step = select(int3(-1), int3(1), within >= 0.5);
    const int3 adjacent = cell + step;
    const float3 distance = min(within, 1.0 - within) * cellWidth;
    const float3 share = select(float3(0), 0.5 * saturate(1.0 - distance / border),
                               (adjacent >= 0) & (adjacent < int(MFXProbeGridSize)));
    const uint mask = uint(share.x > 0) | (uint(share.y > 0) << 1) | (uint(share.z > 0) << 2);
    if (!mask) {
        addProbeSample(probes, probeOffset(cell, level), energy, facing, within, MFXProbeWeightScale, patch);
        return;
    }
    // Enumerate only neighbors reached by the patch.
    uint corner = mask;
    for (;;) {
        const int3 axes = int3(corner & 1, (corner >> 1) & 1, (corner >> 2) & 1);
        uint2 amount = uint2(MFXProbeWeightScale, patch);
        for (uint axis = 0; axis < 3; ++axis) {
            uint2 other = uint2(float2(amount) * share[axis] + 0.5);
            // A rounded-away weight cannot carry any of the projected area.
            if (other.x == 0) other.y = 0;
            if (other.x == amount.x) other.y = amount.y;
            amount = axes[axis] ? other : amount - other;
        }
        const int3 delta = step * axes;
        if (amount.x)
            addProbeSample(probes, probeOffset(cell + delta, level), energy, facing,
                           saturate(within - float3(delta)), amount.x, amount.y);
        if (!corner) break;
        corner = (corner - 1) & mask;
    }
}

// Project current directly lit surfaces into a bounded world-space grid.
// A probe stores radiance, dominant facing, mean position and projected area.
kernel void captureLightingProbes(depth2d<float> depth [[texture(0)]],
                                  texture2d<float> normals [[texture(1)]],
                                  texture2d<float> scene [[texture(2)]],
                                  device atomic_uint *probes [[buffer(0)]],
                                  constant Camera &camera [[buffer(1)]],
                                  constant uint2 &grid [[buffer(2)]],
                                  uint2 pixel [[thread_position_in_grid]]) {
    if (any(pixel >= grid)) return;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    // Unproject at the center of the depth texel actually sampled, including
    // when the capture grid is not an integer divisor of the render size.
    const float2 size = float2(depth.get_width(), depth.get_height());
    const float2 uv = (floor((float2(pixel) + 0.5) * size / float2(grid)) + 0.5) / size;
    const float z = depth.sample(point, uv);
    const float3 radiance = scene.sample(point, uv).rgb;
    if (!validDepth(z)) {
        if (z <= 0.000001) captureSky(uv, radiance, camera, probes);
        return;
    }
    const float3 packed = normals.sample(point, uv).rgb;
    if (!validNormal(packed)) return;
    const float3 view = position(uv, z, camera);
    const float3 world = (camera.inverseView * float4(view, 1)).xyz;
    // Project the capture pixel to a patch at the donor's depth. A lone
    // highlight near the camera spans far less area than a distant facade.
    const float focalArea = abs(camera.projection[0].x * camera.projection[1].y) * float(grid.x * grid.y);
    const float area = 4.0 * view.z * view.z / max(focalArea, 1e-6);
    // Fixed-point square metres, bounded so 256 x 144 samples fit in a uint.
    const uint patch = uint(saturate(area) * MFXProbeAreaScale + 0.5);
    const float3 energy = clamp(radiance, 0.0, 6.0);
    const float3 facing = saturate(packed);
    for (uint level = 0; level < MFXProbeLevelCount; ++level) {
        int3 cell;
        float3 within;
        if (!probeCell(world, camera.probeVolumes[level], cell, within)) continue;
        depositProbe(probes, level, cell, within, camera.probeVolumes[level].w, energy, facing, patch);
    }
}

kernel void carryLightingProbes(depth2d<float> depth [[texture(0)]],
                               device atomic_uint *probes [[buffer(0)]],
                               device atomic_uint *previous [[buffer(1)]],
                               constant Camera &camera [[buffer(2)]],
                               constant History &history [[buffer(3)]],
                               uint3 grid [[thread_position_in_grid]]) {
    const uint level = grid.z / MFXProbeGridSize;
    grid.z %= MFXProbeGridSize;
    if (level >= MFXProbeLevelCount || any(grid.xy >= uint(MFXProbeGridSize))) return;
    const uint base = probeOffset(int3(grid), level);
    if (atomic_load_explicit(probes + base + MFXProbeWeightWord, memory_order_relaxed)) return;
    const float4 volume = camera.probeVolumes[level];
    const int3 shift = int3(round((volume.xyz - history.probeVolumes[level].xyz) / volume.w));
    const int3 cell = int3(grid) + shift;
    if (any(cell < 0) || any(cell >= int(MFXProbeGridSize))) return;
    const uint from = probeOffset(cell, level);
    const uint age = atomic_load_explicit(previous + from + MFXProbeAgeWord, memory_order_relaxed) + history.ageMilliseconds;
    const uint weight = atomic_load_explicit(previous + from + MFXProbeWeightWord, memory_order_relaxed);
    if (age >= MFXProbeLifetimeMS || !weight) return;
    // A hidden or offscreen patch might still be there. Seeing through its old
    // position to a farther surface (or sky) proves that it has moved away.
    float3 center;
    for (uint axis = 0; axis < 3; ++axis)
        center[axis] = float(atomic_load_explicit(previous + from + 6 + axis, memory_order_relaxed)) / weight;
    const float3 donor = volume.xyz + (float3(grid) + center) * volume.w;
    const float3 view = (camera.view * float4(donor, 1)).xyz;
    if (view.z < -0.05) {
        const float2 uv = screenPosition(view, camera);
        if (inFrame(uv)) {
            constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
            const float z = depth.sample(point, uv);
            if (z <= 0.000001 || (validDepth(z) && position(uv, z, camera).z < view.z - 0.15 * volume.w)) return;
        }
    }
    for (uint word = 0; word < MFXProbeAgeWord; ++word) {
        const uint value = atomic_load_explicit(previous + from + word, memory_order_relaxed);
        atomic_store_explicit(probes + base + word, value, memory_order_relaxed);
    }
    atomic_store_explicit(probes + base + MFXProbeAgeWord, age, memory_order_relaxed);
}

static void resolveSky(uint index, device atomic_uint *probes, device float4 *resolved) {
    const uint source = MFXSkyProbeOffset + index * MFXSkyProbeWordCount;
    const uint target = MFXSkyProbeResolvedOffset + index * MFXSkyProbeResolvedVectors;
    const uint count = atomic_load_explicit(probes + source + 6, memory_order_relaxed);
    if (!count) {
        resolved[target] = 0;
        resolved[target + 1] = 0;
        return;
    }
    float3 light, direction;
    const float inverse = 1.0 / (1024.0 * count);
    for (uint axis = 0; axis < 3; ++axis) {
        light[axis] = atomic_load_explicit(probes + source + axis, memory_order_relaxed) * inverse;
        direction[axis] = atomic_load_explicit(probes + source + 3 + axis, memory_order_relaxed) * inverse * 2 - 1;
    }
    resolved[target] = float4(light, smoothstep(8.0, 160.0, float(count)));
    resolved[target + 1] = float4(normalize(direction), 0);
}

kernel void resolveLightingProbes(device atomic_uint *probes [[buffer(0)]],
                                  device float4 *resolved [[buffer(1)]],
                                  uint3 grid [[thread_position_in_grid]]) {
    const uint level = grid.z / MFXProbeGridSize;
    grid.z %= MFXProbeGridSize;
    if (level >= MFXProbeLevelCount || any(grid.xy >= uint(MFXProbeGridSize))) return;
    if (level == 0 && grid.y == 0 && grid.z == 0 && grid.x < MFXSkyProbeCount)
        resolveSky(grid.x, probes, resolved);
    const uint base = probeOffset(int3(grid), level);
    const uint out = base / MFXProbeWordCount * MFXProbeResolvedVectors;
    const uint weight = atomic_load_explicit(probes + base + MFXProbeWeightWord, memory_order_relaxed);
    if (!weight) {
        resolved[out] = 0;
        return;
    }
    const float scale = 1.0 / float(weight);
    const uint age = atomic_load_explicit(probes + base + MFXProbeAgeWord, memory_order_relaxed);
    float3 energy, facing, center;
    for (uint axis = 0; axis < 3; ++axis) {
        energy[axis] = atomic_load_explicit(probes + base + axis, memory_order_relaxed) * scale;
        facing[axis] = atomic_load_explicit(probes + base + 3 + axis, memory_order_relaxed) * scale;
        center[axis] = atomic_load_explicit(probes + base + 6 + axis, memory_order_relaxed) * scale;
    }
    facing = facing * 2 - 1;
    const float facingLength = dot(facing, facing);
    const float area = float(atomic_load_explicit(probes + base + MFXProbeAreaWord, memory_order_relaxed)) / MFXProbeAreaScale;
    // Mixed surface normals can straddle the old hard cutoff from frame to frame.
    const float confidence = smoothstep(0.06, 0.25, facingLength) * (1.0 - float(age) / MFXProbeLifetimeMS);
    resolved[out] = float4(energy, confidence);
    resolved[out + 1] = float4(facing * rsqrt(max(facingLength, 0.12)), 0.0);
    resolved[out + 2] = float4(center, area);
}

static uint visibilityOffset(int3 cell, uint level) {
    return level * MFXVisibilityCellCount +
        (uint(cell.z) * MFXVisibilityGridSize + uint(cell.y)) * MFXVisibilityGridSize + uint(cell.x);
}

static bool visibilityInBounds(int3 cell) {
    return all(cell >= 0) && all(cell < int(MFXVisibilityGridSize));
}

kernel void updateLightingVisibility(depth2d<float> depth [[texture(0)]],
                                     device uint *visibility [[buffer(0)]],
                                     device const uint *previous [[buffer(1)]],
                                     constant Camera &camera [[buffer(2)]],
                                     constant History &history [[buffer(3)]],
                                     uint3 grid [[thread_position_in_grid]]) {
    const uint level = grid.z / MFXVisibilityGridSize;
    grid.z %= MFXVisibilityGridSize;
    if (level >= MFXProbeLevelCount || any(grid.xy >= uint(MFXVisibilityGridSize))) return;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float4 volume = camera.probeVolumes[level];
    const float width = volume.w / MFXVisibilitySubdivisions;
    const float3 world = volume.xyz + (float3(grid) + 0.5) * width;
    const float3 view = (camera.view * float4(world, 1)).xyz;
    const float2 uv = screenPosition(view, camera);
    uint observation = 0;
    if (view.z < -0.05 && inFrame(uv)) {
        const float z = depth.sample(point, uv);
        if (validDepth(z)) {
            const float difference = position(uv, z, camera).z - view.z;
            const float extent = width * 0.87;
            if (difference < -extent) observation = MFXVisibilityClear;
            else if (difference <= extent) observation = MFXVisibilitySurface;
        }
    }
    if (!observation && history.hasVisibility) {
        const int3 shift = int3(round((volume.xyz - history.probeVolumes[level].xyz) / width));
        const int3 cell = int3(grid) + shift;
        if (visibilityInBounds(cell)) {
            const uint prior = previous[visibilityOffset(cell, level)];
            const uint age = (prior >> 2) + history.ageMilliseconds;
            if (prior && age < MFXProbeLifetimeMS)
                observation = (age << 2) | (prior & MFXVisibilityStateMask);
        }
    }
    visibility[visibilityOffset(int3(grid), level)] = observation;
}

static bool clearOffscreenRay(float3 receiver, float3 offset, float distanceSquared,
                             device const uint *visibility, float4 volume, uint level) {
    const float width = volume.w / MFXVisibilitySubdivisions;
    const float distance = sqrt(distanceSquared);
    // Skip the receiver and donor surface cells. Require observed free space along the interior.
    const float margin = width * 1.4;
    if (distance <= 2 * margin) return false;
    const float remaining = distance - 2 * margin;
    const uint steps = uint(ceil(2 * remaining / width));
    const float3 start = (receiver - volume.xyz) / width;
    for (uint step = 0; step <= steps; ++step) {
        const float t = (margin + remaining * (float(step) / float(steps))) / distance;
        const int3 cell = int3(floor(start + offset * (t / width)));
        if (!visibilityInBounds(cell) ||
            (visibility[visibilityOffset(cell, level)] & MFXVisibilityStateMask) != MFXVisibilityClear) return false;
    }
    return true;
}

static float screenVisibility(float3 start, float3 end, depth2d<float> depth, constant Camera &camera, uint level) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    // The depth buffer only contains the first surface along the camera ray.
    // Limit the assumed blocker thickness in metres relative to the nearer
    // endpoint. Distant patches need more tolerance for the same angular gap.
    const float front = max(start.z, end.z);
    const float thickness = clamp(-front * 0.15, 0.85, 2.7);
    float visibility = 1;
    const uint taps = level ? 3 : 1;
    for (uint i = 1; i <= taps; ++i) {
        const float3 location = mix(start, end, float(i) / float(taps + 1));
        const float2 uv = screenPosition(location, camera);
        if (!inFrame(uv)) return 0;
        const float z = depth.sample(point, uv);
        if (!validDepth(z)) continue;
        const float surfaceZ = position(uv, z, camera).z;
        const float crossing = smoothstep(0.35, 0.5, surfaceZ - location.z);
        const float detached = smoothstep(0.80 * thickness, thickness, surfaceZ - front);
        visibility = min(visibility, 1 - crossing * (1 - detached));
    }
    return visibility;
}

static float3 probeLevelLighting(float3 view, float3 world, float3 worldNormal, depth2d<float> depth,
                                 device const float4 *probes, device const uint *visibility,
                                 constant Camera &camera, uint level, thread float &coverage, thread float &support) {
    const float4 volume = camera.probeVolumes[level];
    int3 cell;
    float3 within;
    coverage = 0;
    support = 0;
    if (!probeCell(world, volume, cell, within)) return 0;
    const float3 indexInVolume = float3(cell) + within;
    const float3 edge = min(indexInVolume, float(MFXProbeGridSize) - indexInVolume);
    coverage = smoothstep(0.0, 1.5, min(edge.x, min(edge.y, edge.z)));
    if (coverage <= 0) return 0;
    const float attenuation = level ? 0.6 / (MFXProbeCoarseScale * MFXProbeCoarseScale) : 0.6;
    float3 energy = 0;
    float total = 0;
    for (uint index = 0; index < 8; ++index) {
        const int3 axis = int3(index & 1, (index >> 1) & 1, (index >> 2) & 1);
        const int3 donorCell = cell + select(int3(-1), int3(1), within >= 0.5) * axis;
        if (any(donorCell < 0) || any(donorCell >= int(MFXProbeGridSize))) continue;
        const uint base = probeOffset(donorCell, level) / MFXProbeWordCount * MFXProbeResolvedVectors;
        const float4 light = probes[base];
        if (light.a <= 0) continue;
        const float4 patch = probes[base + 2];
        const float3 donor = volume.xyz + (float3(donorCell) + patch.xyz) * volume.w;
        const float3 offset = donor - world;
        const float distanceSquared = dot(offset, offset);
        if (distanceSquared < 0.0225) continue;
        const float3 ray = offset * rsqrt(distanceSquared);
        float cosine = saturate(dot(worldNormal, ray)) * saturate(dot(probes[base + 1].xyz, -ray));
        if (cosine < 0.015) continue;
        const float3 donorView = (camera.view * float4(donor, 1)).xyz;
        if (donorView.z < 0 && inFrame(screenPosition(donorView, camera))) {
            cosine *= screenVisibility(view, donorView, depth, camera, level);
        } else if (!camera.visibilityAvailable || !clearOffscreenRay(world, offset, distanceSquared, visibility, volume, level)) {
            continue;
        }
        // Approximate the patch's solid angle. Limit near-contact amplification
        // within half a metre and retain full weight for broad surfaces.
        const float extent = saturate(2.0 * patch.w / max(distanceSquared, 0.25));
        const float falloff = light.a * cosine * extent / (1.0 + distanceSquared * attenuation);
        energy += light.rgb * falloff;
        total += falloff;
    }
    support = total;
    return energy * (1.30 / max(1.0, total));
}

static float3 probeLighting(float3 view, float3 normal, depth2d<float> depth,
                            device const float4 *probes, device const uint *visibility, constant Camera &camera) {
    const float3 world = (camera.inverseView * float4(view, 1)).xyz;
    float fineCoverage, fineSupport;
    const float3 fine = probeLevelLighting(view, world, normal, depth, probes, visibility, camera, 0, fineCoverage, fineSupport);
    const float nearWeight = fineCoverage * smoothstep(0.12, 0.65, fineSupport);
    if (nearWeight >= 1) return fine;
    float coarseCoverage, coarseSupport;
    const float3 coarse = probeLevelLighting(view, world, normal, depth, probes, visibility, camera, 1, coarseCoverage, coarseSupport);
    return max(fine * fineCoverage, coarse * coarseCoverage * (1 - nearWeight));
}

static float skyOcclusionTap(float3 view, float3 sample, depth2d<float> depth, constant Camera &camera, float fallback,
                             float minimumBias = 0.10) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    if (sample.z >= -0.05) return fallback;
    const float2 uv = screenPosition(sample, camera);
    if (!inFrame(uv)) return fallback;
    const float z = depth.sample(point, uv);
    if (!validDepth(z)) return 0;
    const float surfaceZ = position(uv, z, camera).z;
    const float difference = surfaceZ - sample.z;
    const float bias = max(minimumBias, abs(sample.z) * 0.006);
    // Reject an unrelated foreground silhouette in front of the entire
    // receiver-to-sample segment. Keep blockers between its two endpoints.
    const float separation = surfaceZ - max(view.z, sample.z);
    const float overlap = 1 - smoothstep(0.35, 0.85, separation);
    const float2 edge = min(uv, 1 - uv);
    return mix(fallback, overlap * smoothstep(bias, bias * 3.5, difference),
               smoothstep(0.0, 0.06, min(edge.x, edge.y)));
}

static float skyVisibility(float3 view, float3 direction, depth2d<float> depth, constant Camera &camera) {
    const float3 ray = (camera.view * float4(direction, 0)).xyz;
    const float3 tangent = float3(-direction.z, 0, direction.x);
    const float3 lateral = (camera.view * float4(tangent * rsqrt(max(dot(tangent, tangent), 0.01)), 0)).xyz;
    // A wide source casts soft shadows. Weight obstructions near the receiver most.
    constexpr float distances[] = {1.1, 4.0, 15.0};
    float occlusion = 0;
    for (uint tap = 0; tap < 3; ++tap) {
        const float distance = distances[tap];
        const float3 center = view + ray * distance;
        const float3 spread = lateral * (distance * 0.27);
        const float middle = skyOcclusionTap(view, center, depth, camera, 1);
        const float left = skyOcclusionTap(view, center - spread, depth, camera, middle);
        const float right = skyOcclusionTap(view, center + spread, depth, camera, middle);
        const float extent = (left + 2 * middle + right) * 0.25;
        occlusion = max(occlusion, extent / (1 + distance * 0.047));
    }
    return 1 - occlusion;
}

static float3 skyIrradiance(float3 view, float3 worldNormal, depth2d<float> depth,
                            device const float4 *probes, constant Camera &camera) {
    float3 light = 0;
    float total = 0;
    for (uint index = 0; index < MFXSkyProbeCount; ++index) {
        const uint base = MFXSkyProbeResolvedOffset + index * MFXSkyProbeResolvedVectors;
        const float4 sky = probes[base];
        if (sky.a <= 0) continue;
        const float3 direction = probes[base + 1].xyz;
        const float cosine = dot(worldNormal, direction);
        total += sky.a;
        if (cosine <= 0) continue;
        light += sky.rgb * (sky.a * cosine * skyVisibility(view, direction, depth, camera));
    }
    return light * (0.58 / max(1.0, total));
}

static float environmentVisibility(float3 view, float3 worldRay, depth2d<float> depth, constant Camera &camera) {
    const float3 ray = (camera.view * float4(worldRay, 0)).xyz;
    const float near = skyOcclusionTap(view, view + ray * 0.55, depth, camera, 0.0, 0.045);
    const float middle = skyOcclusionTap(view, view + ray * 2.2, depth, camera, near);
    const float far = skyOcclusionTap(view, view + ray * 6.5, depth, camera, middle);
    return 1 - max(near, max(middle * 0.88, far * 0.64));
}

static float3 environmentIrradiance(float3 view, float3 normal, depth2d<float> depth, constant Camera &camera,
                                    constant MFXLightingEnvironment &environment) {
    const float up = saturate(normal.y * 0.5 + 0.5);
    const float3 sky = environment.sky.rgb;
    const float3 ground = environment.ground.rgb;
    const float3 sun = environment.sunlight.rgb * environment.sunlight.w;
    const float sunElevation = saturate(environment.sunDirection.y);
    // A broad return from sunlit surfaces and a cooler sky contribution.
    // Two directions help preserve shade under roofs and shop awnings.
    const float3 openDirection = normalize(normal * 0.65 + float3(0, 1, 0));
    const float3 sideDirection = normalize(openDirection + 0.55 * float3(environment.sunDirection.x, 0, environment.sunDirection.z));
    const float openness = 0.6 * environmentVisibility(view, openDirection, depth, camera) +
                           0.4 * environmentVisibility(view, sideDirection, depth, camera);
    const float3 skylight = mix(ground, sky, 0.50 * up) * (0.06 + 0.11 * up);
    const float3 surfaceReturn = ground * sun * (0.50 * sunElevation * (0.45 + 0.55 * up));
    return (skylight + surfaceReturn) * openness;
}

constant float2 sampleDirections[] = {
    float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
    float2(0.707, 0.707), float2(-0.707, 0.707), float2(0.707, -0.707), float2(-0.707, -0.707)
};

static float3 diffuseBounce(float2 uv, float3 p, float3 n, float2 texel,
                            depth2d<float> depth, texture2d<float> normals,
                            texture2d<float> scene, constant Camera &camera) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float2 nearby = clamp(projectedRadius(1.1, -p.z, camera), 2 * texel, 0.12);
    const float2 far = clamp(projectedRadius(5.5, -p.z, camera), 4 * texel, 0.26);
    float3 bounce = 0, peak = 0;
    for (uint index = 0; index < 16; ++index) {
        const bool inner = index < 8;
        const float2 sampleUV = uv + sampleDirections[index % 8] * (inner ? nearby : far);
        if (!inFrame(sampleUV)) continue;
        const float z = depth.sample(point, sampleUV);
        if (!validDepth(z)) continue;
        const float3 samplePosition = position(sampleUV, z, camera);
        const float3 offset = samplePosition - p;
        const float distanceSquared = dot(offset, offset);
        if (distanceSquared < 0.0036 || distanceSquared > 100) continue;
        const float3 direction = offset * rsqrt(distanceSquared);
        const float receiver = saturate(dot(n, direction));
        if (receiver <= 0) continue;
        const float3 packed = normals.sample(point, sampleUV).xyz;
        if (!validNormal(packed)) continue;
        const float donor = saturate(dot(viewNormal(packed, camera), -direction));
        if (donor <= 0) continue;
        const float transport = receiver * donor * (inner ? 1 : screenVisibility(p, samplePosition, depth, camera, 0));
        const float falloff = 1 / (1 + distanceSquared * (inner ? 1.6 : 0.16));
        const float3 value = clamp(scene.sample(point, sampleUV).rgb, 0.0, 4.0) * transport * falloff;
        peak = max(peak, value);
        bounce += value;
    }
    // Cap the strongest tap at the sum of the others. A single fixed offset
    // otherwise stamps a translated copy of a bright object on the receiver.
    // Small emitters still contribute through their area in the world grid.
    return min(bounce, 2 * (bounce - peak)) * 0.24;
}

// The post-divide depth is linear along this projected ray. Only a candidate
// crossing needs a perspective-correct reconstruction in view-space metres.
static float depthGap(float t, float2 uv, float2 delta, float2 clipDepth, depth2d<float> depth) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float storedDepth = depth.sample(point, uv + delta * t);
    if (!validDepth(storedDepth)) return -1;
    return storedDepth - mix(clipDepth.x, clipDepth.y, t);
}

static float3 reflection(float3 p, float3 n, float gloss, float4 specular, depth2d<float> depth,
                         texture2d<float> normals, texture2d<float> scene,
                         constant Camera &camera) {
    // The material class in alpha reserves other lighting routes for the engine.
    if (camera.materialInputs && (specular.a >= 0.5 / 255 || max(max(specular.r, specular.g), specular.b) <= 0))
        return 0;
    const float material = camera.materialInputs ? smoothstep(0.30, 0.80, gloss) : smoothstep(0.17, 0.82, gloss);
    if (material <= 0) return 0;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    const float3 eyeRay = normalize(p);
    const float facing = dot(n, -eyeRay);
    if (facing < 0.025) return 0;
    const float3 ray = reflect(eyeRay, n);
    const float3 start = p + n * clamp(-p.z * 0.004, 0.03, 0.12) + ray * 0.065;
    if (start.z >= -0.08) return 0;
    float rayLength = clamp(16.0 - p.z * 0.6, 16.0, 58.0);
    if (ray.z > 0) rayLength = min(rayLength, (-0.08 - start.z) / ray.z);
    if (rayLength < 0.10) return 0;
    const float3 end = start + ray * rayLength;
    const float4 startClip = camera.projection * float4(start, 1);
    const float4 endClip = camera.projection * float4(end, 1);
    if (startClip.w <= 0 || endClip.w <= 0) return 0;
    const float2 uv = screenPosition(start, camera);
    const float2 delta = screenPosition(end, camera) - uv;
    if (!inFrame(uv)) return 0;
    float extent = 1;
    if (delta.x > 0) extent = min(extent, (0.999 - uv.x) / delta.x);
    if (delta.x < 0) extent = min(extent, (0.001 - uv.x) / delta.x);
    if (delta.y > 0) extent = min(extent, (0.999 - uv.y) / delta.y);
    if (delta.y < 0) extent = min(extent, (0.001 - uv.y) / delta.y);
    const float2 screen = float2(depth.get_width(), depth.get_height());
    const float2 span = abs(delta * extent) * screen;
    const float pixels = max(span.x, span.y);
    if (pixels < 3) return 0;
    const uint steps = uint(clamp(ceil(pixels * 0.2), 12.0, 60.0));
    const float2 inverseW = 1 / float2(startClip.w, endClip.w);
    const float2 depthOverW = float2(start.z, end.z) * inverseW;
    const float2 clipDepth = float2(startClip.z, endClip.z) * inverseW;
    // Read independent depth samples together. Each 0 -> 1 transition
    // brackets a hit. Carry the final bit across batches, and repeat the
    // last sample in a partial batch so it cannot produce another hit.
    constexpr uint batch = 8;
    uint previous = depthGap(0, uv, delta, clipDepth, depth) >= 0;
    for (uint step = 1; step <= steps; step += batch) {
        uint behind = 0;
        #pragma unroll
        for (uint i = 0; i < batch; ++i) {
            const float t = extent * (float(min(step + i, steps)) / steps);
            behind |= uint(depthGap(t, uv, delta, clipDepth, depth) >= 0) << i;
        }
        uint crossings = behind & ~((behind << 1) | previous);
        previous = behind >> (batch - 1);
        // A rejected back face must not hide a later valid reflection.
        while (crossings) {
            const uint sample = step + ctz(crossings);
            crossings &= crossings - 1;
            float near = extent * (float(sample - 1) / steps);
            float far = extent * (float(sample) / steps);
            for (uint refinement = 0; refinement < 4; ++refinement) {
                const float middle = (near + far) * 0.5;
                if (depthGap(middle, uv, delta, clipDepth, depth) < 0) near = middle;
                else far = middle;
            }
            const float2 hitUV = uv + delta * far;
            const float3 hitNormal = normals.sample(point, hitUV).xyz;
            const float hitZ = depth.sample(point, hitUV);
            const float hitDepth = position(hitUV, hitZ, camera).z;
            const float rayDepth = mix(depthOverW.x, depthOverW.y, far) / mix(inverseW.x, inverseW.y, far);
            const float hitGap = hitDepth - rayDepth;
            const float thickness = clamp(-p.z * 0.022, 0.10, 0.8);
            if (validDepth(hitZ) && hitGap >= -0.0001 && hitGap <= thickness && validNormal(hitNormal) &&
                dot(viewNormal(hitNormal, camera), -ray) > 0.03) {
                const float2 edge = min(hitUV, 1 - hitUV);
                const float fade = saturate(min(edge.x, edge.y) * 16);
                const float roughness = 1 - gloss;
                const float fresnelFactor = powr(1 - saturate(facing), 5.0);
                const float3 f0 = saturate(specular.rgb);
                const float3 fresnel = camera.materialInputs
                    ? mix(f0, max(f0, 1 - roughness * roughness), fresnelFactor)
                    : float3(0.08 + 0.76 * fresnelFactor);
                const float contact = smoothstep(2.0, 6.0, pixels * far / extent);
                const float intersection = camera.materialInputs ? 1 - smoothstep(thickness * 0.45, thickness, hitGap) : 1;
                const float filterLimit = camera.materialInputs ? 34.0 : 22.0;
                const float2 footprint = (1.0 + roughness * roughness * min(filterLimit, pixels * far * 0.18)) / screen;
                float3 light = scene.sample(linear, hitUV).rgb * 2.0;
                float taps = 2.0;
                for (uint axis = 0; axis < 4; ++axis) {
                    const float2 offsetUV = hitUV + sampleDirections[axis] * footprint;
                    if (!inFrame(offsetUV)) continue;
                    const float offsetZ = depth.sample(point, offsetUV);
                    if (!validDepth(offsetZ) ||
                        abs(position(offsetUV, offsetZ, camera).z - hitDepth) > thickness) continue;
                    light += scene.sample(linear, offsetUV).rgb;
                    taps += 1.0;
                }
                return clamp(light / taps, 0.0, 6.0) * fresnel * (fade * contact * material * intersection);
            }
        }
    }
    return 0;
}

fragment float subsurfaceProfileMask(constant float &profile [[buffer(0)]]) { return profile; }

kernel void diffuseScattering(texture2d<float> source [[texture(0)]],
                              depth2d<float> depth [[texture(1)]],
                              texture2d<float> normals [[texture(2)]],
                              texture2d<float> materialMask [[texture(3)]],
                              texture2d<float> diffuse [[texture(4)]],
                              texture2d<half, access::write> target [[texture(5)]],
                              texture2d<float> scene [[texture(6)]],
                              constant Camera &camera [[buffer(0)]],
                              constant uint &vertical [[buffer(1)]],
                              uint2 pixel [[thread_position_in_grid]]) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const uint2 size = uint2(target.get_width(), target.get_height());
    if (any(pixel >= size)) return;
    const float2 uv = (float2(pixel) + 0.5) / float2(size);
    const float profile = materialMask.sample(point, uv).r;
    if (profile <= 0) {
        target.write(half4(0), pixel);
        return;
    }
    const float z = depth.sample(point, uv);
    const float3 packed = normals.sample(point, uv).xyz;
    if (!validDepth(z) || !validNormal(packed)) {
        target.write(half4(0), pixel);
        return;
    }
    const float3 origin = position(uv, z, camera);
    const float3 normal = viewNormal(packed, camera);
    const uint code = uint(round(profile * 255));
    const bool skin = code == 1 || code == 16;
    const bool mushroom = code == MFXSubsurfaceMushroom;
    const bool ice = code == MFXSubsurfaceIce;
    const bool emissive = mushroom || ice;
    const float width = emissive ? (ice ? 0.36 : 0.70) : (skin ? 0.044 : 0.062);
    const float2 texel = 1.0 / float2(size);
    const float2 radius = clamp(projectedRadius(width, -origin.z, camera), texel * 1.5,
                                texel * (emissive ? 20.0 : (skin ? 7.0 : 13.0)));
    const float2 axis = vertical ? float2(0, radius.y) : float2(radius.x, 0);
    const float3 base = emissive ? scene.sample(point, uv).rgb : diffuse.sample(point, uv).rgb;
    const float3 center = vertical ? source.read(pixel).rgb : base;
    const float3 falloff = emissive ? (ice ? float3(5.0, 2.8, 1.6) : float3(3.0, 2.6, 1.8)) :
        (skin ? float3(2.1, 5.0, 8.5) : float3(2.9, 3.9, 5.6));
    float3 sum = center * 0.8;
    float3 total = 0.8;
    for (int tap = -4; tap <= 4; ++tap) {
        if (tap == 0) continue;
        const float phase = float(tap) * 0.25;
        const float2 offset = uv + phase * axis;
        if (!inFrame(offset) || abs(materialMask.sample(point, offset).r - profile) > 0.001) continue;
        const float sampleDepth = depth.sample(point, offset);
        const float3 other = normals.sample(point, offset).xyz;
        if (!validDepth(sampleDepth) || !validNormal(other)) continue;
        const float3 displacement = position(offset, sampleDepth, camera) - origin;
        const float thickness = abs(dot(displacement, normal));
        const float accept = (1 - smoothstep(0.016, width * 0.8, thickness)) *
            (1 - smoothstep(width, width * 2, length(displacement))) *
            smoothstep(0.10, 0.65, dot(normal, viewNormal(other, camera)));
        const float4 value = !vertical && emissive ? scene.sample(point, offset) : source.sample(point, offset);
        if (vertical && abs(value.a - profile) > 0.001) continue;
        // Eyelashes, lips and skin share one profile and sometimes even a
        // single triangle. Respect painted detail in BOTH axes. Compare the
        // original diffuse values so the first pass cannot widen an edge.
        float coverage = accept;
        if (!emissive) {
            const float3 otherBase = vertical ? diffuse.sample(point, offset).rgb : value.rgb;
            const float contrast = length(base - otherBase) / max(0.045, length(base + otherBase));
            coverage *= 1 - smoothstep(0.12, 0.40, contrast);
        }
        const float3 weight = exp(-phase * phase * falloff) * coverage;
        sum += value.rgb * weight;
        total += weight;
    }
    const float3 filtered = sum / total;
    // Keep the crystal's fine surface reflection over its softer internal light.
    const float strength = ice ? 0.30 : skin ? 0.58 : 0.82;
    target.write(half4(half3(vertical ? (filtered - base) * strength : filtered), half(profile)), pixel);
}

constant uint lightingEffects [[function_constant(0)]];

kernel void enhanceLighting(texture2d<float> scene [[texture(0)]],
                            depth2d<float> depth [[texture(1)]],
                            texture2d<float> normals [[texture(2)]],
                            texture2d<float> diffuse [[texture(3)]],
                            texture2d<half, access::write> output [[texture(4)]],
                            texture2d<float> albedo [[texture(6)]],
                            texture2d<float> specular [[texture(7)]],
                            constant Camera &camera [[buffer(0)]],
                            device const float4 *probes [[buffer(1)]],
                            device const uint *visibility [[buffer(2)]],
                            constant MFXLightingEnvironment &environment [[buffer(3)]],
                            uint2 pixel [[thread_position_in_grid]]) {
    const uint2 size = uint2(output.get_width(), output.get_height());
    if (any(pixel >= size)) return;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float2 uv = (float2(pixel) + 0.5) / float2(size);
    const float z = depth.sample(point, uv);
    const float4 material = normals.sample(point, uv);
    if (!validDepth(z) || !validNormal(material.xyz)) {
        output.write(half4(0), pixel);
        return;
    }
    const float3 p = position(uv, z, camera);
    const float3 normal = viewNormal(material.xyz, camera);
    float3 effect = 0;
    if (lightingEffects & MFXLightingIndirect) {
        const float2 texel = 1.0 / float2(scene.get_width(), scene.get_height());
        const float3 screenBounce = diffuseBounce(uv, p, normal, texel, depth, normals, scene, camera);
        const float3 worldNormal = normalize(material.xyz * 2 - 1);
        const float3 worldBounce = probeLighting(p, worldNormal, depth, probes, visibility, camera);
        const float3 receiver = camera.materialInputs
            ? saturate(albedo.sample(point, uv).rgb)
            : mix(float3(0.62), float3(1.05), saturate(diffuse.sample(point, uv).rgb));
        float3 indirect = max(screenBounce, worldBounce);
        // A sliver of sky entering the frustum must not recolor the whole
        // world. Only estimate sky radiance when the scene has no light data.
        if (environment.sky.w > 0 || environment.ground.w > 0) {
            const float3 source = scene.sample(point, uv).rgb;
            constexpr float3 luminance(0.2126, 0.7152, 0.0722);
            const float illumination = dot(source, luminance) / max(0.12, dot(receiver, luminance));
            const float unlit = 1 - 0.65 * smoothstep(0.35, 1.1, illumination);
            indirect += environmentIrradiance(p, worldNormal, depth, camera, environment) * unlit;
        } else {
            indirect += skyIrradiance(p, worldNormal, depth, probes, camera);
        }
        effect += indirect * receiver;
    }
    if (lightingEffects & MFXLightingReflection) {
        const float4 response = camera.materialInputs ? specular.sample(point, uv) : float4(0);
        effect += reflection(p, normal, material.a, response, depth, normals, scene, camera);
    }
    output.write(half4(half3(effect), half(clamp(-p.z, 0.0, 65000.0))), pixel);
}

kernel void stabilizeLighting(texture2d<half> current [[texture(0)]],
                              texture2d<half> last [[texture(1)]],
                              depth2d<float> depth [[texture(2)]],
                              texture2d<half, access::write> target [[texture(3)]],
                              constant Camera &camera [[buffer(0)]],
                              constant History &history [[buffer(1)]],
                              uint2 pixel [[thread_position_in_grid]]) {
    const uint2 size = uint2(target.get_width(), target.get_height());
    if (any(pixel >= size)) return;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float2 uv = (float2(pixel) + 0.5) / float2(size);
    const float4 fresh = float4(current.read(pixel));
    const float sourceDepth = depth.sample(point, uv);
    float3 result = fresh.rgb;
    if (fresh.a > 0 && validDepth(sourceDepth)) {
        const float4 world = camera.inverseView * float4(position(uv, sourceDepth, camera), 1);
        const float4 clip = history.viewProjection * world;
        const float2 location = clip.xy / clip.w * float2(0.5, -0.5) + 0.5;
        if (clip.w > 0 && inFrame(location)) {
            const float4 saved = float4(last.sample(point, location));
            const float distance = -(history.view * world).z;
            const float tolerance = max(0.06, distance * 0.011);
            if (saved.a > 0 && abs(saved.a - distance) < tolerance) {
                float3 minimum = result;
                float3 maximum = result;
                for (uint direction = 0; direction < 4; ++direction) {
                    const int2 neighbor = clamp(int2(pixel) + int2(sampleDirections[direction]), int2(0), int2(size) - 1);
                    const float4 sample = float4(current.read(uint2(neighbor)));
                    if (sample.a <= 0 || abs(sample.a - fresh.a) > max(0.08, fresh.a * 0.018)) continue;
                    minimum = min(minimum, sample.rgb);
                    maximum = max(maximum, sample.rgb);
                }
                const float3 clipped = clamp(saved.rgb, minimum, maximum);
                const float change = length(fresh.rgb - clipped);
                const float stability = 0.70 * (1 - smoothstep(0.02, 0.32, change));
                result = mix(fresh.rgb, clipped, stability);
            }
        }
    }
    target.write(half4(half3(result), half(fresh.a)), pixel);
}

#include "VolumetricFog.metal"

struct Quad {
    float4 position [[position]];
    float2 uv;
};

vertex Quad lightingQuad(uint index [[vertex_id]]) {
    const float2 uv = float2((index << 1) & 2, index & 2);
    return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
}

static float3 upsampleLighting(texture2d<half> effect, float2 uv, float viewDepth) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    const float tolerance = max(0.06, viewDepth * 0.018);
    const float4 blend = float4(effect.sample(linear, uv));
    const float nearestDepth = float(effect.sample(point, uv).a);
    if (abs(blend.a - viewDepth) <= tolerance && abs(nearestDepth - viewDepth) <= tolerance) return blend.rgb;

    const float2 last = float2(effect.get_width(), effect.get_height()) - 1;
    const float2 cell = uv * (last + 1) - 0.5;
    const float2 fraction = fract(cell);
    float3 sum = 0;
    float weight = 0;
    for (uint index = 0; index < 4; ++index) {
        const float2 corner = float2(index & 1, index >> 1);
        const float2 bilinear = mix(1 - fraction, fraction, corner);
        const float4 sample = float4(effect.read(uint2(clamp(floor(cell) + corner, 0.0, last))));
        const float agreement = 1 - smoothstep(tolerance, tolerance * 2.8, abs(sample.a - viewDepth));
        const float influence = bilinear.x * bilinear.y * agreement;
        sum += sample.rgb * influence;
        weight += influence;
    }
    return sum / max(0.35, weight);
}

fragment float4 compositeLighting(Quad input [[stage_in]], float4 original [[color(0)]],
                                  texture2d<half> effect [[texture(0)]],
                                  depth2d<float> depth [[texture(1)]],
                                  texture2d<float> materialMask [[texture(2)]],
                                  texture2d<float> scattering [[texture(3)]],
                                  texture2d<half> fog [[texture(4)]],
                                  constant MFXFogFrame &fogFrame [[buffer(1)]],
                                  constant Camera &camera [[buffer(0)]]) {
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float z = depth.sample(point, input.uv);
    const bool solid = validDepth(z);
    if (!solid && !(camera.effects & MFXLightingFog)) return original;
    const float viewDepth = solid ? -position(input.uv, z, camera).z : 512;
    float3 delta = 0;
    if (solid && (camera.effects & (MFXLightingIndirect | MFXLightingReflection)))
        delta += upsampleLighting(effect, input.uv, viewDepth);
    if (solid && (camera.effects & MFXLightingSubsurface)) {
        const float profile = materialMask.sample(point, input.uv).r;
        const float4 filtered = scattering.sample(point, input.uv);
        if (profile > 0 && abs(filtered.a - profile) < 0.001) {
            const uint code = uint(round(profile * 255));
            const bool emissive = code == MFXSubsurfaceIce || code == MFXSubsurfaceMushroom;
            // Deep ink lines can be dark in the scene but bright in the
            // diffuse buffer. Keep their contrast after lighting.
            const float3 limit = 0.14 * max(original.rgb, float3(0.015));
            delta += emissive ? filtered.rgb : clamp(filtered.rgb, -limit, limit);
        }
    }
    if (camera.effects & MFXLightingFog)
        delta += compositeFog(input.uv, viewDepth, fog, camera, fogFrame);
    return float4(max(original.rgb + delta, 0.0), original.a);
}
