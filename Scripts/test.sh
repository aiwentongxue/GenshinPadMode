#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
xcrun clang++ -std=c++17 -Wall -Wextra -Werror "$root/Tests/input_state.cpp" -o "$stage/input_state"
"$stage/input_state"
PYTHONPYCACHEPREFIX="$stage" python3 -m py_compile "$root/Scripts/package.py" "$root/Scripts/layouts.py" "$root/Tests/iPadAudit.py"
python3 -B "$root/Tests/layout_match.py"
printf '%s\n' 'Input state and packager tests passed.'
