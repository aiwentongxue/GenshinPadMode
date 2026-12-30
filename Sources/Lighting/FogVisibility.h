// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/FogVisibility.h.
#pragma once
#include "SceneLightingConstants.h"
#include <math.h>
#include <stdbool.h>

_Static_assert(sizeof(MFXFogFrame) < 4096, "Inline Metal constants must fit in setFragmentBytes");
_Static_assert(MFXFogLightCount <= 32, "One mask bit per visible local light");

static inline float MFXFogRamp(float start, float end, float x) {
    const float u = fminf(1, fmaxf(0, (x - start) / (end - start)));
    return u * u * (3 - 2 * u);
}

// Bounds of a projected sphere along one screen axis. Include the projection
// offset and the sign of the render-target Y axis. The near-plane case uses
// conservative bounds; the fragment still tests the actual ray.
static inline bool MFXFogBounds(float center, float depth, float radius, float scale, float offset,
                                unsigned tiles, unsigned *first, unsigned *last) {
    if (depth <= radius) {
        // The sphere intersects the camera plane. Test each limiting
        // half-space instead of projecting through zero or touching the
        // whole screen for a lamp just outside one side of the view.
        unsigned lo = 0, hi = tiles;
        const float projected = center * scale;
        while (lo < hi) {
            const float edge = offset - 1 + (lo + 1) * (2.f / tiles);
            if (projected - depth * edge <= radius * hypotf(scale, edge) + 0.0001f) break;
            ++lo;
        }
        while (hi > lo) {
            const float edge = offset - 1 + (hi - 1) * (2.f / tiles);
            if (depth * edge - projected <= radius * hypotf(scale, edge) + 0.0001f) break;
            --hi;
        }
        if (lo == hi) return false;
        *first = lo;
        *last = hi - 1;
        return true;
    }
    const float denom = depth * depth - radius * radius;
    const float middle = (scale * (center * depth / denom) - offset) * 0.5f + 0.5f;
    const float spread = 0.5f * fabsf(scale) * radius * sqrtf(denom + center * center) / denom;
    const float lo = middle - spread - 0.0001f, hi = middle + spread + 0.0001f;
    if (!(hi >= 0 && lo <= 1)) return false;
    *first = (unsigned)fminf(tiles - 1, fmaxf(0, lo * tiles));
    *last = (unsigned)fminf(tiles - 1, fmaxf(0, hi * tiles));
    return true;
}

typedef struct { unsigned x0, x1, y0, y1; } MFXFogRect;

static inline bool MFXFogProject(simd_float3 center, float radius, simd_float4x4 projection, MFXFogRect *rect) {
    return -center.z > -radius &&
        MFXFogBounds(center.x, -center.z, radius, projection.columns[0].x, projection.columns[2].x,
                     MFXFogTileColumns, &rect->x0, &rect->x1) &&
        MFXFogBounds(center.y, -center.z, radius, -projection.columns[1].y, -projection.columns[2].y,
                     MFXFogTileRows, &rect->y0, &rect->y1);
}

static inline void MFXFogInclude(MFXFogFrame *frame, unsigned bit, MFXFogRect rect, float entry) {
    // No ray can enter this sphere before its nearest view-space plane.
    // Bias toward the camera so rounding at a boundary keeps the light.
    const unsigned slice = (unsigned)fminf(MFXFogDepthSlices - 1,
        fmaxf(0, (entry - 0.001f) / MFXFogSliceWidth));
    frame->depthMasks[slice] |= bit;
    for (unsigned y = rect.y0; y <= rect.y1; ++y)
        for (unsigned x = rect.x0; x <= rect.x1; ++x)
            frame->masks[y * MFXFogTileColumns + x] |= bit;
}

