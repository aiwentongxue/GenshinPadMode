#include "../Sources/InputState.hpp"
#include "../Sources/MapTouchState.hpp"
#include <cassert>

using PadMode::InputState;
using PadMode::UnityKey;

int main() {
    using PadMode::GamePointerUse;
    using PadMode::PointerUse;
    static_assert(GamePointerUse(PointerUse::Camera, true, false, false, false) == PointerUse::Camera);
    static_assert(GamePointerUse(PointerUse::Camera, true, false, true, false) == PointerUse::Option);
    static_assert(GamePointerUse(PointerUse::Camera, false, false, false, false) == PointerUse::Menu);
    static_assert(GamePointerUse(PointerUse::Menu, false, false, true, false) == PointerUse::Menu);
    static_assert(GamePointerUse(PointerUse::Menu, false, true, false, false) == PointerUse::NativeMenu);
    static_assert(GamePointerUse(PointerUse::NativeMenu, false, false, true, false) == PointerUse::NativeMenu);
    static_assert(GamePointerUse(PointerUse::NativeMenu, false, true, false, false, false) == PointerUse::Menu);
    static_assert(GamePointerUse(PointerUse::Camera, true, false, true, false, false) == PointerUse::Option);
    static_assert(GamePointerUse(PointerUse::Option, true, false, true, true) == PointerUse::Shortcut);
    static_assert(PadMode::WantsPointerLock(PointerUse::Camera));
    static_assert(PadMode::WantsPointerLock(PointerUse::Menu));
    static_assert(!PadMode::WantsPointerLock(PointerUse::NativeMenu));
    static_assert(PadMode::WantsPointerLock(PointerUse::Option));
    static_assert(PadMode::WantsPointerLock(PointerUse::Shortcut));
    static_assert(!PadMode::WantsPointerLock(PointerUse::System));
    static_assert(PadMode::SendsRelativeMotion(PointerUse::Camera));
    static_assert(PadMode::SendsRelativeMotion(PointerUse::Shortcut));
    static_assert(!PadMode::SendsRelativeMotion(PointerUse::Menu));
    static_assert(!PadMode::SendsRelativeMotion(PointerUse::NativeMenu));
    static_assert(!PadMode::SendsRelativeMotion(PointerUse::Option));
    static_assert(!PadMode::SendsRelativeMotion(PointerUse::System));
    static_assert(PadMode::GameWheelAxes(2.5f, 0, PointerUse::Camera, false) == std::make_pair(0.0f, 2.5f));
    static_assert(PadMode::GameWheelAxes(0, -3, PointerUse::Camera, false) == std::make_pair(0.0f, -3.0f));
    static_assert(PadMode::GameWheelAxes(2, 0, PointerUse::NativeMenu, false) == std::make_pair(2.0f, 0.0f));
    static_assert(PadMode::GameWheelAxes(-2, 0, PointerUse::Menu, false) == std::make_pair(0.0f, -2.0f));
    static_assert(PadMode::GameWheelAxes(2, 3, PointerUse::Menu, false) == std::make_pair(2.0f, 3.0f));
    static_assert(PadMode::GameWheelAxes(2, 0, PointerUse::NativeMenu, true) == std::make_pair(0.0f, 2.0f));
    PadMode::InteractionWheel wheel;
    wheel.push(0.1f, 1.0);
    wheel.push(0.1f, 1.01);
    wheel.push(-0.1f, 1.02);
    assert(wheel.take(1.03) == 1);
    assert(wheel.take(1.04) == 0);
    assert(wheel.take(1.05) == 1);
    assert(wheel.take(1.06) == 0);
    assert(wheel.take(1.07) == -1);
    wheel.push(2.0f, 1.10);
    assert(wheel.take(1.40) == 0 && !wheel.pending());

    assert(wheel.pushMenuStep(-0.017f, 2.0));
    assert(!wheel.pushMenuStep(-10.1f, 2.01));
    assert(wheel.take(2.02) == -1);
    assert(wheel.take(2.03) == 0 && !wheel.pending());
    assert(wheel.pushMenuStep(-12.0f, 2.08));
    assert(wheel.pushMenuStep(17.0f, 2.09));
    assert(wheel.take(2.10) == -1);
    assert(wheel.take(2.11) == 0);
    assert(wheel.take(2.12) == 1);

    DesktopMapTouchState drag;
    assert(drag.sample(1, 1, true, true, false, true, 100, 100).count == 0);
    assert(drag.sample(2, 2, true, true, true, true, 100, 100).touch.phase == DesktopMapTouchState::Began);
    const auto moved = drag.sample(3, 3, true, true, true, true, 140, 125).touch;
    assert(moved.phase == DesktopMapTouchState::Moved && moved.deltaPosition.x == 40 && moved.deltaPosition.y == 25);
    assert(drag.sample(4, 4, true, true, false, true, 140, 125).touch.phase == DesktopMapTouchState::Ended);
    assert(drag.sample(5, 5, true, true, true, true, 140, 125).touch.phase == DesktopMapTouchState::Began);
    assert(drag.sample(6, 6, true, false, true, true, 140, 125).touch.phase == DesktopMapTouchState::Cancelled);
    assert(drag.sample(7, 7, true, true, true, true, 140, 125).count == 0);

    static_assert(UnityKey(26) == 'w');
    static_assert(UnityKey(225) == 304);
    static_assert(UnityKey(226) == 308 && UnityKey(230) == 307);
    static_assert(UnityKey(41) == 27);
    static_assert(UnityKey(144) == 0);

    InputState state;
    assert(state.update('w', true, true));
    assert(!state.update('w', true, true));
    state.committed['w'] = true;
    state.cancel();
    state.cancel();
    assert(state.edges.size() == 1 && state.edges[0].first == 'w' && !state.edges[0].second);
    assert(!state.update('w', true, true));
    assert(!state.update('w', false, true));
    assert(state.update('w', true, true));

    assert(state.update(323, true, true));
    state.committed[323] = true;
    state.forget(323, InputState::KeyCount);
    assert(!state.physical[323]);
    assert(state.physical['w'] && state.blocked['w']);
    assert(state.edges.size() == 2);

    InputState uncommitted;
    assert(uncommitted.update('a', true, true));
    uncommitted.cancel();
    assert(uncommitted.edges.empty());

    InputState click;
    assert(click.update(323, true, true));
    assert(click.update(323, false, true));
    assert(click.update('w', true, true));
    auto pressed = click.takeFrameEdges(true);
    assert(pressed.size() == 2 && pressed[0] == std::make_pair(323, true));
    assert(pressed[1] == std::make_pair(static_cast<int>('w'), true));
    assert(click.committed[323]);
    auto released = click.takeFrameEdges(true);
    assert(released.size() == 1 && released[0] == std::make_pair(323, false));
    assert(!click.committed[323] && click.committed['w']);
    click.cancel();
    auto handoff = click.takeFrameEdges(false);
    assert(handoff.size() == 1 && handoff[0] == std::make_pair(static_cast<int>('w'), false));
    assert(!click.committed['w'] && click.blocked['w']);

    click.setPointerUse(PointerUse::System, PointerUse::NativeMenu);
    assert(!click.hasPosition);
    assert(click.recordAbsolutePointer(PointerUse::NativeMenu, false, 0.75f, 0.25f));
    assert(!click.recordAbsolutePointer(PointerUse::NativeMenu, true, 0.0f, 0.0f));
    assert(!click.movePointer(PointerUse::NativeMenu, 1.0f, 1.0f));
    assert(click.x == 0.75f && click.y == 0.25f);
    click.setPointerUse(PointerUse::NativeMenu, GamePointerUse(PointerUse::NativeMenu, false, true, true, false));
    assert(click.hasPosition && click.x == 0.75f && click.y == 0.25f);
    assert(click.recordAbsolutePointer(PointerUse::NativeMenu, false, 0.125f, 0.75f));
    click.setPointerUse(PointerUse::NativeMenu, PointerUse::NativeMenu);
    assert(click.hasPosition && click.x == 0.125f && click.y == 0.75f);

    click.dx = 20;
    click.setPointerUse(PointerUse::NativeMenu, PointerUse::Camera);
    assert(click.x == 0.5f && click.y == 0.5f && click.dx == 0);
    assert(!click.recordAbsolutePointer(PointerUse::Camera, false, 0.9f, 0.1f));
    assert(!click.movePointer(PointerUse::Camera, 1.0f, -1.0f));
    assert(click.x == 0.5f && click.y == 0.5f);

    click.setPointerUse(PointerUse::Camera, PointerUse::Menu);
    assert(click.hasPosition && click.x == 0.5f && click.y == 0.5f);
    assert(!click.recordAbsolutePointer(PointerUse::Menu, false, 0.9f, 0.1f));
    assert(click.movePointer(PointerUse::Menu, 0.125f, -0.25f));
    click.setPointerUse(PointerUse::Menu, GamePointerUse(PointerUse::Menu, false, false, true, false));
    assert(click.x == 0.625f && click.y == 0.25f);
    click.setPointerUse(PointerUse::Menu, GamePointerUse(PointerUse::Menu, true, false, true, false));
    assert(click.hasPosition && click.x == 0.5f && click.y == 0.5f);
    click.setPointerUse(PointerUse::Option, PointerUse::Menu);
    click.setPointerUse(PointerUse::Menu, PointerUse::Camera);

    click.setPointerUse(PointerUse::Camera, PointerUse::Option);
    assert(click.hasPosition && click.x == 0.5f && click.y == 0.5f);
    assert(!click.recordAbsolutePointer(PointerUse::Option, false, 0.9f, 0.1f));
    assert(click.movePointer(PointerUse::Option, -0.25f, 0.125f));
    assert(click.x == 0.25f && click.y == 0.625f && click.dx == 0 && click.dy == 0);
    click.setPointerUse(PointerUse::Option, PointerUse::Option);
    assert(click.x == 0.25f && click.y == 0.625f);
    assert(click.movePointer(PointerUse::Option, -1.0f, 1.0f));
    assert(click.x == 0.0f && click.y == 1.0f);
    click.setPointerUse(PointerUse::Option, PointerUse::Camera);
    assert(click.x == 0.5f && click.y == 0.5f);
    click.systemPointerPosition.reset();
    click.setPointerUse(PointerUse::Camera, PointerUse::Option);
    assert(click.hasPosition && click.x == 0.5f && click.y == 0.5f);

    click.setPointerUse(PointerUse::Option, PointerUse::Shortcut);
    assert(!click.recordAbsolutePointer(PointerUse::Shortcut, false, 0.9f, 0.1f));
    assert(click.x == 0.5f && click.y == 0.5f);
    assert(click.movePointer(PointerUse::Shortcut, 1.0f, -1.0f));
    assert(click.x == 1.0f && click.y == 0.0f);
    click.setPointerUse(PointerUse::Shortcut, PointerUse::Option);
    assert(click.x == 1.0f && click.y == 0.0f);
    click.setPointerUse(PointerUse::Option, PointerUse::NativeMenu);
    assert(click.x == 0.9f && click.y == 0.1f);
    click.cancel();
    assert(!click.hasPosition);
    click.setPointerUse(PointerUse::Camera, PointerUse::Camera);
    assert(click.hasPosition && click.x == 0.5f && click.y == 0.5f);
    return 0;
}
