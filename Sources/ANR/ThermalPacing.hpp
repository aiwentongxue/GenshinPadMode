#pragma once
#include <cmath>
#include <cstdint>

namespace anr {
// One presentation per original game drawable. The extra ANR drawable
// must never count towards the input cadence, even if it was presented.
struct ThermalPacing {
    static constexpr double slow=52, stable=56, hotSeconds=3, slowSeconds=5, resumeSeconds=8;
    bool paused=false;
    double start=-1, consecutive=0, fps=0;
    uint64_t first=0;

    void interrupt() {
        start=-1;
        consecutive=0;
    }
    // Sample only while checking for a sustained slowdown or a recovery.
    // No toggling for isolated slow frames, menus or time spent suspended.
    bool update(bool selected,bool gameplay,bool hot,double now,uint64_t frames) {
        if (!selected) paused=false;
        if (!selected || !gameplay || (hot && paused) || !std::isfinite(now) || now<0) {
            interrupt();
            return false;
        }
        double dt=now-start;
        if (start<0 || dt<0 || dt>2.5 || frames<first) {
            consecutive=0;
            start=now;
            first=frames;
            return true;
        }
        if (dt<1) return true;
        fps=double(frames-first)/dt;
        first=frames;
        start=now;
        const bool qualifying=paused ? fps>=stable : (fps>0 && fps<slow);
        consecutive=qualifying ? consecutive+dt : 0;
        // GPU load can halve the input rate while the OS still reports
        // nominal temperature. Allow a longer grace period in that case.
        if (consecutive<(paused ? resumeSeconds : (hot ? hotSeconds : slowSeconds))) return true;
        paused=!paused;
        interrupt();
        return false;
    }
};
}
