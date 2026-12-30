#include "../Sources/FramePolicy.hpp"
#include <cassert>
using namespace PadMode;

int main() {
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
