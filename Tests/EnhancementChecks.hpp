#pragma once
// Compiled only into local device-test builds. Do not write user preferences.
// The current control is restored before leaving a sequence. An explicit
// preference change, backgrounding, or losing the world camera aborts the run.
namespace Trial {
struct Stage { Option option; int value; double duration; };
static constexpr Stage detail[]={
    {Option::Anisotropy,2,2},{Option::Anisotropy,4,2},{Option::Anisotropy,8,2},{Option::Anisotropy,16,2},
    {Option::Anisotropy,0,1},{Option::SceneDetail,1,4},{Option::SceneDetail,2,4},
    {Option::SceneDetail,3,6},{Option::SceneDetail,0,2}
};
static const Stage *stages;
static size_t index, count;
static double until;
static Option current=Option::Count;
static int previous;
static void Restore() {
    if (current==Option::Count) return;
    auto control=current;
    current=Option::Count;
    if (!ApplyOption(control,previous)) Log(@"qa failed restore %s",OptionKeys[size_t(control)]);
}
static void Cancel(Option changed=Option::Count) {
    if (!stages) return;
    if (current!=changed) Restore();
    current=Option::Count;
    stages=nullptr;
    Log(@"qa enhancements cancelled");
}
static void Run(NSString *command,bool world) {
    if (command) {
        Cancel();
        if ([command hasPrefix:@"detail "] && world && ActiveGame()) {
            stages=detail; count=std::size(detail); index=0; until=0;
        }
    }
    if (!stages) return;
    if (!world || !ActiveGame() || !WorldPage()) { Cancel(); return; }
    auto now=CACurrentMediaTime();
    if (now<until) return;
    if (index==count || current!=stages[index].option) Restore();
    if (index==count) {
        Log(@"qa enhancements complete");
        stages=nullptr;
        return;
    }
    auto next=stages[index++];
    if (current!=next.option) {
        current=next.option;
        previous=Value(current);
    }
    bool ok=ApplyOption(current,next.value);
    Log(@"qa enhancement %s=%d applied=%d",OptionKeys[size_t(current)],next.value,ok);
    until=now+next.duration;
}
}
