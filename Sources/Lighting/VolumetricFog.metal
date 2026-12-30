// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/VolumetricFog.metal.
// Single scattering of the game's local lights, clipped to the first opaque
// surface on each ray. Integrate in units of the light radius. The smooth
// compact support keeps a bounded emitter independent of frame rate or zoom.
static float pointPrimitive(float x, float a) {
    constexpr float k = 1.032;
    return k * k * rsqrt(a) * atan(x * rsqrt(a)) + x * (a - 2 * k + x * x / 3);
}

// Only rays passing through the emitter's soft tip need to vary the cone
// angle at each sample. Both paths use the same positions and weights.
template<bool soften>
static float integrateSpot(float r2, float focus, float start, float stepLength,
                           float intercept, float slope, float outer) {
    float amount = 0;
    for (int i = 0; i < 8; ++i) {
        const float u = start + (i + 0.5) * stepLength;
        const float inv = 1 / (1 - abs(u));
        const float x = focus * u * inv;
        const float distance2 = r2 + x * x;
        const float cosine = (intercept + x * slope) * rsqrt(max(distance2, 0.00001));
        const float core = soften ? 1 - smoothstep(0.0, 0.021, distance2) : 0;
        const float cone = smoothstep(mix(outer, 1.0, 0.08) - core * min(0.48, 2 * (1 - outer)),
                                      mix(outer, 1.0, 0.92), cosine);
        const float edge = 1 - distance2;
        amount += cone * edge * edge * (focus * inv * inv) / (0.025 + distance2);
    }
    return amount * stepLength;
}

template<bool testFullChord = false>
static float localScattering(float3 ray, float limit, MFXFogLight light) {
    const float radius = light.positionRange.w;
    const float3 center = light.positionRange.xyz;
    const float along = dot(center, ray);
    if (along + radius <= 0 || along - radius >= limit) return 0;
    const float3 offset = (ray * along - center) / radius;
    const float r2 = dot(offset, offset);
    if (r2 >= 1) return 0;
    const float halfLength = sqrt(1 - r2);
    // For a fully visible point light the primitive is odd, so one endpoint
    // gives both halves. Keep both endpoints for receivers (or cameras)
    // inside the sphere. Emissive patches already sit on the receiver.
    if (testFullChord && light.directionCone.w < 0 && min(along, limit - along) > halfLength * radius)
        return max(0.0, 2 * pointPrimitive(halfLength, r2 + 0.032)) * smoothstep(1.4, 4.5, limit);
    const float enter = max(-halfLength, -along / radius);
    const float leave = min(halfLength, (limit - along) / radius);
    if (leave <= enter) return 0;

    const float outer = light.directionCone.w;
    float amount = 0;
    if (outer < 0) {
        // Closed-form integral of (1-r²)²/(r²+core²) along the visible chord.
        amount = pointPrimitive(leave, r2 + 0.032) - pointPrimitive(enter, r2 + 0.032);
    } else {
        // A soft spot cone needs angular attenuation along the chord. Narrow
        // the interval to the forward half first, then use symmetric samples.
        const float slope = dot(ray, light.directionCone.xyz);
        const float intercept = dot(offset, light.directionCone.xyz);
        if (max(intercept + enter * slope, intercept + leave * slope) <= 0) return 0;
        // Along this ray cos² <= slope² + intercept² / r² (Cauchy-Schwarz).
        // Reject the whole chord before taking eight samples. Keep the soft
        // apex and a margin for floating-point error at the cone boundary.
        constexpr float tip = 0.0211;
        if (r2 > tip && (outer * outer - slope * slope) * r2 > intercept * intercept + 0.00001)
            return 0;
        // If the nearest point is behind the cone, its positive cosine
        // increases with |x|. Even the best visible endpoint can fall short
        // when a wall clips the ray before it enters the beam.
        if (r2 > tip && intercept <= 0) {
            const float x = slope > 0 ? leave : enter;
            const float projection = intercept + x * slope;
            if (projection * projection + 0.00001 < outer * outer * (r2 + x * x)) return 0;
        }
        const float lo = slope > 0.0001 ? max(enter, -intercept / slope) : enter;
        const float hi = slope < -0.0001 ? min(leave, -intercept / slope) : leave;
        // Pack samples around the nearest point. A uniform march produces
        // bright rings where rays pass close to the tip of a large cone.
        const float focus = sqrt(r2 + 0.0025);
        const float start = lo / (focus + abs(lo));
        const float stepLength = (hi / (focus + abs(hi)) - start) / 8;
        amount = r2 < tip
            ? integrateSpot<true>(r2, focus, start, stepLength, intercept, slope, outer)
            : integrateSpot<false>(r2, focus, start, stepLength, intercept, slope, outer);
    }
    return max(amount, 0.0) * smoothstep(1.4, 4.5, limit);
}

