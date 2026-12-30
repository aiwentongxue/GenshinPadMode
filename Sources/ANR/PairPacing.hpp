#pragma once
#include <algorithm>
#include <array>
#include <cmath>

namespace anr {
// The midpoint precedes its real frame. At full speed one refresh each
// gives 120 Hz. At sustained 30 fps a single refresh for the midpoint
// produces alternating 8/25 ms intervals instead of two 16 ms intervals.
// Delay only the real presentation, never the incoming gameplay frame.
struct PairPacing {
    std::array<double,5> intervals{};
    unsigned next=0, valid=0;

    double duration(double elapsed,bool discontinuity) {
        if (discontinuity || !std::isfinite(elapsed) || elapsed<.004 || elapsed>.065) {
            next=valid=0;
            return 0;
        }
        intervals[next]=elapsed;
        next=(next+1)%intervals.size();
        if (valid<intervals.size()) ++valid;
        if (valid<intervals.size() || elapsed<.020) return 0;
        auto recent=intervals;
        std::sort(recent.begin(),recent.end());
        // Leave scheduling margin before the next display boundary. Do
        // not use a long wait when the incoming frame rate has recovered.
        if (recent[2]>=.048 && elapsed>=.046) return .024;
        if (recent[2]>=.031 && elapsed>=.029) return .0158;
        // At ~40-48 input fps, the iPhone often shows the midpoint for
        // 8 ms and the real frame for 13-21 ms. Request just under half
        // the sustained input interval. Never hold on a fast recovery.
        if (recent[2]>=.0205) return std::min({elapsed,recent[2],.026})*.46;
        return 0;
    }
};
}
