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
vendor="$root/ThirdParty/OmniScaleANR"
provider=(-I "$vendor" -I "$root/Sources")
lightFlags=()
if [[ "${GPM_DEVICE_TESTS:-0}" == 1 ]]; then lightFlags+=(-DGPM_DEVICE_TESTS=1); fi
if [[ -n "${GPM_ANR_MODEL:-}" || "${GPM_ANR_HOST_ONLY:-0}" == 1 ]]; then
    if [[ "${GPM_ANR_HOST_ONLY:-0}" == 1 ]]; then
        [[ -z "${GPM_ANR_MODEL:-}" ]] || { echo 'Choose either GPM_ANR_HOST_ONLY or GPM_ANR_MODEL.' >&2; exit 1; }
        mkdir "$framework/ANR"
    else
        python3 -IB "$root/Scripts/stage-anr.py" "$GPM_ANR_MODEL" "$framework/ANR/runtime"
    fi
    provider+=(-DGPM_ANR=1)
    for source in "$vendor"/{anr_live,anr_runtime}.mm; do
        object="$stage/${source:t:r}.o"
        xcrun --sdk iphoneos clang++ -target arm64-apple-ios16.0 -isysroot "$sdk" \
            -std=c++20 -O2 -fobjc-arc -fvisibility=hidden -DFSR4_MFXSWITCH_PROVIDER=1 \
            -Wno-unguarded-availability-new -c "$source" -o "$object"
        provider+=("$object")
    done
    xcrun --sdk iphoneos metal -target air64-apple-ios26.0 -std=metal3.1 -O2 \
        -c "$vendor/anr_helpers.metal" -o "$stage/anr.air"
    xcrun --sdk iphoneos metallib "$stage/anr.air" -o "$framework/ANR/anr_helpers_ui_v2.metallib"
    xcrun --sdk iphoneos metal -target air64-apple-ios26.0 -std=metal3.1 -O2 \
        "${lightFlags[@]}" -c "$root/Sources/ANR/Compose.metal" -o "$stage/compose.air"
    xcrun --sdk iphoneos metallib "$stage/compose.air" -o "$framework/ANR/Compose.metallib"
    cp "$vendor/NOTICE.md" "$framework/ANR/NOTICE.md"
fi
light="$root/Sources/Lighting"
xcrun --sdk iphoneos metal -target air64-apple-ios16.0 -std=metal3.0 -O2 \
    -c "$light/SceneLighting.metal" -o "$stage/world.air"
xcrun --sdk iphoneos metallib "$stage/world.air" -o "$framework/World.metallib"
for source in "$light"/{FrameContext,SceneLighting,SubsurfaceMaterials}.m; do
    object="$stage/${source:t:r}.o"
    xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$sdk" \
        -std=gnu11 -O2 -fobjc-arc -Wall -Wextra -fvisibility=hidden "${lightFlags[@]}" -c "$source" -o "$object"
    provider+=("$object")
done
diagnostics=()
if [[ -v GPM_DEVICE_TESTS && "$GPM_DEVICE_TESTS" == "1" ]]; then
    diagnostics+=(-DGPM_DEVICE_TESTS=1 "$root/Tests/DeviceRenderGraph.mm" "$root/Tests/PointerLockProbe.mm" "$root/Tests/DeviceBindings.mm" "$root/Tests/WorldSamples.mm" "$root/Tests/ANRProbe.mm")
fi

xcrun --sdk iphoneos clang++ -target arm64-apple-ios16.0 -isysroot "$sdk" \
    -std=c++17 -O2 -fobjc-arc -fvisibility=hidden -Wextra -Wall -I "$stage" "${diagnostics[@]}" "${provider[@]}" \
    -dynamiclib -install_name '@rpath/GenshinPadMode.framework/GenshinPadMode' \
    -framework Foundation -framework UIKit -framework GameController -framework CoreGraphics \
    -framework Metal -framework MetalFX -framework QuartzCore \
    "$root"/Sources/*.mm "$root/Sources/OriginalInput.s" "$stage/MobileOriginals.s" -o "$framework/GenshinPadMode"

plutil -lint "$framework/Info.plist"
xcrun vtool -show-build "$framework/GenshinPadMode"
destination="$output/GenshinPadMode.framework"
if [[ -e "$destination" ]]; then
    [[ ! -L "$destination" && -f "$destination/Info.plist" &&
       "$(plutil -extract CFBundleIdentifier raw "$destination/Info.plist")" == "com.iven.genshinpadmode" ]] ||
        { echo 'Choose another output folder.' >&2; exit 1; }
    mv "$destination" "$stage/previous.framework"
fi
if ! mv "$framework" "$destination"; then
    [[ ! -d "$stage/previous.framework" ]] || mv "$stage/previous.framework" "$destination"
    exit 1
fi
printf '%s\n' "$destination"
