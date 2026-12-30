"""Local packaging tests with synthetic bundle data and no signing key."""
from datetime import datetime, timedelta
from pathlib import Path
import plistlib
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import package


def refused(operation):
    try:
        operation()
    except ValueError:
        return
    raise AssertionError("Expected packaging to stop")


def profile(identifier, keep, days=1, **grants):
    data = plistlib.dumps({
        "ExpirationDate": datetime.utcnow() + timedelta(days=days),
        "Entitlements": {"application-identifier": "TEST." + identifier,
                         "keychain-access-groups": ["TEST.*"], **grants},
    })
    with patch.object(package, "run", return_value=SimpleNamespace(stdout=data)):
        return package.read_profile(Path("fixture"), keep_bundle_id=keep)


def check():
    for identifier in (package.GAME_BUNDLE, package.GLOBAL_GAME_BUNDLE):
        refused(lambda: profile(identifier, False))
        assert profile(identifier, True)[1] == identifier
    refused(lambda: profile("com.example.*", True))
    refused(lambda: profile("com.example.test", True, -1))
    memory = ("com.apple.developer.kernel.extended-virtual-addressing",
              "com.apple.developer.kernel.increased-memory-limit")
    for mask in range(4):
        grants = {name: bool(mask & 1 << n) for n, name in enumerate(memory)}
        _, bundle, result = profile("com.example.test", True, **grants, unrelated=True)
        assert bundle == "com.example.test"
        assert result["application-identifier"] == "TEST.com.example.test"
        assert result["keychain-access-groups"] == ["TEST.com.example.test"]
        assert "unrelated" not in result
        assert all((key in result) == granted for key, granted in grants.items())

    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        app = root / "Payload" / "Example.app"
        info = {"CFBundleIdentifier": package.GAME_BUNDLE, "GPMTestBrand": "Paimonia"}
        for locale in ("zh-Hans", "zh-Hant", "en", "ja"):
            target = app / (locale + ".lproj") / "InfoPlist.strings"
            target.parent.mkdir(parents=True)
            target.write_bytes(plistlib.dumps({"CFBundleDisplayName": "旧名称", "other": "keep"}))
        package.localize_test_name(app, info, "mainland", "Paimonia")
        assert info["CFBundleIdentifier"] == package.GAME_BUNDLE
        assert info["CFBundleName"] == info["CFBundleDisplayName"] == "Paimonia"
        for target in app.glob("*.lproj/InfoPlist.strings"):
            strings = plistlib.loads(target.read_bytes())
            assert strings == {"CFBundleName": "Paimonia", "CFBundleDisplayName": "Paimonia", "other": "keep"}
        original = root / "source.ipa"
        original.write_bytes(b"original")
        alias = root / "alias.ipa"
        alias.symlink_to(original)
        for archive in (original, alias):
            refused(lambda: package.prepare(SimpleNamespace(ipa=original, archive=archive)))
        refused(lambda: package.export_ipa(app, app / "output.ipa"))
        assert original.read_bytes() == b"original"


if __name__ == "__main__":
    check()
    print("Original ID opt-in, granted memory capabilities, display name and archive paths passed.")
