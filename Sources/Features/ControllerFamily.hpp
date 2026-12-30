#pragma once
// Based on aiwentongxue/GenshinDesktopMode controller_ui_policy.h.
#include <cstdint>
namespace DesktopControllerUI {
enum class Model : uint8_t {Unknown, Xbox, DualShock, DualSense, PlayStation};
enum class Transport : uint8_t {Unknown, USB, Bluetooth};
enum class Skin : uint8_t {Native, Xbox, PSColored, PSWhite};
enum class Preference : int {Automatic, White, Colored};

constexpr Skin Resolve(Model model,Transport transport,Preference choice=Preference::Automatic) {
    if (model==Model::Xbox) return Skin::Xbox;
    if (model==Model::DualShock || model==Model::PlayStation) return Skin::PSColored;
    if (model!=Model::DualSense) return Skin::Native;
    if (choice==Preference::Colored) return Skin::PSColored;
    if (choice==Preference::White) return Skin::PSWhite;
    // The iOS GameController profiles do not always specify a transport.
    // Prefer the DualSense atlas then, with an explicit color choice in the gear.
    return transport==Transport::Bluetooth ? Skin::PSColored : Skin::PSWhite;
}
}
