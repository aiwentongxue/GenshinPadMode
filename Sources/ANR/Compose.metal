// Spatial and the drawable are top-down. Convert the signed camera velocity once.
#include <metal_stdlib>
using namespace metal;

inline half2 decodeMotion(float2 encoded) {
    float2 v = round(encoded * 1023.0f) - 510.0f;
    return half2(float2(-0.0090235f / 2292.0f, 0.0049695f / 1288.0f) * v * abs(v));
}

// Read each image on its own grid. Only the motion encoding is game-specific.
// A velocity is already in normalized UV units. Do not scale it a second time.
inline uint2 lowerEdge(uint2 p, uint2 size, uint2 grid) {
    return (p * size) / grid;
}

// Disjoint output rectangles for the fallback copy. These cover odd last
// rows/columns exactly, even when there are more model cells than pixels.
inline uint2 boundary(uint2 p, uint2 size, uint2 grid) {
    if (all(size == 2 * grid)) return 2 * p;
    if (all(size == 3 * grid)) return 3 * p;
    return lowerEdge(p, size, grid);
}

inline half4 sceneColor(texture2d<half> clean, uint2 p, uint2 grid) {
    constexpr sampler linearPixel(coord::pixel, address::clamp_to_edge, filter::linear);
    uint2 size(clean.get_width(), clean.get_height());
    float2 step = float2(size) / float2(grid);
    float2 center = (float2(p) + 0.5f) * step;
    if (all(size <= 2 * grid))
        return clean.sample(linearPixel, center);
    // Four bilinear taps weight all nine samples in an exact 3x3 cell
    // equally. Keep the center registered on fractional cells as well.
    float2 delta = max(0.f, 1.f - 1.f / step);
    delta = mix(delta, 0.25f * step, smoothstep(3.f, 3.5f, step));
    float2 cross = float2(delta.x, -delta.y);
    return (clean.sample(linearPixel, center - delta) + clean.sample(linearPixel, center + delta) +
            clean.sample(linearPixel, center - cross) + clean.sample(linearPixel, center + cross)) * 0.25h;
}

inline void reduceInputs(depth2d<float, access::read> z, texture2d<float, access::read> packed,
                         texture2d<float, access::write> depth, texture2d<half, access::write> motion,
                         texture2d<half> clean, texture2d<half, access::write> color, uint2 p) {
    const uint2 grid(color.get_width(), color.get_height());
    const uint2 camera(z.get_width(), z.get_height());
    // Cover the camera texels touched by this model cell. A subpixel cell
    // uses its nearest texel. The foreground depth and MV must stay paired.
    uint2 lo = boundary(p, camera, grid);
    uint2 hi = camera - boundary(grid - p - 1, camera, grid);
    if (any(camera < grid)) {
        uint2 nearest = ((2 * p + 1) * camera) / (2 * grid);
        lo = select(lo, nearest, camera < grid);
        hi = select(hi, nearest + 1, camera < grid);
    }
    float nearestZ = -1.f;
    uint2 chosen = lo;
    for (uint y = lo.y; y < hi.y; ++y) {
        for (uint x = lo.x; x < hi.x; ++x) {
            uint2 q(x, y);
            float d = z.read(q);
            if (d > nearestZ) {
                nearestZ = d;
                chosen = q;
            }
        }
    }
    color.write(sceneColor(clean, p, grid), p);
    depth.write(float4(nearestZ), p);
    motion.write(half4(decodeMotion(packed.read(chosen).xy), 0, 0), p);
}


kernel void reduceScene(depth2d<float, access::read> z [[texture(0)]],
                        texture2d<float, access::read> packed [[texture(1)]],
                        texture2d<half, access::read> drawable [[texture(2)]],
                        texture2d<float, access::write> depth [[texture(3)]],
                        texture2d<half, access::write> motion [[texture(4)]],
                        texture2d<half, access::write> real [[texture(5)]],
                        texture2d<half> clean [[texture(6)]],
                        texture2d<half, access::write> color [[texture(7)]],
                        uint2 p [[thread_position_in_grid]]) {
    reduceInputs(z, packed, depth, motion, clean, color, p);
    uint2 grid(color.get_width(), color.get_height());
    uint2 size(drawable.get_width(), drawable.get_height());
    uint2 lo = boundary(p, size, grid);
    uint2 hi = boundary(p + 1, size, grid);
    for (uint y = lo.y; y < hi.y; ++y)
        for (uint x = lo.x; x < hi.x; ++x) {
            uint2 q(x, y);
            real.write(drawable.read(q), q);
        }
}

// When the drawable can be read and written in place, no full-size copy
// is needed before inference. Preserve the exact source during composition.
kernel void reduceDirect(depth2d<float, access::read> z [[texture(0)]],
                         texture2d<float, access::read> packed [[texture(1)]],
                         texture2d<float, access::write> depth [[texture(2)]],
                         texture2d<half, access::write> motion [[texture(3)]],
                         texture2d<half> clean [[texture(4)]],
                         texture2d<half, access::write> color [[texture(5)]],
                         uint2 p [[thread_position_in_grid]]) {
    reduceInputs(z, packed, depth, motion, clean, color, p);
}

