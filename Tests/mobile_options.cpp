#include "../Sources/Options.hpp"
#include "../Sources/InputState.hpp"
#include "../Sources/RenderTrial.hpp"
#include "../Sources/Features/DialoguePulse.hpp"
#include "../Sources/Features/TeleportTransition.hpp"
#include "../Sources/ANR/SolverGrid.hpp"
#include <cassert>
#include <string_view>

using namespace PadMode;
int main() {
    static_assert(OptionCount==16);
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
    static_assert(anr::solverSize({2736,1260})==anr::Extent{1368,630});
}
