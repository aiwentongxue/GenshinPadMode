#pragma once
#include <cmath>
#include <cstdint>

namespace anr {
// One presentation per original game drawable. The extra ANR drawable
// must never count towards the input cadence, even if it was presented.
struct ThermalPacing {
    static constexpr double slow=52, stable=56, hotSeconds=3, slowSeconds=5, resumeSeconds=8;
    bool paused=false;
    double start=-1, consecutive=0, fps=0, resumedAt=-1;
    int failedHeat=-1, relapses=0;
    uint64_t first=0;

    int recoverySeconds() const {
        return relapses ? (30 << (relapses-1)) : int(resumeSeconds);
    }
    void interrupt() {
        start=-1;
        consecutive=0;
    }
    // Sample only while checking for a sustained slowdown or a recovery.
    // No toggling for isolated slow frames, menus or time spent suspended.
    bool update(bool selected,bool gameplay,int heat,double now,uint64_t frames) {
        if (!selected) { *this={}; return false; }
        const bool hot=heat>=2;
        if (paused && relapses && heat<failedHeat) {
            // Genuine cooling allows the normal recovery test again.
            relapses=0;
            interrupt();
        }
        if (!gameplay || (hot && paused) || !std::isfinite(now) || now<0) {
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
        if (consecutive<(paused ? recoverySeconds() : (hot ? hotSeconds : slowSeconds))) return true;
        if (paused) {
            resumedAt=now;
        } else {
            // Native 60 without the model does not imply the GPU has room
            // for it. Back off when re-enabling it quickly causes another
            // slowdown. Bound retries and never count menu/background time.
            const bool immediate=resumedAt>=0 && now>=resumedAt && now-resumedAt<=20;
            relapses=immediate ? (relapses<3 ? relapses+1 : 3) : 0;
            failedHeat=heat;
            resumedAt=-1;
        }
        paused=!paused;
        interrupt();
        return false;
    }
};
}
