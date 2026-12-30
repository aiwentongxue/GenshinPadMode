#!/usr/bin/env python3
"""Compile the local FG-V.B20 add-on with the pinned OmniScale tools for iOS."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

# mfxswitch/omniscale c7c59cba9e4719bd22601ed878ebd643afd8042b tools/anr
SOURCES = {
    "anr_nrx.py": "911ce2d307447d5681e3845a662f762c70c698573cf7b96e29ad9ece8f7d230a",
    "opt_final_trust.py": "4cbf047f2de8b5a96ebfcd7d765291ea7e28cdaf945687a7170feb3ecde16b81",
    "opt_gather.py": "394d95245d3f17da3a4c21b320ea6b99aec1bcbc9026c6dd4276b4331dbfab15",
    "opt_msl.py": "25dfa59f01055ac6a7a5dcc3ce6018ad1f6cb9321dc437d674249cc6dd77120d",
    "prepare.py": "2aa01465481309d062eca207d91c460b8d4a4979396bedfcf237717343a8b91c",
}
ADDON = "750885d982b0e58e815004da698999f3b85f20c84a28c33cc15ae54e555f70ae"


def checked(path, expected):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"Unexpected content for {path.name}")
    return data


def compile_runtime(tool_folder, addon, output):
    if output.exists():
        raise ValueError("Choose a fresh output folder.")
    with tempfile.TemporaryDirectory(prefix="ios-anr-") as work:
        stage = Path(work)
        for name, expected in SOURCES.items():
            (stage / name).write_bytes(checked(tool_folder / name, expected))
        source = stage / "prepare.py"
        script = source.read_text()
        # Keep upstream's graph, fixed subgroup size and resource indices.
        # Compile both the required and the optional Metal 4 library for iOS.
        for version in ("3.1", "4.0"):
            script = script.replace(f'"-std=metal{version}",',
                                    f'"-std=metal{version}", "-target", "air64-apple-ios26.0",')
        source.write_text(script)
        package = stage / "anr-fg-V.B20-addon.zip"
        package.write_bytes(checked(addon, ADDON))
        subprocess.run(["xcrun", "--sdk", "iphoneos", sys.executable, "-I", "-B", str(source),
                        "--addon", str(package), "--output", str(output)], check=True)
    manifest = json.loads((output / "manifest.json").read_bytes())
    for name, info in manifest["files"].items():
        checked(output / name, info["sha256"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("tools", "addon", "output"):
        parser.add_argument("--" + option, type=Path, required=True)
    args = parser.parse_args()
    compile_runtime(args.tools.resolve(), args.addon.resolve(), args.output.resolve())
