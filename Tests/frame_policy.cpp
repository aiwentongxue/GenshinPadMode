#include "../Sources/FramePolicy.hpp"
#include <cassert>
using namespace PadMode;

int main() {
    FramePolicy policy{};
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