#include "LampScattering.metal"

// Sample the daylight field independently of the receiver. Each channel
// stores the contribution in one depth interval. A thin railing or leaf
// can then clip the field per fragment without dropping the sunlight in
// front of it, even when it falls between all four low-resolution taps.
constant float4 shaftStart = float4(4, 12, 24, 40);
constant float4 shaftSpan = float4(8, 12, 16, 20);

kernel void integrateVolumetricFog(depth2d<float> depth [[texture(0)]],
                                   texture2d<half, access::write> fog [[texture(1)]],
                                   constant Camera &camera [[buffer(0)]],
                                   constant MFXLightingEnvironment &environment [[buffer(1)]],
                                   uint2 pixel [[thread_position_in_grid]]) {
    const uint2 size = uint2(fog.get_width(), fog.get_height());
    if (any(pixel >= size)) return;
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    const float2 uv = (float2(pixel) + 0.5) / float2(size);
    const float3 ray = normalize(position(uv, 1, camera));
    const float3 sun = (camera.view * float4(environment.sunDirection.xyz, 0)).xyz;
    const float facing = dot(ray, sun);
    float4 field = 0;
    if (facing > 0.10) {
        for (int bin = 0; bin < 4; ++bin) {
            for (int j = 0; j < 3; ++j) {
                const float3 p = ray * (shaftStart[bin] + shaftSpan[bin] * (j + 0.5) / 3);
                float visibility = 1, opening = 0;
                for (int k = 1; k <= 3; ++k) {
                    const float3 test = p + sun * float(k * k) * (2.2 + 0.017 * -p.z);
                    if (test.z >= -0.01) break;
                    const float2 at = screenPosition(test, camera);
                    if (!inFrame(at)) break;
                    const float z = depth.sample(point, at);
                    const float d = validDepth(z) ? -position(at, z, camera).z : 512.0;
                    const float edge = min(min(at.x, 1 - at.x), min(at.y, 1 - at.y));
                    visibility *= smoothstep(0.88, 1.04, d / -test.z);
                    opening = max(opening, smoothstep(0.0, 0.08, edge) * visibility * smoothstep(95.0, 190.0, d));
                }
                field[bin] += opening;
            }
        }
        field *= (shaftSpan / (3 * 56)) * smoothstep(0.10, 0.97, facing);
    }
    fog.write(half4(field), pixel);
}

static float3 compositeFog(float2 uv, float viewDepth, texture2d<half> shafts,
                           constant Camera &camera, constant MFXFogFrame &fog) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr uint2 grid(MFXFogTileColumns, MFXFogTileRows);
    const uint2 tile = min(uint2(uv * float2(grid)), grid - 1);
    // Test the actual receiver, even at one-pixel edges. This rejects entire
    // groups of lights behind walls before any per-light ray or cone work.
    const uint slice = uint(clamp(viewDepth / MFXFogSliceWidth, 0.0, float(MFXFogDepthSlices - 1)));
    uint mask = fog.masks[tile.y * grid.x + tile.x] & fog.depthMasks[slice];
    if (!mask && fog.sunlight.w <= 0) return 0;
    const float3 ray = normalize(position(uv, 1, camera));
    const float limit = viewDepth / max(-ray.z, 0.1);
    float3 energy = 0;
    // Intersect each surviving volume with the current fragment's exact ray.
    while (mask) {
        const uint index = ctz(mask);
        mask &= mask - 1;
        const MFXFogLight source = fog.sources[index];
        const float amount = localScattering<true>(ray, limit, source);
        // Broad point lights describe surface illumination. Only a small
        // residual belongs at their origins. Visible lamps are integrated
        // separately at the emissive geometry, including grouped lights.
        const float coefficient = source.directionCone.w < 0 ? 0.00036 : 0.0027;
        energy += source.colorIntensity.rgb * (amount * source.colorIntensity.w * coefficient);
    }
    if (fog.sunlight.w > 0) {
        const float4 field = float4(shafts.sample(linear, uv));
        const float light = dot(field, saturate((limit - shaftStart) / shaftSpan));
        energy += fog.sunlight.rgb * (0.024 * fog.sunlight.w * light);
    }
    return energy / (1 + max(energy.x, max(energy.y, energy.z)) * 4.0);
}
