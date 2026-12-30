#include "../Sources/Options.hpp"
#include "../Sources/InputState.hpp"
#include "../Sources/RenderTrial.hpp"
#include "../Sources/Features/DialoguePulse.hpp"
#include "../Sources/Features/TeleportTransition.hpp"
#include "../Sources/ANR/SolverGrid.hpp"
#include "../Sources/Features/WorldOptions.hpp"
#include "../Sources/Features/SceneDetailPolicy.hpp"
#include <cassert>
#include <string_view>

using namespace PadMode;
int main() {
    static_assert(OptionCount==16);
    {
        FogControl fog;
        using Change=FogControl::Change;
        assert(fog.plan(true,18,false)==Change::none);
        fog.confirmed(true,18,false);
        assert(fog.plan(true,19,true)==Change::hide);
        fog.confirmed(true,19,true);
        assert(fog.plan(false,0,false)==Change::none && fog.needsUpdate(false));
        assert(fog.plan(false,18,false)==Change::none);
        assert(fog.plan(false,19,false)==Change::restore);
        fog.confirmed(false,19,true);
        assert(!fog.needsUpdate(false));
        assert(fog.plan(true,19,true)==Change::hide);
        fog.confirmed(true,19,true);
        assert(fog.plan(false,19,true)==Change::none);
        fog.confirmed(false,19,false);
        assert(!fog.needsUpdate(false));
    }
    {
        using namespace SceneDetailPolicy;
        static_assert(Admit(Preset::native,0) && Admit(Preset::medium,2*GiB));
        static_assert(!Admit(Preset::veryHigh,2*GiB) && Admit(Preset::veryHigh,4*GiB));
        static_assert(Pressure(GiB) && !Pressure(2*GiB));
        AssetRatios::Fields base{1,1,1,0,1,1,3};
        AssetRatios asset(base);
        auto now=asset.Update(base,Preset::high);
        assert(now[0]==2.2f && now[1]==3 && now[3]==0 && now[6]==3);
        now[1]=0.75f;
        now=asset.Update(now,Preset::veryHigh);
        assert(now[0]==3 && now[1]==4 && now[3]==0);
        base[1]=0.75f;
        assert(asset.Update(now,Preset::native)==base);
        const GrassRanges table{120,95,80,60,50,0};
        const auto mid=GrassViewRanges(table,Preset::medium), high=GrassViewRanges(table,Preset::high);
        const auto top=GrassViewRanges(table,Preset::veryHigh);
        assert(mid[0]==144 && high[0]==180 && top[0]==200 && top[1]==171 && top[5]==0);
        assert(GrassViewRanges(table,Preset::native)==table);
        assert(GrassQualityLevel(2,Preset::veryHigh,12*GiB)==5);
        assert(GrassQualityLevel(2,Preset::veryHigh,8*GiB)==2);
        assert(GrassQualityLevel(3,Preset::native,12*GiB)==3);
        CameraRange range;
        assert(range.target(0,Preset::high)==0);
        assert(range.target(2.5f,Preset::medium)==2.5f);
        assert(range.target(1,Preset::medium)==1.2f);
        range.readBack(1.2f);
        assert(range.target(1.2f,Preset::high)==1.5f);
        range.readBack(1.5f);
        assert(range.target(1.5f,Preset::veryHigh)==1.8f);
        range.readBack(1.8f);
        assert(range.target(1.8f,Preset::native)==1);
        assert(range.target(.8f,Preset::native)==.8f);
        assert(range.target(1.75f,Preset::veryHigh)==2);
        range.readBack(1.9f);
        assert(range.target(1.9f,Preset::native)==1.75f);
        AssetDiscovery scan;
        assert(scan.NeedsScan({},0));
        scan.DidScan({},1,true);
        assert(!scan.NeedsScan({},2) && scan.NeedsScan({},5));
        SceneAssets scene{101,3,0,0};
        assert(scan.NeedsScan(scene,3));
        scan.DidScan(scene,3,true);
        assert(!scan.NeedsScan(scene,300));
        ++scene.revision;
        assert(scan.NeedsScan(scene,301));
        const GrassLodDistances distances{4,10,40,60,99};
        const auto adjusted=ScaleGrassLodDistances(distances,{1,1,1,1,0},1.5f);
        assert(adjusted[3]==90 && adjusted[4]==99);
        assert(ScaleGrassLodDistances(distances,{1,2,1,1,1},1.5f)==distances);
    }
    for (size_t i=0; i<OptionCount; ++i) {
        auto id=static_cast<Option>(i);
        assert(IsValid(id,0) && !IsValid(id,-1) && !IsValid(id,301));
        for (size_t j=i+1;j<OptionCount;++j)
            assert(std::string_view(OptionKeys[i])!=OptionKeys[j]);
    }
    assert(!IsValid(Option::Count,0));
    for(int i=1;i<=300;++i) {
        assert(IsValid(Option::Distance,i)==(i>=60));
        assert(IsValid(Option::WideAngle,i)==(i>=45 && i<=100));
        assert(IsValid(Option::Anisotropy,i)==(i==2 || i==4 || i==8 || i==16));
    }
    assert(ActionForKey(UnityKey(66))==QuickAction::Dialogue);
    assert(ActionForKey(UnityKey(67))==QuickAction::Expedition);
    assert(ActionForKey(UnityKey(68))==QuickAction::None);
    assert(ActionForKey(UnityKey(69))==QuickAction::Craft);
    for(auto id:{QuickAction::Dialogue,QuickAction::Expedition,QuickAction::Craft}) {
        ShortcutState s;
        assert(s.update(id,true,1,0,true));
        assert(!s.update(id,true,2,.01,true));
        assert(!s.update(id,true,1,2,true));
        assert(!s.update(id,false,1,2.1,true));
        assert(!s.update(id,true,1,2.2,true));
        s.update(id,false,1,2.3,true);
        s.update(id,false,2,2.4,true);
        assert(!s.update(id,true,2,2.5,false));
        s.update(id,false,2,2.6,true);
        assert(s.update(id,true,2,2.7,true));
        s={};
        assert(s.update(id,true,1,2.8,true));
    }
    AutoInteractionPulse pulse;
    using K=AutoInteractionPulse::Key;
    assert(pulse.update(1,K::interact,false,false).down);
    assert(pulse.update(1.03,K::interact,false,false).key==K::none);
    auto released=pulse.update(1.08,K::interact,false,false);
    assert(!released.down && released.key==K::interact);
    assert(pulse.update(1.11,K::interact,false,false).key==K::none);
    assert(pulse.update(1.2,K::advanceDialogue,false,false).down);
    assert(pulse.update(1.23,K::none,false,true).key==K::none);
    assert(pulse.update(2,K::advanceDialogue,false,true).key==K::none);
    assert(pulse.update(3,K::interact,false,false).down);
    assert(pulse.update(3.01,K::none,false,false).key==K::interact);
    RenderTrial trial{};
    trial.arm(100);
    assert(!trial.confirm(1,2,0,1));
    assert(!trial.confirm(1,1,1,2));
    assert(!trial.confirm(1,1,70,4));
    assert(!trial.confirm(1,2,200,10));
    assert(!trial.confirm(1,1,201,11));
    assert(!trial.confirm(1,1,202,20));
    assert(trial.confirm(1,1,262,21) && trial.scale==0);
    assert(!trial.confirm(1,1,363,42));
    TeleportTransition transition;
    transition.sawMap(3,1);
    assert(!transition.takeShortFade(3.3,.5,1,.5,0));
    transition.sawMap(4,1);
    assert(!transition.takeShortFade(4.1,.5,1,.5,1));
    assert(transition.takeShortFade(4.1,.5,1,.5,0));
    assert(!transition.takeShortFade(4.1,.5,1,.5,0));
    assert(!transition.takeMapClose(2,4.13,.5));
    assert(transition.takeMapClose(1,4.15,.5));
    static_assert(anr::solverSize({2736,1260})==anr::Extent{912,420});
}
