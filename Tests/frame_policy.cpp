#include "../Sources/FramePolicy.hpp"
#include "../Sources/ANR/ThermalPacing.hpp"
#include <cassert>
using namespace PadMode;

int main() {
    {
        anr::ThermalPacing heat;
        double now=0;
        uint64_t count=0;
        auto window=[&](unsigned rate,bool hot=true,bool world=true,bool selected=true) {
            now+=1;
            count+=rate;
            return heat.update(selected,world,hot ? 2 : 1,now,count);
        };
        for (int i=0;i<20;++i) assert(!window(40,false,true,false) && !heat.paused);
        assert(window(44));
        assert(window(44) && window(44));
        assert(window(52) && !heat.paused);
        assert(window(45) && window(45));
        assert(!window(0,true,false) && !heat.paused);
        assert(window(40) && window(40) && window(40));
        assert(!window(40) && heat.paused);
        for (int i=0;i<30;++i) assert(!window(60) && heat.paused);
        assert(window(60,false));
        for (int i=0;i<7;++i) assert(window(60,false) && heat.paused);
        assert(window(55,false) && heat.paused);
        assert(window(60,false));
        assert(!window(60,false,false) && heat.paused);
        for (int i=0;i<8;++i) assert(window(56,false) && heat.paused);
        assert(!window(56,false) && !heat.paused);
        assert(window(38) && window(38) && window(38));
        now+=120;
        assert(window(38) && !heat.paused);
        assert(window(36) && window(36) && !window(36) && heat.paused);
        assert(!window(60,true,true,false) && !heat.paused);
        for (int i=0;i<20;++i) assert(window(0) && !heat.paused);
        assert(heat.update(true,true,2,now-1,1));
        assert(!heat.update(true,true,2,NAN,2) && !heat.paused);
        // A real GPU-bound sequence had 30 game frames per second while
        // nominal. Ignore a transient dip, then pause on sustained load.
        for (int i=0;i<5;++i) assert(window(30,false) && !heat.paused);
        assert(window(60,false));
        for (int i=0;i<4;++i) assert(window(30,false) && !heat.paused);
        assert(!window(30,false) && heat.paused);
        for (int i=0;i<12;++i) assert(window(54,false) && heat.paused);
        assert(!window(60,true) && heat.paused);
        for (int i=0;i<8;++i) assert(window(60,false) && heat.paused);
        assert(!window(60,false) && !heat.paused);
        // Reproduce the Air's 34 -> 60 -> 34 cycle at the same temperature.
        for (int wait : {30,60,120,120}) {
            for (int i=0;i<5;++i) assert(window(34,false) && !heat.paused);
            assert(!window(34,false) && heat.paused && heat.recoverySeconds()==wait);
            for (int i=0;i<wait;++i) assert(window(60,false) && heat.paused);
            assert(!window(60,false) && !heat.paused);
        }
        for (int i=0;i<6;++i) window(34,false);
        assert(heat.paused && heat.recoverySeconds()==120);
        for(int i=0;i<8;++i) {
            count+=60;
            assert(heat.update(true,true,0,++now,count) && heat.recoverySeconds()==8);
        }
        count+=60;
        assert(!heat.update(true,true,0,++now,count) && !heat.paused);
        for (int i=0;i<25;++i) window(60,false);
        for (int i=0;i<5;++i) window(34,false);
        assert(heat.paused && heat.recoverySeconds()==8);
        assert(!window(60,false,true,false) && !heat.paused);
    }
    {
        // Match RefreshGraphics' 350 ms timer. In the non-diagnostic build,
        // the drawable handler counts originals only while requested.
        anr::ThermalPacing pacing;
        bool observe=false;
        double time=0, originals=0;
        auto sample=[&](double rate,int heat,bool world=true) {
            time+=.35;
            if (observe) originals+=rate*.35;
            observe=pacing.update(true,world,heat,time,uint64_t(originals));
        };
        for (int i=0;i<60;++i) sample(60,1);
        assert(!pacing.paused && observe);
        for (int i=0;i<21;++i) sample(34,1);
        assert(pacing.paused && pacing.recoverySeconds()==8);
        for (int i=0;i<36;++i) sample(60,2);
        assert(pacing.paused && !observe);
        for (int i=0;i<19;++i) sample(60,1);
        assert(pacing.paused && observe);
        sample(60,1,false);
        time+=150;
        for (int i=0;i<23;++i) sample(60,1);
        assert(pacing.paused && observe);
        for (int i=0;i<4;++i) sample(60,1);
        assert(!pacing.paused);
        for (int i=0;i<21;++i) sample(34,1);
        assert(pacing.paused && pacing.recoverySeconds()==30);
        for (int i=0;i<70;++i) sample(60,1);
        assert(pacing.paused);
        for (int i=0;i<25;++i) sample(60,1);
        assert(!pacing.paused);
        for (int i=0;i<21;++i) sample(34,1);
        assert(pacing.paused && pacing.recoverySeconds()==60);
        assert(!pacing.update(false,true,1,time,uint64_t(originals)));
        assert(!pacing.paused && pacing.recoverySeconds()==8 && pacing.relapses==0);
    }
    FramePolicy policy{};
    {
        constexpr int rates[]{30,60,120};
        FrameMenu m;
        assert(m.read(rates,3,{Capability::Native,Capability::Native,true,true,true,true,true,true}));
        int game=1;
        for (int pass=0;pass<3;++pass) {
            int text=game; // Unity reuses the same row and overwrites the caption on entry.
            { FramePreview caption(&game,m.closedIndex(game,true,false,false)); text=game; }
            assert(text==3 && game==1);
            assert(m.closedIndex(game,true,false,true)==-1);
            assert(game==1);
            { FramePreview expanded(&game,m.shownIndex(game,true,false)); assert(game==3); }
            assert(game==1);
        }
        assert(m.shownIndex(game,false,false)==1);
        assert(m.shownIndex(2,true,false)==2);
        assert(m.shownIndex(0,true,false)==0);
        assert(m.closedIndex(0,true,false,false)==0);
        assert(m.closedIndex(2,true,false,false)==2);
        assert(m.closedIndex(-1,true,false,false)==-1);
        assert(m.closedIndex(3,true,false,false)==-1);
        assert(m.closedIndex(1,false,false,false)==1);
        { FramePreview preview(&game,3); game=2; }
        assert(game==2);
    }
    assert(!policy.add120() && !policy.offerSpatial() && !policy.offerANR());
    policy.highRefresh = policy.scaler = true;
    assert(!policy.add120() && !policy.offerSpatial());
    for (bool nativeRate : {false,true}) for (bool nativeSpatial : {false,true}) {
        policy.rate = nativeRate ? Capability::Native : Capability::Absent;
        policy.spatial = nativeSpatial ? Capability::Native : Capability::Absent;
        assert(policy.add120() == !nativeRate && policy.offerSpatial() == !nativeSpatial);
        for (unsigned mask=0; mask<16; ++mask) {
            policy.model=mask&1; policy.scene=mask&2; policy.taaEnabled=mask&4; policy.spatialEnabled=mask&8;
            const int rates[] = {24,30,45,60,120};
            const int count = nativeRate ? 5 : 4;
            FrameMenu menu;
            assert(menu.read(rates,count,policy));
            assert(menu.normal120==4 && menu.sixty==3 && menu.original==count);
            assert(menu.interpolated == (mask==15 ? 5 : -1));
            auto saving=policy;
            saving.lowPower=true;
            FrameMenu hidden;
            assert(hidden.read(rates,count,saving) && hidden.interpolated==-1);
            assert(hidden.normal120==menu.normal120 && hidden.original==menu.original);
            assert(hidden.closedIndex(3,true,false,false)==3);
            assert(menu.closedIndex(3,true,false,false)==(mask==15?5:3));
            assert(menu.closedIndex(3,false,true,false)==(nativeRate?3:4));
            for(int i=0;i<count;++i) assert(menu.nativeIndex(i)==i);
            if(!nativeRate) assert(menu.nativeIndex(4)==3);
            assert(menu.nativeIndex(5)==(mask==15?3:-1));
            assert(menu.nativeIndex(-1)==-1 && menu.nativeIndex(6)==-1);
        }
    }
    policy.highRefresh=policy.scaler=false;
    policy.rate=policy.spatial=Capability::Absent;
    assert(!policy.add120() && !policy.offerSpatial() && !policy.offerANR());
    FrameMenu menu;
    const int invalid[] = {30,30,60};
    assert(!menu.read(invalid,3,policy));
    const int noSixty[] = {24,30,45};
    assert(!menu.read(noSixty,3,policy));
    const int shortList[] = {30,60};
    assert(menu.read(shortList,2,policy) && menu.normal120==-1 && menu.interpolated==-1);
}
