"""Exercise the optional ANR installation path without downloads or game files."""
import contextlib
import importlib.util
import io
import plistlib
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch


root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare_anr", root / "Scripts/prepare-anr.py")
anr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(anr)


def refused(*args):
    with patch.object(sys, "argv", ["prepare-anr.py", *map(str, args)]), contextlib.redirect_stderr(io.StringIO()):
        try:
            anr.main()
        except (ValueError, SystemExit) as error:
            if isinstance(error, SystemExit):
                assert error.code != 0
            return
        raise AssertionError("Unsafe output or input was accepted")


with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory).resolve()
    host = folder / "GenshinPadMode.framework"
    (host / "ANR").mkdir(parents=True)
    for file in ("GenshinPadMode", "World.metallib", "ANR/Compose.metallib", "ANR/anr_helpers_ui_v2.metallib"):
        (host / file).write_bytes(b"fixture")
    info = (root / "Sources/Framework-Info.plist").read_bytes()
    (host / "Info.plist").write_bytes(info)
    anr.validate_host(host)
    output = folder / "output"
    with patch.object(anr, "download_inputs") as fetch, patch.object(anr.subprocess, "run") as run:
        refused("--output", output)
        refused("--download", "--addon", folder, "--output", output)
        refused("--download", "--output", host)
        refused("--download", "--framework", host, "--output", host / "nested")
        version = plistlib.loads(info)
        version["CFBundleVersion"] = "0"
        (host / "Info.plist").write_bytes(plistlib.dumps(version))
        refused("--download", "--framework", host, "--output", output)
        (host / "Info.plist").write_bytes(info)
        (host / "ANR/runtime").mkdir()
        refused("--download", "--framework", host, "--output", output)
        (host / "ANR/runtime").rmdir()
        bad = folder / next(iter(anr.SOURCES))
        bad.write_bytes(b"invalid")
        with patch.object(anr.shutil, "which", return_value="/fixture/spirv-cross"):
            refused("--tools", folder, "--addon", bad, "--framework", host, "--output", output)
        fetch.assert_not_called()
        run.assert_not_called()
    assert not output.exists() and not (host / "ANR/runtime").exists()
    assert not list(folder.glob(".gpm-anr-*"))
print("ANR input validation and release Framework preservation passed.")
