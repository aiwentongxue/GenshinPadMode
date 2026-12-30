#pragma once

namespace anr {
// The caller obtains the previous capture from this command buffer only.
// A lighting pass can load the very same depth after TAA, before Spatial.
// A clear, a different attachment or a new geometry pass starts over.
struct CameraPass {
    bool geometry, sameDepth, loadsDepth, spatialDone;
    constexpr bool continuesCapture() const {
        return !geometry && sameDepth && loadsDepth && !spatialDone;
    }
};
}
