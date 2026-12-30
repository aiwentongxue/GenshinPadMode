#pragma once
#include <array>

namespace PadMode {
enum class Capability { Unknown, Native, Absent };
struct FramePolicy {
    Capability rate = Capability::Unknown, spatial = Capability::Unknown;
    bool highRefresh = false, scaler = false;
    bool taaEnabled = false, spatialEnabled = false, model = false, scene = false;
    bool lowPower = false;
    bool add120() const { return highRefresh && rate == Capability::Absent; }
    bool offerSpatial() const { return scaler && spatial == Capability::Absent; }
    bool offerANR() const { return highRefresh && !lowPower && taaEnabled && spatialEnabled && model && scene; }
};

// Keep Unity's original indices. Extra choices are presentation only.
struct FrameMenu {
    int original = 0, sixty = -1, normal120 = -1, interpolated = -1;
    bool read(const int *native, int count, const FramePolicy &policy) {
        *this = {};
        if (!native || count < 2 || count > 12) return false;
        for (int i = 0; i < count; ++i) {
            if (native[i] <= 0 || native[i] > 240) return false;
            for (int j = 0; j < i; ++j) if (native[j] == native[i]) return false;
            if (native[i] == 60) sixty = i;
            if (native[i] == 120) normal120 = i;
        }
        if (sixty < 0) return false;
        original = count;
        if (normal120 < 0 && policy.add120()) normal120 = count++;
        if (policy.offerANR()) interpolated = count;
        return true;
    }
    int shownIndex(int native,bool star,bool extra) const {
        if (native!=sixty || native<0) return native;
        if (star && interpolated>=original) return interpolated;
        if (extra && normal120>=original) return normal120;
        return native;
    }
    // A recycled row can have a correct selection but a stale native caption.
    // Never refresh the closed row while Unity is building or using its list.
    int closedIndex(int native,bool star,bool extra,bool open) const {
        if (open || native<0 || native>=original) return -1;
        return shownIndex(native,star,extra);
    }
    int nativeIndex(int selected) const {
        if (selected < 0) return -1;
        if (selected < original) return selected;
        return selected == interpolated || selected == normal120 ? sixty : -1;
    }
};
// Hold the display index for the entire caption or expanded list build.
// The game's enum is restored immediately after its original UI call.
struct FramePreview {
    int *field=nullptr;
    int native=0, shown=0;
    FramePreview()=default;
    FramePreview(int *value,int index):field(value),native(*value),shown(index) { *value=index; }
    FramePreview(const FramePreview &)=delete;
    FramePreview &operator=(const FramePreview &)=delete;
    ~FramePreview() { if (field && *field==shown) *field=native; }
};
} // namespace PadMode
