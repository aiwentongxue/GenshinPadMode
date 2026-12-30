// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/LampScattering.metal.
// A single broad point light often illuminates several separate lanterns.
// Find the emissive surfaces in the original scene before applying GI. Each
// reduction cell produces a view-space patch, with area in world units so a
// lamp keeps its energy when the render scale, FoV or distance changes.
kernel void measureFogLamps(texture2d<half> scene [[texture(0)]],
                            depth2d<float> depth [[texture(1)]],
                            constant Camera &camera [[buffer(0)]],
                            constant MFXFogFrame &fog [[buffer(1)]],
                            device MFXFogLamp *patches [[buffer(2)]],
                            uint2 cell [[threadgroup_position_in_grid]],
                            uint2 tid [[thread_position_in_threadgroup]],
                            uint lane [[thread_index_in_simdgroup]],
                            uint group [[simdgroup_index_in_threadgroup]],
                            uint groups [[simdgroups_per_threadgroup]]) {
    constexpr sampler linear(coord::normalized, filter::linear, address::clamp_to_edge);
    constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
    constexpr uint2 cells(MFXLampColumns, MFXLampRows);
    const uint index = cell.y * cells.x + cell.x;
    const uint2 tile = cell * uint2(MFXFogTileColumns, MFXFogTileRows) / cells;
    uint mask = fog.masks[tile.y * MFXFogTileColumns + tile.x];
    const uint2 block = clamp((uint2(scene.get_width(), scene.get_height()) + cells * 8 - 1) / (cells * 8),
                               uint2(1), uint2(5));
    const float2 size = float2(cells * 8 * block);
    const float2 step = 1.0 / size;
    // Adjacent threads sample adjacent texels. Visit the same sub-grid as
    // a set of contiguous 8x8 blocks, including the edge of each cell.
    const float2 origin = float2(cell * 8 * block + tid) + 0.5;
    float4 center = 0, radiance = 0;
    for (uint y = 0; y < block.y; ++y) {
        for (uint x = 0; x < block.x; ++x) {
            const float2 uv = (origin + float2(x, y) * 8) * step;
            const half3 c = scene.sample(linear, uv).rgb;
            const half peak = max(c.r, max(c.g, c.b));
            if (!(peak > 1.20h && peak < 128.h)) continue;
            const float z = depth.sample(nearest, uv);
            if (!validDepth(z)) continue;
            const float3 p = position(uv, z, camera);
            if (!(-p.z > 2.0 && -p.z < 212)) continue;
            const float weight = smoothstep(1.2, 2.0, float(peak));
            center += float4(p, 1) * weight;
            radiance += float4(float3(c / peak), min(float(peak), 4.0)) * weight;
        }
    }
    threadgroup float4 positions[8], colors[8];
    center = simd_sum(center);
    radiance = simd_sum(radiance);
    if (lane == 0) {
        positions[group] = center;
        colors[group] = radiance;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (group || lane) return;
    center = positions[0];
    radiance = colors[0];
    for (uint i = 1; i < groups; ++i) {
        center += positions[i];
        radiance += colors[i];
    }
    MFXFogLamp result = {};
    if (center.w > 0.01) {
        const float3 p = center.xyz / center.w;
        radiance /= center.w;
        const float area = 4 * p.z * p.z * center.w * step.x * step.y /
            max(0.001, abs(camera.projection[0].x * camera.projection[1].y));
        // Associate the patch with a light in the same 3D neighborhood.
        // An isolated highlight on a character or sky does not light the air.
        float match = 0;
        while (mask) {
            const MFXFogLight source = fog.sources[ctz(mask)];
            mask &= mask - 1;
            if (source.directionCone.w >= 0) continue;
            const float separation = distance(p, source.positionRange.xyz) / source.positionRange.w;
            const float affinity = dot(normalize(radiance.xyz), normalize(source.colorIntensity.xyz));
            match = max(match, (1 - smoothstep(0.55, 1.18, separation)) *
                        smoothstep(0.55, 0.94, affinity) * smoothstep(0.02, 0.95, source.colorIntensity.w));
        }
        // Buildings can have a single fill far from their hanging lamps.
        // Keep a modest contribution from strongly emissive warm glass even
        // when the game culls a point light. Ignore neutral light and sky.
        const float warm = smoothstep(0.88, 0.99, radiance.r) * smoothstep(0.045, 0.17, radiance.g) *
                           (1 - smoothstep(0.66, 0.92, radiance.g)) * (1 - smoothstep(0.30, 0.66, radiance.b));
        const float visible = warm * 0.70 * smoothstep(1.34, 2.04, radiance.w);
        const float power = smoothstep(2.5, 5.5, -p.z) * (1 - smoothstep(118.0, 210.0, length(p))) *
                            max(match, visible);
        // A subpixel glint on the player can project to a full-screen
        // sphere. Skip patches contributing less than 0.0001 at the core.
        if (power > 0.001 && area * power * min(1.25, radiance.w * 0.43) > 0.00002) {
            result.centerArea = float4(p, min(area, 2.0));
            result.radiance = float4(radiance.rgb, power * min(1.25, radiance.w * 0.43));
        }
    }
    patches[index] = result;
}

struct LampQuad {
    float4 position [[position]];
    float2 uv;
    float4 centerRadius [[flat]];
    float3 emission [[flat]];
};

// A single lamp may straddle several reduction cells. Assign each patch
// to the brightest adjoining piece of the same emitter. The choice is
// deterministic, including ties. A patch belongs to exactly one volume.
static uint lampOwner(uint index, const device MFXFogLamp *patches, thread float &area) {
    const int2 cell(index % MFXLampColumns, index / MFXLampColumns);
    const float3 center = patches[index].centerArea.xyz;
    float best = -1;
    uint owner = index;
    area = 0;
    for (int y = max(cell.y - 2, 0); y <= min(cell.y + 2, MFXLampRows - 1); ++y) {
        for (int x = max(cell.x - 2, 0); x <= min(cell.x + 2, MFXLampColumns - 1); ++x) {
            const uint i = y * MFXLampColumns + x;
            const float4 patch = patches[i].centerArea;
            if (patch.w <= 0) continue;
            const float separation = distance(patch.xyz, center);
            area += patch.w * (1 - smoothstep(0.3, 1.15, separation));
            const float weight = patch.w * patches[i].radiance.w;
            if (separation < 0.36 && weight > best) {
                best = weight;
                owner = i;
            }
        }
    }
    return owner;
}

static float4 lampBounds(float3 center, float radius, constant Camera &camera) {
    const float depth = -center.z;
    // Tangents of the sphere bound its projection even for off-axis lamps.
    // This avoids shading a full-screen box for a nearby lantern.
    const float denom = depth * depth - radius * radius;
    const float2 scale = float2(camera.projection[0].x, -camera.projection[1].y) * 0.5;
    const float2 uv = screenPosition(center, camera) + scale * center.xy * (radius * radius / (depth * denom));
    const float2 extent = abs(scale) * (radius / denom) * sqrt(denom + center.xy * center.xy);
    return float4(uv, extent);
}

static MFXLampVolume lampVolume(uint instance, const device MFXFogLamp *patches, constant Camera &camera) {
    MFXLampVolume result = {};
    const float4 anchor = patches[instance].centerArea;
    if (anchor.w <= 0) return result;

    const int2 cell(instance % MFXLampColumns, instance / MFXLampColumns);
    float4 centroid = 0;
    float3 energy = 0;
    float area = 0;
    for (int y = max(cell.y - 2, 0); y <= min(cell.y + 2, MFXLampRows - 1); ++y) {
        for (int x = max(cell.x - 2, 0); x <= min(cell.x + 2, MFXLampColumns - 1); ++x) {
            const uint i = y * MFXLampColumns + x;
            const MFXFogLamp patch = patches[i];
            if (patch.centerArea.w <= 0 || distance(anchor.xyz, patch.centerArea.xyz) >= 0.36) continue;
            float combinedArea;
            if (lampOwner(i, patches, combinedArea) != instance) continue;
            const float weight = patch.centerArea.w * patch.radiance.w / (0.043 + combinedArea);
            centroid += float4(patch.centerArea.xyz, 1) * weight;
            energy += patch.radiance.rgb * weight;
            area += combinedArea * weight;
        }
    }
    if (centroid.w <= 0) return result;
    const float3 center = centroid.xyz / centroid.w;
    const float depth = -center.z;
    const float radius = min(depth * 0.46, 2.85 + 0.47 * smoothstep(0.025, 0.32, area / centroid.w));
    const float4 bounds = lampBounds(center, radius, camera);
    const float2 extent = saturate(bounds.xy + bounds.zw) - saturate(bounds.xy - bounds.zw);
    result.centerRadius = float4(center, radius);
    result.emission = float4(energy * 0.01344, extent.x * extent.y);
    return result;
}

// Resolve each centroid once, before deciding whether to draw its quad.
kernel void resolveFogLamps(constant Camera &camera [[buffer(0)]],
                            const device MFXFogLamp *patches [[buffer(2)]],
                            device MFXLampSet &lamps [[buffer(3)]],
                            uint i [[thread_position_in_grid]]) {
    lamps.sources[i] = lampVolume(i, patches, camera);
}

static_assert(MFXLampWorkers * MFXLampBatch == MFXLampCount, "Each patch needs one owner");
static_assert((MFXLampWorkers & (MFXLampWorkers - 1)) == 0, "Reduction requires a power of two");

// One group makes the decision for this frame, with no readback or history.
// Count projected area, not lamps. A nearby flash can cover more pixels than
// hundreds of distant lamps. Fade from exact quads at two screens of work
// to a single field at three. Keep small distant lamps sharp until their
// own quads become expensive; count their full area before the distance fade.
kernel void partitionFogLamps(device MFXLampSet &lamps [[buffer(3)]],
                              uint i [[thread_index_in_threadgroup]]) {
    threadgroup float2 sums[MFXLampWorkers];
    threadgroup uint counts[MFXLampWorkers];
    float2 cost = 0;
    for (uint j = 0; j < MFXLampBatch; ++j) {
        const MFXLampVolume v = lamps.sources[i * MFXLampBatch + j];
        cost += v.emission.w * float2(1, smoothstep(20.0, 25.0, -v.centerRadius.z));
    }
    sums[i] = cost;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint step = MFXLampWorkers / 2; step; step /= 2) {
        if (i < step) sums[i] += sums[i + step];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    float2 blend = smoothstep(float2(2.0, 0.8), float2(3.0, 1.8), sums[0]);
    blend.y *= blend.x;
    if (blend.x <= 0) {
        if (!i) lamps.count = 0;
        return;
    }
    float shares[MFXLampBatch];
    uint n = 0;
    for (uint j = 0; j < MFXLampBatch; ++j) {
        const MFXLampVolume v = lamps.sources[i * MFXLampBatch + j];
        const float far = smoothstep(25.0, 34.0, -v.centerRadius.z);
        shares[j] = v.centerRadius.w > 0 ? mix(blend.x, blend.y, far) : 0;
        n += shares[j] > 0;
    }
    // Preserve source order even across SIMD groups. An atomic append would
    // give the half-precision accumulation a different order on each frame.
    counts[i] = n;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!i) {
        uint total = 0;
        for (uint k = 0; k < MFXLampWorkers; ++k) {
            uint add = counts[k];
            counts[k] = total;
            total += add;
        }
        lamps.count = total;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint offset = counts[i];
    for (uint j = 0; j < MFXLampBatch; ++j) {
        const float f = shares[j];
        if (f <= 0) continue;
        const uint index = i * MFXLampBatch + j;
        MFXLampVolume v = lamps.sources[index];
        if (f >= 1) lamps.sources[index].centerRadius = 0;
        else lamps.sources[index].emission.rgb *= 1 - f;
        v.emission.rgb *= f;
        lamps.fieldSources[offset++] = v;
    }
}

// Inverse maps with extra samples from 5 to 20 world units. The first
// slice precedes the nearest sphere and the last covers the 210-unit
// distance cutoff plus its radius. Depth is axial, not ray length.
static float lampSlice(float depth) {
    const float x = log2(max(depth, 1.25) / 1.25);
    const float slice = min(max(x * 8, 16 + (x - 2) * 15), 46 + (x - 4) * 4.9);
    return min(float(MFXLampFieldDepth - 1), slice);
}

static float lampDepth(uint k) {
    const float x = k;
    return 1.25 * exp2(max(min(x / 8, 2 + (x - 16) / 15), 4 + (x - 46) / 4.9));
}

// Each thread owns a column. Integrate the original analytic point kernel
// only over the intervals its sphere touches, then prefix-sum once. The
// alpha channel holds the sum of squared per-lamp contributions (scaled
// for half precision), using b² - a² = (b - a)(b + a) for each interval.
constant float lampMomentScale = 64;

kernel void integrateFogLamps(texture3d<half, access::write> field [[texture(5)]],
                              constant Camera &camera [[buffer(0)]],
                              const device MFXLampSet &lamps [[buffer(3)]],
                              uint2 pixel [[thread_position_in_grid]],
                              uint tid [[thread_index_in_threadgroup]]) {
    if (!lamps.count) return;
    const float2 uv = (float2(pixel) + 0.5) / float2(MFXLampFieldWidth, MFXLampFieldHeight);
    const float3 ray = normalize(position(uv, 1, camera));
    const float z = max(-ray.z, 0.1);
    threadgroup half4 bins[MFXLampFieldDepth][MFXLampGroupWidth * MFXLampGroupHeight];
    for (uint k = 0; k < MFXLampFieldDepth; ++k) bins[k][tid] = 0;
    for (uint i = 0; i < lamps.count; ++i) {
        const MFXLampVolume lamp = lamps.fieldSources[i];
        const float3 center = lamp.centerRadius.xyz;
        const float radius = lamp.centerRadius.w;
        const float along = dot(center, ray);
        const float3 offset = (ray * along - center) / radius;
        const float r2 = dot(offset, offset);
        if (r2 >= 1) continue;
        const float halfLength = sqrt(1 - r2);
        const uint start = uint(lampSlice(z * (along - radius * halfLength)));
        const uint stop = uint(lampSlice(z * (along + radius * halfLength)));
        const float end = pointPrimitive(halfLength, r2 + 0.032);
        const float energy = dot(lamp.emission.rgb, float3(1));
        const float second = energy * energy * lampMomentScale;
        float last = -end;
        for (uint k = start + 1; k <= stop; ++k) {
            const float x = clamp((lampDepth(k) / z - along) / radius, -halfLength, halfLength);
            const float value = pointPrimitive(x, r2 + 0.032);
            const float moment = second * (2 * end + value + last);
            bins[k][tid] += half4(max(0.0, value - last) * float4(lamp.emission.rgb, moment));
            last = value;
        }
        if (stop + 1 < MFXLampFieldDepth) {
            const float moment = second * (3 * end + last);
            bins[stop + 1][tid] += half4(max(0.0, end - last) * float4(lamp.emission.rgb, moment));
        }
    }
    float4 sum = 0;
    for (uint k = 0; k < MFXLampFieldDepth; ++k) {
        sum += float4(bins[k][tid]);
        field.write(half4(sum), uint3(pixel, k));
    }
}

vertex LampQuad fogLampQuad(uint id [[vertex_id]], uint instance [[instance_id]],
                           constant Camera &camera [[buffer(0)]],
                           const device MFXLampSet &lamps [[buffer(1)]]) {
    LampQuad result = {};
    result.position = float4(-2, -2, 0, 1);
    const float2 corner = float2(id & 1, id >> 1);
    if (instance == MFXLampCount) {
        if (!lamps.count) return result;
        result.uv = corner;
    } else {
        const MFXLampVolume lamp = lamps.sources[instance];
        if (lamp.centerRadius.w <= 0) return result;
        const float4 bounds = lampBounds(lamp.centerRadius.xyz, lamp.centerRadius.w, camera);
        result.uv = bounds.xy + (corner * 2 - 1) * bounds.zw;
        result.centerRadius = lamp.centerRadius;
        result.emission = lamp.emission.rgb;
    }
    result.position = float4(result.uv * float2(2, -2) + float2(-1, 1), 0, 1);
    return result;
}

// Direct additive draws round after every lamp in the RG11B10 scene. A
// single high-precision sum would brighten a burst of individually sub-ULP
// contributions. Estimate the typical contribution from the inverse effective
// count and approximate this rounding loss smoothly using the 6/6/5-bit
// mantissas. The fit has no effect on a single lamp or the direct path.
static float3 accumulatedLampColor(float4 moments, float3 background, float limit) {
    const float3 fog = moments.rgb * smoothstep(1.4, 4.5, limit);
    const float total = dot(moments.rgb, float3(1));
    const float fraction = saturate(moments.w / max(lampMomentScale * total * total, 1e-8));
    const float3 step = (background + fog * 0.32) * float3(0.011, 0.011, 0.022);
    const float3 ratio = step / max(fog * fraction, float3(1e-6));
    return fog / (1 + (1 - fraction) * ratio * (1.75 + 0.40 * ratio));
}

fragment float4 scatterFogLamp(LampQuad input [[stage_in]], depth2d<float> depth [[texture(1)]],
                               float4 original [[color(0)]], texture3d<half> field [[texture(5)]],
                               constant Camera &camera [[buffer(0)]]) {
    constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
    const float z = depth.sample(nearest, input.uv);
    const float3 ray = normalize(position(input.uv, 1, camera));
    const float viewDepth = validDepth(z) ? -position(input.uv, z, camera).z : 512.0;
    const float limit = viewDepth / max(-ray.z, 0.1);
    if (input.centerRadius.w == 0) {
        // Sample using the receiver's original depth, even for a one-pixel rail.
        constexpr sampler linear(coord::normalized, filter::linear, address::clamp_to_edge);
        const float slice = (lampSlice(viewDepth) + 0.5) / MFXLampFieldDepth;
        const float4 moments = float4(field.sample(linear, float3(input.uv, slice)));
        return float4(accumulatedLampColor(moments, original.rgb, limit), 0);
    }
    MFXFogLight emitter = {};
    emitter.positionRange = input.centerRadius;
    emitter.directionCone.w = -1;
    return float4(input.emission * localScattering(ray, limit, emitter), 0);
}
