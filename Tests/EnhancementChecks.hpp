#pragma once
// Compiled only into local device-test builds. Do not write user preferences.
// The current control is restored before leaving a sequence. An explicit
// preference change, backgrounding, or losing the world camera aborts the run.
namespace Trial {
struct Stage { Option option; int value; double duration; };
static constexpr Stage detail[]={
    {Option::SceneDetail,0,5},{Option::SceneDetail,1,5},{Option::SceneDetail,2,5},
    {Option::SceneDetail,3,7},{Option::SceneDetail,0,5}
};
static constexpr Stage lighting[]={
    {Option::IndirectLight,0,4},{Option::IndirectLight,1,5},{Option::VolumetricFog,1,6},
    {Option::Reflection,2,5},{Option::Subsurface,1,9},{Option::Subsurface,0,4}
};
static constexpr Stage sampler[]={
    {Option::Anisotropy,0,3},{Option::Anisotropy,2,3},{Option::Anisotropy,4,3},
    {Option::Anisotropy,8,3},{Option::Anisotropy,16,3},{Option::Anisotropy,0,3}
};
static constexpr Stage camera[]={
    {Option::WideAngle,0,3},{Option::WideAngle,75,3},{Option::WideAngle,100,3},
    {Option::WideAngle,0,3},{Option::Distance,300,3},{Option::Distance,0,3},
    {Option::HideFog,0,3},{Option::HideFog,1,3},{Option::HideFog,0,3}
};
static constexpr Stage portrait[]={
    {Option::ClearCharacter,0,3},{Option::ClearCharacter,1,3},{Option::ClearCharacter,0,3},
    {Option::Subsurface,0,3},{Option::Subsurface,1,9},{Option::Subsurface,0,3}
};
static unsigned sampleBase;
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
    RequestWorldSample(0);
    if (current!=changed) Restore();
    current=Option::Count;
    stages=nullptr;
    Log(@"qa enhancements cancelled");
}
static void Run(NSString *command,bool world) {
    if (command) {
        Cancel();
        if ([command hasPrefix:@"detail "] && world && ActiveGame()) {
            stages=detail; count=std::size(detail); index=0; until=0; sampleBase=100;
        } else if ([command hasPrefix:@"lighting "] && world && ActiveGame()) {
            stages=lighting; count=std::size(lighting); index=0; until=0; sampleBase=200;
        } else if ([command hasPrefix:@"sampler "] && world && ActiveGame()) {
            stages=sampler; count=std::size(sampler); index=0; until=0; sampleBase=300;
        } else if ([command hasPrefix:@"camera "] && world && ActiveGame()) {
            stages=camera; count=std::size(camera); index=0; until=0; sampleBase=400;
        } else if ([command hasPrefix:@"portrait "] && world && ActiveGame()) {
            stages=portrait; count=std::size(portrait); index=0; until=0; sampleBase=500;
        }
    }
    if (!stages) return;
    if (!world || !ActiveGame() || !WorldPage()) { Cancel(); return; }
    auto now=CACurrentMediaTime();
    if (now<until) return;
    static bool captured;
    if (index && !captured) {
        RequestWorldSample(sampleBase+unsigned(index));
        captured=true; until=now+.5; return;
    }
    captured=false;
    RequestWorldSample(0);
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
