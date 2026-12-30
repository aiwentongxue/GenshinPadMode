#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
xcrun clang++ -std=c++17 -Wall -Wextra -Werror "$root/Tests/input_state.cpp" -o "$stage/input_state"
"$stage/input_state"
xcrun clang++ -std=c++17 -Wall -Wextra -Werror "$root/Tests/frame_policy.cpp" -o "$stage/frames"
"$stage/frames"
xcrun clang++ -std=c++17 -Wall -Wextra -Werror "$root/Tests/mobile_options.cpp" -o "$stage/mobile"
"$stage/mobile"
PYTHONPYCACHEPREFIX="$stage" python3 -m py_compile "$root/Scripts/package.py" "$root/Scripts/layouts.py" "$root/Tests/iPadAudit.py" "$root/Scripts/prepare-anr.py" "$root/Scripts/stage-anr.py"
python3 -B "$root/Tests/layout_match.py"
python3 -B "$root/Tests/mobile_package.py"
python3 -B "$root/Tests/anr_packaging.py"
printf '%s\n' 'Input, graphics policy and packager tests passed.'
