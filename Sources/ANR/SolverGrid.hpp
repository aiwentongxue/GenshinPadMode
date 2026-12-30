#pragma once
#include <cstdint>

namespace anr {
struct Extent {
    unsigned width, height;
    constexpr bool operator==(const Extent &b) const {
        return width == b.width && height == b.height;
    }
    constexpr bool operator!=(const Extent &b) const { return !(*this == b); }
};

// Unity can round the window in points, multiply by the content scale
// (up to 3), then align to even pixels. Use this tolerance only between
// separately rounded passes. Attachments read at the same pixel position
// must match exactly. Sampling always uses the actual texture dimensions.
constexpr bool closeAxis(unsigned a, unsigned b) {
    return a && b && (a > b ? a - b : b - a) <= 3;
}
constexpr bool nearSize(Extent a, Extent b) {
    return closeAxis(a.width, b.width) && closeAxis(a.height, b.height);
}

// The camera can be a different size from both Spatial and the display.
// Keep the inference grid stable across in-game changes to render scale.
constexpr unsigned solverScale(unsigned width, unsigned height) {
    // Leave room for a native-size UI and the original render targets.
    return uint64_t(width)*height>2560ull*1080ull ? 3 : 2;
}

// Dynamic FG-V.B20 model bounds. Only the inference textures are clamped.
// Sampling is normalized independently along each axis, including for a
// very small window, portrait display, or a partial last tile.
constexpr unsigned axis(unsigned pixels, unsigned scale, unsigned minimum, unsigned maximum) {
    const unsigned n = pixels / scale + (pixels % scale != 0);
    return n < minimum ? minimum : n > maximum ? maximum : n;
}
constexpr Extent solverSize(Extent output) {
    // On wide phone displays the short side can reach the model's lower
    // bound while preserving the camera aspect. Never undersample by more
    // than 3.5 on either axis. Keep one grid for the entire session so a
    // thermal state change never forces a GPU graph rebuild in gameplay.
    if (output.height>=1080 && output.height<=1440 &&
        output.width>=2*output.height && output.width<=3*output.height) {
        const unsigned h=output.height<=1260 ? 360 : (2*output.height+55)/56*8;
        const unsigned w=(output.width*h+8*output.height-1)/(8*output.height)*8;
        return {w,h};
    }
    const unsigned scale = solverScale(output.width, output.height);
    return {axis(output.width, scale, 640, 7680), axis(output.height, scale, 360, 4320)};
}
} // namespace anr
