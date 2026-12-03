#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="$HOME/Library/Caches/com.iven.genshinpadmode/frameworks"
if [[ $# -gt 0 ]]; then output="$1"; fi
mkdir -p "$output"
output="$(cd "$output" && pwd)"
stage="$(mktemp -d "$output/.framework.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
framework="$stage/GenshinPadMode.framework"
mkdir -p "$framework"
python3 "$root/Scripts/layouts.py" "$stage/GameLayouts.hpp" \
    "$root/Sources/Framework-Info.plist" "$framework/Info.plist"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
diagnostics=()
if [[ -v GPM_DEVICE_TESTS && "$GPM_DEVICE_TESTS" == "1" ]]; then
    diagnostics+=(-DGPM_DEVICE_TESTS=1 "$root/Tests/DeviceRenderGraph.mm" "$root/Tests/PointerLockProbe.mm")
fi

xcrun --sdk iphoneos clang++ -target arm64-apple-ios16.0 -isysroot "$sdk" \
    -std=c++17 -O2 -fobjc-arc -fvisibility=hidden -Wextra -Wall -I "$stage" "$diagnostics[@]" \
    -dynamiclib -install_name '@rpath/GenshinPadMode.framework/GenshinPadMode' \
    -framework Foundation -framework UIKit -framework GameController -framework CoreGraphics \
    -framework Metal -framework MetalFX -framework QuartzCore \
    "$root"/Sources/*.mm "$root/Sources/OriginalInput.s" -o "$framework/GenshinPadMode"

plutil -lint "$framework/Info.plist"
xcrun vtool -show-build "$framework/GenshinPadMode"
destination="$output/GenshinPadMode.framework"
mkdir -p "$destination"
mv -f "$framework/GenshinPadMode" "$destination/GenshinPadMode"
mv -f "$framework/Info.plist" "$destination/Info.plist"
printf '%s\n' "$destination"