// The 2x solver supplies the halfway image. Recover only high frequencies
// from the native clean image at its motion-compensated position. Reduce the
// correction when the color or motion doesn't agree, e.g. at disocclusions.
inline half4 reconstruct(texture2d<half> prediction, texture2d<half> clean, half4 native,
                         texture2d<half> reduced, texture2d<half> motion, uint2 p, uint2 outputSize) {
    uint2 src = p;
    constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 size = float2(outputSize);
    float2 uv = (float2(src) + 0.5f) / size;
    // A rounded Spatial target can differ slightly from the actual drawable.
    half3 current;
    if (all(outputSize == uint2(clean.get_width(), clean.get_height())))
        current = clean.read(src).rgb;
    else
        current = clean.sample(bilinear, uv).rgb;
    if (any(abs(native.rgb - current) > half(1.5 / 255.0)))
        return native;
    half3 base = prediction.sample(bilinear, uv).rgb;
    // motion is the normalized current -> previous displacement. Backtrace
    // from the midpoint to the current frame, then refine once.
    float2 first = 0.5f * float2(motion.sample(nearest, uv).xy);
    // At zero motion the refinement samples the very same vector and the
    // detail tap lands on the current pixel. Reuse both reads for still tiles.
    bool still = all(first == 0.f);
    float2 refined = still ? first : 0.5f * float2(motion.sample(nearest, uv - first).xy);
    float2 coord = uv - refined;
    half3 low = reduced.sample(bilinear, coord).rgb;
    half3 high = still ? current : clean.sample(bilinear, coord).rgb;
    half3 err = abs(base - low);
    half agreement = 1.h - smoothstep(0.025h, 0.20h, max(err.r, max(err.g, err.b)));
    float2 residual = abs((first - refined) * size);
    half trust = 1.h - half(smoothstep(0.75f, 4.f, max(residual.x, residual.y)));
    // A coarser solve can leak small color errors onto fine strokes. Attenuate
    // that residual only where color and motion both agree. Occlusion and
    // inconsistent motion still use the solver prediction.
    half confidence = agreement * trust;
    half residualWeight = outputSize.x > 2 * reduced.get_width() ? 0.5h : 0.h;
    half3 rgb = base + (high - low + (low - base) * (residualWeight * confidence)) * confidence;
    return half4(saturate(rgb), native.a);
}

kernel void reconstructMidpoint(texture2d<half> prediction [[texture(0)]],
                                texture2d<half> clean [[texture(1)]],
                                texture2d<half, access::read> real [[texture(2)]],
                                texture2d<half, access::write> output [[texture(3)]],
                                texture2d<half> reduced [[texture(4)]],
                                texture2d<half> motion [[texture(5)]],
                                uint2 p [[thread_position_in_grid]]) {
    output.write(reconstruct(prediction, clean, real.read(p), reduced, motion, p, uint2(real.get_width(), real.get_height())), p);
}

// Each invocation reads exactly one pixel of the drawable before overwriting
// that pixel. Neighbouring samples always come from the separate clean image.
kernel void reconstructDirect(texture2d<half> prediction [[texture(0)]],
                              texture2d<half> clean [[texture(1)]],
                              texture2d<half, access::write> real [[texture(2)]],
                              texture2d<half, access::read_write> drawable [[texture(3)]],
                              texture2d<half> reduced [[texture(4)]],
                              texture2d<half> motion [[texture(5)]],
                              uint2 p [[thread_position_in_grid]]) {
    half4 native = drawable.read(p);
    real.write(native, p);
    drawable.write(reconstruct(prediction, clean, native, reduced, motion, p, uint2(real.get_width(), real.get_height())), p);
}


#if defined(GPM_DEVICE_TESTS)
// Opt-in measurement. Only three sums leave the GPU. Keep the previous
// real frame's sampled luma private and overwrite it on every invocation.
inline uchar intensity(half3 rgb) {
    return uchar(clamp(dot(rgb, half3(54, 183, 18)), 0.h, 255.h));
}
kernel void measureResponse(texture2d<half, access::read> real [[texture(0)]],
                            texture2d<half, access::read> middle [[texture(1)]],
                            device uchar *previous [[buffer(0)]],
                            device atomic_uint *sums [[buffer(1)]],
                            uint2 pos [[thread_position_in_grid]]) {
    uint2 p = (uint2(real.get_width(), real.get_height()) * (uint2(1398, 630) + 6 * pos)) / uint2(3456, 2160);
    uint index = pos.y * 110 + pos.x;
    int a = previous[index], b = intensity(middle.read(p).rgb), c = intensity(real.read(p).rgb);
    previous[index] = uchar(c);
    uint3 delta = simd_sum(uint3(abs(c-a), abs(b-a), abs(c-b)));
    if (simd_is_first()) {
        for (uint i = 0; i < 3; ++i)
            atomic_fetch_add_explicit(&sums[i], delta[i], memory_order_relaxed);
    }
}
#endif