static inline void MFXFogMarkLight(MFXFogFrame *frame, unsigned bit, MFXFogLight light,
                                   MFXFogRect bounds, simd_float4x4 projection) {
    const simd_float3 center = light.positionRange.xyz;
    const float radius = light.positionRange.w;
    const float axisLength = simd_length(light.directionCone.xyz);
    if (light.directionCone.w <= 0.72f || !(axisLength > 0.999f && axisLength < 1.001f)) {
        MFXFogInclude(frame, bit, bounds, -center.z - radius);
        return;
    }

    // A narrow spotlight can have a range sphere larger than the whole
    // viewport. Cover the cone with four overlapping spheres along its axis.
    // At axial distance t its width is bounded by both t*tan(angle) and the
    // range sphere. Include the softened tip (r² <= 0.021 in localScattering).
    const float cosine = light.directionCone.w / axisLength;
    const float tangent = sqrtf(fmaxf(0, 1 - cosine * cosine)) / cosine;
    const unsigned bands = 4;
    const float halfSpan = 0.5f / bands;
    for (unsigned i = 0; i < bands; ++i) {
        const float lo = (float)i / bands, hi = (float)(i + 1) / bands;
        const float width = fminf(hi * tangent, sqrtf(1 - lo * lo));
        const float reach = radius * (hypotf(halfSpan, fmaxf(0.146f, width)) + 0.001f);
        const simd_float3 origin = center + light.directionCone.xyz * (radius * (lo + halfSpan) / axisLength);
        MFXFogRect rect;
        if (MFXFogProject(origin, reach, projection, &rect))
            MFXFogInclude(frame, bit, rect, -origin.z - reach);
    }
}

static inline MFXFogFrame MFXFogForView(const MFXFogLights *world, simd_float4x4 view,
                                       simd_float4x4 projection, MFXLightingEnvironment environment) {
    MFXFogFrame result = {};
    if (environment.sunDirection.y > 0 &&
        environment.sunlight.w * simd_reduce_max(environment.sunlight.xyz) > 0.01f) {
        // Bound dot(viewRay, sun) over the entire frustum. Normalizing the
        // z=-1 rays can only reduce a positive dot product.
        const simd_float3 sun = simd_mul(view, simd_make_float4(environment.sunDirection.xyz, 0)).xyz;
        const float x = sun.x / projection.columns[0].x;
        const float y = sun.y / projection.columns[1].y;
        const float maximum = fabsf(x) + fabsf(y) + projection.columns[2].x * x + projection.columns[2].y * y - sun.z;
        if (maximum > 0.0999f) result.sunlight = environment.sunlight;
    }

    struct Candidate { MFXFogLight light; float score; MFXFogRect bounds; };
    struct Candidate visible[MFXFogLightCount];
    unsigned count = 0;
    for (unsigned i = 0; i < MFXFogCandidateCount; ++i) {
        MFXFogLight light = world->sources[i];
        const float range = light.positionRange.w;
        if (!range) break;
        const simd_float3 center = simd_mul(view, simd_make_float4(light.positionRange.xyz, 1)).xyz;
        const float distance = simd_length(center);
        if (!(distance < 210.f)) continue;
        // Authored light ranges often cover an entire building or plaza.
        // Air scattering is concentrated around a lamp or inside its beam.
        const bool spot = light.directionCone.w >= 0;
        const float radius = spot ? fminf(0.76f * range, 12.f) : fminf(0.55f * range, 5.f);
        struct Candidate c;
        if (!MFXFogProject(center, radius, projection, &c.bounds)) continue;

        // Fade continuously before the collection boundary. Keep small
        // distant lamps, and suppress broad fill lights and the near plane.
        const float fill = 1 - 0.94f * MFXFogRamp(spot ? 10.f : 8.f, spot ? 32.f : 22.f, range);
        const float falloff = (1 - MFXFogRamp(118, 210, distance)) * MFXFogRamp(0.3f, 1.5f, distance);
        const float strength = light.colorIntensity.w * fill * falloff;
        if (!(strength > 0.001f)) continue;
        light.positionRange = simd_make_float4(center, radius);
        light.directionCone.xyz = simd_mul(view, simd_make_float4(light.directionCone.xyz, 0)).xyz;
        light.colorIntensity.w = strength;
        c.light = light;
        c.score = sqrtf(strength * simd_reduce_max(light.colorIntensity.xyz)) * radius / fmaxf(distance, radius);
        if (count == MFXFogLightCount && c.score <= visible[count - 1].score) continue;
        unsigned j = count < MFXFogLightCount ? count++ : count - 1;
        for (; j && visible[j - 1].score < c.score; --j) visible[j] = visible[j - 1];
        visible[j] = c;
    }

    for (unsigned i = 0; i < count; ++i) {
        const struct Candidate c = visible[i];
        result.sources[i] = c.light;
        MFXFogMarkLight(&result, 1u << i, c.light, c.bounds, projection);
    }
    for (unsigned slice = 1; slice < MFXFogDepthSlices; ++slice)
        result.depthMasks[slice] |= result.depthMasks[slice - 1];
    return result;
}
