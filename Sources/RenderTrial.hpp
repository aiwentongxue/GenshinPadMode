#pragma once
#include <cstdint>
#include <cmath>

namespace PadMode {
// Confirm a new scale using real color/depth and presented frames. The
// saved preference may outlive a crash while Unity rebuilds render targets.
struct RenderTrial {
    int scale=0;
    uint64_t camera=0, startFrames=0;
    double started=-1;
    void arm(int value) { *this={}; scale=value; }
    bool confirm(uint64_t expected, uint64_t actual, uint64_t presented, double now) {
        if (!scale || !expected || expected!=actual || !std::isfinite(now)) {
            started=-1;
            return false;
        }
        if (started<0 || camera!=actual || now<started || presented<startFrames) {
            camera=actual;
            startFrames=presented;
            started=now;
            return false;
        }
        if (now-started<8.0 || presented-startFrames<60) return false;
        *this={};
        return true;
    }
};
}
