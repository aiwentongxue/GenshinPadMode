#!/usr/bin/env python3
"""Prepare a local FG-V.B20 runtime or add it to a copy of the release Framework."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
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
REVISION = "c7c59cba9e4719bd22601ed878ebd643afd8042b"
ADDON_NAME = "anr-fg-V.B20-addon.zip"


def checked(path, expected):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"Unexpected content for {path.name}")
    return data


def download_inputs(folder):
    # Only the explicit --download mode contacts GitHub. Verify all inputs
    # again in compile_runtime before running any tool from the download.
    def fetch(url, name, digest):
        path = folder / name
        subprocess.run([
            "/usr/bin/curl", "--disable", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-filesize", "8388608",
            "--connect-timeout", "15", "--max-time", "180", "--retry", "2",
            "--header", "Accept: application/vnd.github.raw+json", "--output", str(path), url
        ], check=True)
        checked(path, digest)

    for name, digest in SOURCES.items():
        fetch(f"https://api.github.com/repos/mfxswitch/omniscale/contents/tools/anr/{name}?ref={REVISION}",
              name, digest)
    fetch(f"https://github.com/apex-compute/ANR/releases/download/FG-V.B20/{ADDON_NAME}",
          ADDON_NAME, ADDON)


def validate_host(host):
    required = ("Info.plist", "GenshinPadMode", "World.metallib", "ANR/Compose.metallib",
                "ANR/anr_helpers_ui_v2.metallib")
    if (host.name != "GenshinPadMode.framework" or not all((host / name).is_file() for name in required)
            or any(p.is_symlink() for p in host.rglob("*")) or (host / "ANR/runtime").exists()
            or (host / "_CodeSignature").exists()):
        raise ValueError("Use the original unsigned Framework from this release without a runtime.")
    info = plistlib.loads((host / "Info.plist").read_bytes())
    source = Path(__file__).resolve().parents[1] / "Sources/Framework-Info.plist"
    expected = plistlib.loads(source.read_bytes())
    if any(info.get(key) != expected[key] for key in ("CFBundleIdentifier", "CFBundleVersion",
                                                      "CFBundleShortVersionString")):
        raise ValueError("Use the Framework and source from the same release.")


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--download", action="store_true", help="Fetch the pinned inputs from GitHub.")
    parser.add_argument("--tools", type=Path, help="Local OmniScale tools/anr directory.")
    parser.add_argument("--addon", type=Path, help="Local FG-V.B20 add-on ZIP.")
    parser.add_argument("--framework", type=Path, help="Make a new copy of this release Framework with ANR.")
    parser.add_argument("--output", type=Path, required=True, help="New directory, which must not exist.")
    args = parser.parse_args()
    if args.download:
        if args.tools or args.addon:
            parser.error("Choose --download or local --tools and --addon.")
    elif not (args.tools and args.addon):
        parser.error("Provide --tools and --addon, or use --download.")
    output = args.output.resolve()
    if args.output.is_symlink() or output.exists():
        parser.error("Choose a fresh output folder.")
    host = args.framework.resolve() if args.framework else None
    if host:
        validate_host(host)
        if host in output.parents:
            parser.error("Choose an output folder outside the original Framework.")
    if not shutil.which("spirv-cross"):
        parser.error("Install spirv-cross and make it available on PATH.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".gpm-anr-") as name:
        work = Path(name)
        if args.download:
            download_inputs(work)
            tools, addon = work, work / ADDON_NAME
        else:
            tools, addon = args.tools.resolve(), args.addon.resolve()
        runtime = work / "runtime"
        compile_runtime(tools, addon, runtime)
        result = work / "result"
        destination = result
        if host:
            framework = result / host.name
            shutil.copytree(host, framework)
            destination = framework / "ANR/runtime"
        subprocess.run([sys.executable, "-I", "-B", str(Path(__file__).with_name("stage-anr.py")),
                        str(runtime), str(destination)], check=True)
        if output.exists() or output.is_symlink():
            raise ValueError("Output appeared during preparation. Choose another folder.")
        result.rename(output)
    print(output / host.name if host else output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from None
