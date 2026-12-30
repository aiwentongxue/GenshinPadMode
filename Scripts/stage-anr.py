"""Only stage an iOS build of the known ANR model inside the test framework."""
import hashlib
import json
from pathlib import Path
import sys

PAYLOAD = {
    "weights_pq10.bin": "781148c820e87ac6f019fdcd147e85bc4e8e66b6ba6fd5448e3115943201e8cf",
    "weights_scrgb16.bin": "5627f40cadb51a3446d90b26d1874c05ae474b6aab471f4d5b3085e32b309415",
    "weights_srgb8.bin": "15e6cbe88e0d56334df4dcdab82af9ef38e76016a9a3e78cd79e6e0685f019ac",
    "program_pq10.json": "c71fb46b9cefcf59f6be1fd243d44392d6ea506581f8557ff199ae45d27c493b",
    "program_scrgb16.json": "59ac6c72bbe3dd4a7703badf022e0b5c33306c8b124456483f1d2cb3ad8f2317",
    "program_srgb8.json": "960eb4f142093411ca359b173cd43a20e21ad2467e74ca31f70096a960a10e9d",
}


def stage(source, destination):
    data = (source / "manifest.json").read_bytes()
    manifest = json.loads(data)
    if (manifest["release"] != "FG-V.B20" or manifest["schema"] != "fsr4_anr_runtime_v2" or
            set(manifest["files"]) != set(PAYLOAD) | {"kernels.metallib", "kernels_mpp.metallib"} or
            manifest["metallib"] != "kernels.metallib" or manifest["metallib_mpp"] != "kernels_mpp.metallib"):
        raise ValueError("Expected a complete FG-V.B20 runtime.")
    destination.mkdir(parents=True)
    for name, info in manifest["files"].items():
        contents = (source / name).read_bytes()
        digest = hashlib.sha256(contents).hexdigest()
        if len(contents) != info["bytes"] or digest != info["sha256"] or PAYLOAD.get(name, digest) != digest:
            raise ValueError(f"Bad model input {name}.")
        if name.endswith(".metallib") and (contents[:6] != b"MTLB\x01\x00" or contents[11] != 0x82):
            raise ValueError(f"{name} is not an iOS Metal library.")
        (destination / name).write_bytes(contents)
    (destination / "manifest.json").write_bytes(data)


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
