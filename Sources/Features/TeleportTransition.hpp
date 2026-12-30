#pragma once
#include <cmath>
#include <cstdint>

// Normal map travel has two one-second UI holds. The client schedules
// the first only after its own load completes, then schedules the second
// from that callback. Keep both asynchronous callbacks, in order.
class TeleportTransition {
public:
    enum class Callback { other, fade, dismiss };
    void sawMap(double now,uintptr_t map) {
        if(owner || !map || !std::isfinite(now))return;
        lastMapFrame=now;
        lastMap=map;
    }
    // Discard only pending selections. A live loading page still needs its
    // matching ClearView, even if the menu is toggled during the load.
    void forgetMap() {
        lastMap=closingMap=0;
        lastMapFrame=shortStart=-1;
    }
    void cancelClose() { closingMap=0; shortStart=-1; }
    // Nearby travel uses a separate screen fade with two delegates. A
    // timestamp may authorize just one presentation, even on reentry.
    bool takeShortFade(double now,float fadeIn,float hold,float fadeOut,uint32_t flags) {
        const double elapsed=now-lastMapFrame;
        if(owner || !lastMap || lastMapFrame<0 || !std::isfinite(now) || !(elapsed>=0 && elapsed<=0.25) ||
           flags || fadeIn!=0.5f || hold!=1.f || fadeOut!=0.5f) return false;
        lastMapFrame=-1;
        closingMap=lastMap;
        shortStart=now;
        return true;
    }
    bool takeMapClose(uintptr_t map,double now,float seconds) {
        const double elapsed=now-shortStart;
        if(!map || closingMap!=map || owner || seconds!=0.5f || !(elapsed>=0 && elapsed<=0.08))return false;
        closingMap=0;
        return true;
    }
    bool begin(uintptr_t page,double now) {
        const double elapsed=lastMapFrame<0 ? -1 : now-lastMapFrame;
        lastMapFrame=-1;
        if (!page || !lastMap || owner || !std::isfinite(now) || !(elapsed>=0 && elapsed<=2.0)) return false;
        closingMap=0;
        owner=page;
        next=Callback::fade;
        return true;
    }
    bool owns(uintptr_t page) const { return page && page==owner; }
    bool active() const { return owner!=0; }
    float duration(uintptr_t page,Callback callback,float seconds) {
        if(!owns(page) || seconds!=1.f || callback==Callback::other || callback!=next) return seconds;
        next=callback==Callback::fade ? Callback::dismiss : Callback::other;
        return 0.f;
    }
    void finish(uintptr_t page) {
        if(owns(page)) { owner=0; next=Callback::other; }
    }
private:
    // Opaque identities only. Never dereference a retained page pointer.
    uintptr_t lastMap=0,closingMap=0;
    double lastMapFrame=-1,shortStart=-1;
    uintptr_t owner=0;
    Callback next=Callback::other;
};
