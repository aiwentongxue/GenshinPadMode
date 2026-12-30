#!/usr/bin/env python3
"""Read scoped evidence from the signed test app on the paired iPad."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid
from urllib.parse import unquote, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from package import GAME_BUNDLE, GLOBAL_GAME_BUNDLE, read_profile


RESOURCE_ROOT = "Library/MihoyoDownload/Persistent"
RESOURCE_FOLDERS = ("AssetBundles/", "AudioAssets/", "VideoAssets/")
TEST_LOG = "Library/Caches/GenshinPadMode.log"


def query(device, *args):
    command = ["xcrun", "devicectl", "device", "info", *args,
               "--device", device, "--timeout", "20", "--json-output", "-"]
    result = subprocess.run(command, capture_output=True)
    if result.returncode:
        raise RuntimeError(f"iPad {args[0]} query exited with status {result.returncode}.")
    return json.loads(result.stdout)["result"]


def test_app(device, bundle):
    apps = query(device, "apps", "--bundle-id", bundle, "--include-container-paths")["apps"]
    if len(apps) != 1 or not apps[0].get("containerAccessible"):
        raise RuntimeError("The signed test app data container is unavailable.")
    return apps[0]


def resource_rows(device, bundle):
    payload = query(device, "files", "--domain-type", "appDataContainer",
                    "--domain-identifier", bundle, "--subdirectory", RESOURCE_ROOT)
    rows = {}
    for entry in payload["files"]:
        relative = entry.get("relativePath", entry.get("name", "")).removeprefix(RESOURCE_ROOT + "/")
        if not relative.startswith(RESOURCE_FOLDERS):
            continue
        metadata = entry.get("metadata", {})
        size = next((metadata[key] for key in ("fileSize", "size", "sizeInBytes", "physicalSize")
                     if isinstance(metadata.get(key), int)), 0)
        rows[relative] = size
    if not rows:
        raise RuntimeError("The test resource inventory is empty.")
    return rows


def snapshot(device, bundle, original=GAME_BUNDLE):
    app = test_app(device, bundle)
    install_path = unquote(urlparse(app.get("url", "")).path).rstrip("/")
    processes = query(device, "processes").get("runningProcesses", [])
    pids = [p["processIdentifier"] for p in processes
            if install_path and install_path + "/" in json.dumps(p)]
    container = app.get("dataContainerPath")
    rows = resource_rows(device, bundle)
    return {
        "pids": pids,
        "dataContainerDigest": hashlib.sha256(container.encode()).hexdigest() if container else None,
        "assetCount": len(rows),
        "assetBytes": sum(rows.values()),
        "assets": rows,
        "originalPresent": bool(query(device, "apps", "--include-all-apps", "--bundle-id", original)["apps"]),
    }


def compare(previous, current):
    old, new = previous["assets"], current["assets"]
    missing = old.keys() - new.keys()
    extra = new.keys() - old.keys()
    changed = sum(old[key] != new[key] for key in old.keys() & new.keys())
    print(f"Assets before/after: {len(old)}/{len(new)}. Missing: {len(missing)}. New: {len(extra)}. Changed size: {changed}.")
    old_container, new_container = (item.get("dataContainerDigest") for item in (previous, current))
    same_container = old_container == new_container if old_container and new_container else "unavailable"
    print(f"Data container path match: {same_container}.")


def capture(device, bundle, output):
    result = subprocess.run([
        "xcrun", "devicectl", "device", "copy", "from", "--device", device,
        "--domain-type", "appDataContainer", "--domain-identifier", bundle,
        "--source", TEST_LOG, "--destination", str(output), "--timeout", "15"
    ], capture_output=True)
    if result.returncode:
        raise RuntimeError(f"The test log is unavailable. Transfer status {result.returncode}.")
    print(output.read_text(encoding="utf-8", errors="replace"), end="")


def send_command(device, bundle, command):
    filename, contents = "GenshinPadModeQA.txt", f"{command} {uuid.uuid4()}\n"
    with tempfile.TemporaryDirectory() as folder:
        local = Path(folder) / filename
        local.write_text(contents)
        result = subprocess.run([
            "xcrun", "devicectl", "device", "copy", "to", "--device", device,
            "--domain-type", "appDataContainer", "--domain-identifier", bundle,
            "--source", str(local), "--destination", f"Library/Caches/{filename}", "--timeout", "15"
        ], capture_output=True)
        if result.returncode:
            raise RuntimeError(f"Test command transfer failed with status {result.returncode}.")
    print("The test app received the diagnostic request.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("snapshot", "log", "command"))
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--credentials", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--region", choices=("mainland", "global"), default="mainland")
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--request", choices=("detail", "lighting", "sampler", "camera", "portrait", "hud", "fps", "fps-0.5", "scales", "graph", "graph1", "spatial-ab",
                                              "spatial-default-ab", "pointer-probe", "pointer-center", "stop"))
    args = parser.parse_args()
    profile, bundle, _ = read_profile(args.credentials / "描述文件.mobileprovision")
    if args.device not in profile.get("ProvisionedDevices", []):
        raise SystemExit("The specified iOS device is not authorized by the provisioning profile.")
    if args.action == "command":
        if not args.request:
            parser.error("pass --request for a test command")
        send_command(args.device, bundle, args.request)
        return
    if not args.output:
        parser.error("the selected action requires an output path")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    if args.action == "log":
        capture(args.device, bundle, args.output)
        return
    result = snapshot(args.device, bundle, GLOBAL_GAME_BUNDLE if args.region == "global" else GAME_BUNDLE)
    args.output.write_text(json.dumps(result, indent=2) + "\n")
    print(f"Test process IDs: {result['pids']}. Original present: {result['originalPresent']}.")
    print(f"Game resources: {result['assetCount']} entries, {result['assetBytes'] / 1024 ** 3:.2f} GiB.")
    if args.compare:
        compare(json.loads(args.compare.read_text()), result)


if __name__ == "__main__":
    main()
