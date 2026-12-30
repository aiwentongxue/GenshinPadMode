#!/usr/bin/env python3
"""Inspect iOS Genshin clients and prepare signed, local test builds."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import secrets
import shutil
import struct
import subprocess
import tempfile
import zipfile
from contextlib import contextmanager
from datetime import datetime, timezone
from layouts import FRAMEWORK_PROFILE_KEY, HOOK_SIZE, RELOCATION_KEY, Image, Layouts, match_layout


GAME_BUNDLE = "com.miHoYo.Yuanshen"
GLOBAL_GAME_BUNDLE = "com.miHoYo.GenshinImpact"
REGIONS = {GAME_BUNDLE.lower(): "mainland", GLOBAL_GAME_BUNDLE.lower(): "global"}
FRAMEWORK = "GenshinPadMode"
LOAD_PATH = f"@rpath/{FRAMEWORK}.framework/{FRAMEWORK}"
DEFAULT_OUTPUT = Path.home() / "Library/Caches/com.iven.genshinpadmode"

def run(*words, **kwargs):
    return subprocess.run([str(word) for word in words], check=True, **kwargs)


def read_profile(path, *, keep_bundle_id=False):
    decoded = run("/usr/bin/security", "cms", "-D", "-i", path, capture_output=True)
    profile = plistlib.loads(decoded.stdout)
    if profile["ExpirationDate"].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        raise ValueError("The provisioning profile has expired.")
    entitlements = profile["Entitlements"]
    prefix, separator, bundle = entitlements["application-identifier"].partition(".")
    if not separator or "*" in bundle or (bundle.lower() in REGIONS and not keep_bundle_id):
        raise ValueError("Use a profile with an explicit App ID separate from either App Store client.")
    if not re.fullmatch(r"[A-Za-z0-9.-]+", bundle):
        raise ValueError("Invalid provisioning bundle identifier.")
    signed_entitlements = {key: entitlements[key] for key in (
        "application-identifier", "com.apple.developer.team-identifier", "get-task-allow"
    ) if key in entitlements}
    # A signed game can use only the capabilities already in its provisioning
    # profile. Never request the debugging-only memory entitlement.
    for key in ("com.apple.developer.kernel.extended-virtual-addressing",
                "com.apple.developer.kernel.increased-memory-limit"):
        if entitlements.get(key) is True:
            signed_entitlements[key] = True
    groups = entitlements.get("keychain-access-groups", [])
    if f"{prefix}.{bundle}" in groups or f"{prefix}.*" in groups:
        signed_entitlements["keychain-access-groups"] = [f"{prefix}.{bundle}"]
    return profile, bundle, signed_entitlements


def profile_password(note):
    value = note.read_text(encoding="utf-8-sig").strip()
    labeled = re.fullmatch(r"(?i)(?:密码|口令|password|passphrase)\s*(?:是|为)?\s*[:：=]?\s*(\S+)", value)
    value = labeled[1] if labeled else value
    if not value or any(char in value for char in "\x00\r\n"):
        raise ValueError("Password file must contain a single PKCS#12 passphrase.")
    return value


def security_command(*words):
    # Use stdin for passphrases so they do not appear in process arguments.
    command = " ".join('"' + str(word).replace("\\", "\\\\").replace('"', '\\"') + '"' for word in words)
    result = subprocess.run(["/usr/bin/security", "-i", "-q"], input=command + "\n",
                            encoding="utf-8", capture_output=True)
    if result.returncode or "security:" in result.stderr or "Usage:" in result.stderr:
        raise RuntimeError(f"Temporary signing keychain operation failed ({words[0]}).")


def import_identity(p12, password, keychain):
    def load(path, passphrase):
        security_command("import", path, "-f", "pkcs12", "-k", keychain,
                         "-P", passphrase, "-T", "/usr/bin/codesign")
    try:
        load(p12, password)
        return
    except RuntimeError:
        # Apple's Keychain importer cannot read every producer's PKCS#12 encoding.
        # Re-serialize the same key/certificate within the private staging folder.
        try:
            from cryptography.hazmat.primitives import hashes
            from cryptography.hazmat.primitives.serialization import PrivateFormat, pkcs12
        except ImportError as error:
            raise RuntimeError("If Keychain cannot import this PKCS#12, install Python cryptography >= 39.") from error
        key, certificate, chain = pkcs12.load_key_and_certificates(p12.read_bytes(), password.encode())
        if key is None or certificate is None:
            raise ValueError("The selected identity is missing its corresponding key or certificate.")
        temporary_password = secrets.token_hex(32)
        protection = (PrivateFormat.PKCS12.encryption_builder().kdf_rounds(100000)
                      .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
                      .hmac_hash(hashes.SHA1()).build(temporary_password.encode()))
        packed = pkcs12.serialize_key_and_certificates(b"Local signing", key, certificate, chain, protection)
        with tempfile.NamedTemporaryFile(suffix=".p12", dir=keychain.parent) as temporary:
            temporary.write(packed)
            temporary.flush()
            load(temporary.name, temporary_password)


@contextmanager
def signing_identity(folder, profile, work):
    p12 = folder / "证书文件.p12"
    password = profile_password(folder / "密码.txt")
    fingerprints = {hashlib.sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]}
    with tempfile.TemporaryDirectory(prefix="signing-", dir=work) as name:
        keychain = Path(name) / "identity.keychain-db"
        keychain_password = secrets.token_hex(24)
        try:
            security_command("create-keychain", "-p", keychain_password, keychain)
            security_command("unlock-keychain", "-p", keychain_password, keychain)
            import_identity(p12, password, keychain)
            security_command("set-key-partition-list", "-S", "apple-tool:,apple:", "-s",
                             "-k", keychain_password, keychain)
            identities = run("/usr/bin/security", "find-identity", "-v", "-p", "codesigning",
                             keychain, capture_output=True, text=True).stdout
            valid = [fp for fp in re.findall(r"\b[0-9A-F]{40}\b", identities) if fp in fingerprints]
            if len(valid) != 1:
                raise RuntimeError("The temporary keychain has no unique valid identity from the profile.")
            yield keychain, valid[0]
        finally:
            if keychain.exists():
                subprocess.run(["/usr/bin/security", "delete-keychain", str(keychain)],
                               capture_output=True)


def patch_game(executable, image, layout, hooks):
    first_section = min(section.offset for segment in image.segments.values()
                        for section in segment.sections if section.offset)
    if not any(tag == 0x8000001C and b"@executable_path/Frameworks\0" in raw
               for tag, raw in image.commands):
        raise ValueError("IPA is missing its Frameworks runtime search path.")
    name = LOAD_PATH.encode() + b"\0"
    if any(tag == 0xC and name in raw for tag, raw in image.commands):
        raise ValueError("The game already loads GenshinPadMode.")
    length = (24 + len(name) + 7) & ~7
    command = (struct.pack("<6I", 0xC, length, 24, 0, 0x10000, 0x10000) + name).ljust(length, b"\0")

    replacements = []
    for index, (symbol, address) in enumerate(layout.callbacks(hooks)):
        offset = image.code_offset(address, HOOK_SIZE)
        slot = layout.data["InputSlots"] + 8 * index
        pages = (slot >> 12) - (address >> 12)
        if not -(1 << 20) <= pages < 1 << 20:
            raise ValueError("Input callback table lies outside the addressable range.")
        # adrp x16, slot page; ldr x16, [x16, slot offset]; br x16; nop
        load_page = 0x90000010 | ((pages & 3) << 29) | (((pages >> 2) & 0x7FFFF) << 5)
        load_pointer = 0xF9400210 | (((slot & 0xFFF) // 8) << 10)
        replacements.append((offset, struct.pack("<4I", load_page, load_pointer, 0xD61F0200, 0xD503201F)))

    with executable.open("r+b") as stream:
        stream.seek(32 + image.command_size)
        if first_section - (32 + image.command_size) < length or stream.read(length) != b"\0" * length:
            raise ValueError("IPA does not have room for the framework load command.")
        stream.seek(32 + image.command_size)
        stream.write(command)
        stream.seek(16)
        stream.write(struct.pack("<II", len(image.commands) + 1, image.command_size + length))
        for offset, code in replacements:
            stream.seek(offset)
            stream.write(code)


def inspect_bundle(archive):
    plists = [name for name in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
    if len(plists) != 1:
        raise ValueError("Expected one main app bundle in the IPA.")
    info = plistlib.loads(archive.read(plists[0]))
    if not isinstance(info, dict):
        raise ValueError("Expected an app information dictionary in the IPA.")
    bundle = info.get("CFBundleIdentifier")
    if not isinstance(bundle, str) or bundle.lower() not in REGIONS:
        raise ValueError("Expected an original mainland or global Genshin client.")
    name = info.get("CFBundleExecutable")
    if (not isinstance(name, str) or not name or name in (".", "..") or "\\" in name
            or PurePosixPath(name).name != name):
        raise ValueError("Invalid main executable name in the IPA.")
    return info, plists[0].removesuffix("Info.plist"), REGIONS[bundle.lower()]


def copy_main_executable(archive, prefix, name, destination):
    entries = [entry for entry in archive.infolist() if entry.filename == prefix + name]
    if (len(entries) != 1 or entries[0].is_dir()
            or (entries[0].external_attr >> 16) & 0o170000 == 0o120000):
        raise ValueError("Expected one regular main executable in the IPA.")
    path = destination / name
    with archive.open(entries[0]) as source, path.open("xb") as output:
        shutil.copyfileobj(source, output, 1024 * 1024)
    path.chmod(0o755)
    return path


def extract_resources(archive, destination, prefix, executable):
    seen = {executable.casefold()}
    for item in archive.infolist():
        if not item.filename.startswith(prefix) or item.filename == prefix + executable:
            continue
        relative = item.filename.removeprefix(prefix).rstrip("/")
        if not relative:
            continue
        path = PurePosixPath(relative)
        if path.is_absolute() or not path.parts or ".." in path.parts or "\\" in relative:
            raise ValueError("Invalid path in the IPA.")
        if path.parts[0] in ("_CodeSignature", "embedded.mobileprovision"):
            continue
        if any(component.endswith(".appex") for component in path.parts):
            raise ValueError("The source IPA contains an unexpected app extension.")
        if relative.casefold() in seen or (item.external_attr >> 16) & 0o170000 == 0o120000:
            raise ValueError("Duplicate path or symbolic link in the IPA.")
        seen.add(relative.casefold())
        target = destination.joinpath(*path.parts)
        if item.is_dir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        with archive.open(item) as source, target.open("xb") as out:
            shutil.copyfileobj(source, out, 1024 * 1024)
        if (item.external_attr >> 16) & 0o111:
            target.chmod(0o755)


def verify_region(layout, region):
    if region not in REGIONS.values() or layout.name.partition("-")[0] != region:
        raise ValueError("The binary and app regions do not match.")


def inspect_ipa(args):
    with tempfile.TemporaryDirectory(prefix="gpm-inspect-") as directory, zipfile.ZipFile(args.ipa) as archive:
        info, prefix, region = inspect_bundle(archive)
        executable = copy_main_executable(archive, prefix, info["CFBundleExecutable"], Path(directory))
        image, layout = match_layout(executable, Layouts.load())
        verify_region(layout, region)
    print(json.dumps({
        "region": region,
        "version": info.get("CFBundleShortVersionString"),
        "build": info.get("CFBundleVersion"),
        "executable": info["CFBundleExecutable"],
        "uuid": str(image.uuid),
        "layout": layout.name,
        "relocation": layout.relocation,
        "deviceFamilies": info.get("UIDeviceFamily", []),
    }, indent=2))


def sign_app(app, executable, credentials, profile, entitlements, work):
    profile_path = credentials / "描述文件.mobileprovision"
    shutil.copyfile(profile_path, app / "embedded.mobileprovision")
    for framework in app.glob("Frameworks/*.framework"):
        info = plistlib.loads((framework / "Info.plist").read_bytes())
        (framework / info["CFBundleExecutable"]).chmod(0o755)
    executable.chmod(0o755)
    plist = work / "entitlements.plist"
    plist.write_bytes(plistlib.dumps(entitlements))
    # Finder and File Provider can attach metadata after files are staged.
    # codesign rejects this metadata on iOS bundles.
    for attribute in ("com.apple.FinderInfo", "com.apple.ResourceFork"):
        subprocess.run(["/usr/bin/xattr", "-r", "-d", attribute, str(app)], capture_output=True)
    with signing_identity(credentials, profile, work) as (keychain, identity):
        sign = ("/usr/bin/codesign", "--force", "--sign", identity,
                "--keychain", keychain, "--timestamp=none")
        for path in sorted((app / "Frameworks").iterdir()):
            if path.suffix in {".dylib", ".framework"}:
                run(*sign, path, capture_output=True)
        run(*sign, "--generate-entitlement-der", "--entitlements", plist, app, capture_output=True)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)


def export_ipa(app, target):
    if target.resolve().is_relative_to(app.parent.resolve()):
        raise ValueError("Choose an archive location outside the staged Payload.")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="archive-", dir=target.parent) as temp:
        candidate = Path(temp) / target.name
        run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app.parent, candidate)
        candidate.replace(target)


def localize_test_name(app, info, region, name=None):
    mainland = region == "mainland"
    simplified = "原神国服测试" if mainland else "原神国际服测试"
    traditional = "原神國服測試" if mainland else "原神國際服測試"
    english = "Genshin CN Test" if mainland else "Genshin Global Test"
    if name:
        simplified = traditional = english = name
        info["CFBundleName"] = name
    info["CFBundleDisplayName"] = simplified
    for strings in sorted(app.glob("*.lproj/InfoPlist.strings")):
        locale = strings.parent.name.removesuffix(".lproj")
        name = {"zh-Hans": simplified, "zh-Hant": traditional}.get(locale, english)
        decoded = run("/usr/bin/plutil", "-convert", "xml1", "-o", "-", strings, capture_output=True)
        localized = plistlib.loads(decoded.stdout)
        localized["CFBundleDisplayName"] = name
        if info.get("GPMTestBrand"):
            localized["CFBundleName"] = name
        strings.write_bytes(plistlib.dumps(localized, fmt=plistlib.FMT_BINARY))


def install_icon(app, info, source):
    """Use the supplied square artwork for all home screen icon variants."""
    if not source.is_file():
        raise ValueError("Missing app icon.")
    result = run("/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha",
                 source, text=True, capture_output=True)
    sizes = [int(i) for i in re.findall(r"pixel(?:Width|Height): (\d+)", result.stdout)]
    if len(sizes) != 2 or sizes[0] != sizes[1] or sizes[0] < 180 or "hasAlpha: yes" in result.stdout:
        raise ValueError("Use an opaque square icon of at least 180 pixels.")
    for name, pixels in (("AirIcon60@2x", 120), ("AirIcon60@3x", 180),
                         ("AirIcon76@2x~ipad", 152), ("AirIcon83.5@2x~ipad", 167),
                         ("AirIcon40@2x", 80), ("AirIcon40@3x", 120),
                         ("AirIcon29@2x", 58), ("AirIcon29@3x", 87)):
        run("/usr/bin/sips", "-s", "format", "png", "-z", pixels, pixels, source,
            "--out", app / (name + ".png"), capture_output=True)
    # Keep the game's asset catalog and all non-icon artwork intact.
    for key in ("CFBundleIconFile", "CFBundleIconFiles", "CFBundleIconName", "UIPrerenderedIcon"):
        info.pop(key, None)
    for suffix, names in (("", ["AirIcon29", "AirIcon40", "AirIcon60"]),
                          ("~ipad", ["AirIcon29", "AirIcon40", "AirIcon76", "AirIcon83.5"])):
        info["CFBundleIcons" + suffix] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": names}}


def prepare(args):
    if args.archive and args.archive.resolve() == args.ipa.resolve():
        raise ValueError("Choose a different output path to preserve the source IPA.")
    profile, bundle, entitlements = read_profile(args.credentials / "描述文件.mobileprovision",
                                                keep_bundle_id=args.keep_bundle_id)
    layouts = Layouts.load()
    framework = args.framework.resolve() if args.framework else None
    framework_info = None
    if framework:
        if framework.name != f"{FRAMEWORK}.framework" or not (framework / FRAMEWORK).is_file():
            raise ValueError("Pass the compiled GenshinPadMode.framework directory.")
        framework_info = plistlib.loads((framework / "Info.plist").read_bytes())
        if framework_info.get(FRAMEWORK_PROFILE_KEY) != layouts.manifest_digest:
            raise ValueError("The Framework and package script use different layout manifests.")
    build = args.output.resolve()
    build.mkdir(parents=True, exist_ok=True)
    mode = "plugin" if args.framework else "baseline"
    destination = build / mode
    if destination.exists():
        raise ValueError(f"Choose a fresh output directory for the {mode} app.")
    with tempfile.TemporaryDirectory(prefix=f"{mode}-", dir=build) as name:
        stage = Path(name)
        payload = stage / mode / "Payload"
        with zipfile.ZipFile(args.ipa) as archive:
            info, prefix, region = inspect_bundle(archive)
            executable_name = info["CFBundleExecutable"]
            app = payload / (executable_name + ".app")
            app.mkdir(parents=True)
            executable = copy_main_executable(archive, prefix, executable_name, app)
            if framework:
                image, layout = match_layout(executable, layouts)
                verify_region(layout, region)
                print(f"Matched {region} client to {layout.name}.", flush=True)
            else:
                # The unmodified reference executable never receives hooks.
                Image.read(executable)
            print("Extracting the game resources.", flush=True)
            extract_resources(archive, app, prefix, executable_name)
        if args.keep_bundle_id:
            if bundle.lower() in REGIONS and bundle != info["CFBundleIdentifier"]:
                raise ValueError("The selected profile belongs to a different client.")
            if bundle != info["CFBundleIdentifier"]:
                print("The explicit profile ID differs from the original bundle ID. "
                      "iOS may reject this install. No profile permissions are added.", flush=True)
            info["GPMOriginalBundleTest"] = True
        else:
            info["CFBundleIdentifier"] = bundle
            info.pop("CFBundleURLTypes", None)
        if args.paimonia_icon:
            install_icon(app, info, args.paimonia_icon)
            info["GPMTestBrand"] = "Paimonia"
        localize_test_name(app, info, region, "Paimonia" if args.paimonia_icon else None)
        info.pop("GPMRuntimeLayout", None)
        info.pop("GPMExecutableUUID", None)
        info.pop(RELOCATION_KEY, None)
        info.pop(FRAMEWORK_PROFILE_KEY, None)
        if framework:
            info["MinimumOSVersion"] = max(
                info["MinimumOSVersion"], framework_info["MinimumOSVersion"],
                key=lambda version: tuple(int(part) for part in version.split("."))
            )
            info["UIApplicationSupportsIndirectInputEvents"] = True
            if 1 in info.get("UIDeviceFamily", []):
                info["CADisableMinimumFrameDurationOnPhone"] = True
            info["GPMRuntimeLayout"] = layout.name
            info["GPMExecutableUUID"] = str(image.uuid)
            info[FRAMEWORK_PROFILE_KEY] = layouts.manifest_digest
            if layout.relocation:
                info[RELOCATION_KEY] = layout.relocation
            shutil.copytree(framework, app / "Frameworks" / framework.name)
            patch_game(executable, image, layout, layouts.hooks)
        (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        print("Signing nested frameworks and the test app.", flush=True)
        sign_app(app, executable, args.credentials, profile, entitlements, stage)
        (stage / mode).replace(destination)
    app = destination / "Payload" / app.name
    print(f"Verified signed {mode} app at {app}", flush=True)
    if args.archive:
        export_ipa(app, args.archive.resolve())
        print(f"Exported {args.archive.resolve()}", flush=True)


def device_command(args):
    profile, bundle, _ = read_profile(args.credentials / "描述文件.mobileprovision")
    device = args.device
    if device not in profile.get("ProvisionedDevices", []):
        raise ValueError("The requested iOS device is not listed in the provisioning profile.")
    base = ("xcrun", "devicectl", "device")
    if args.app:
        info = plistlib.loads((args.app / "Info.plist").read_bytes())
        if info["CFBundleIdentifier"] != bundle:
            raise ValueError("The app at this path does not match the profile's test ID.")
        run(*base, "install", "app", "--device", device, "--timeout", "360", args.app)
    if args.launch:
        options = ["--console"] if args.console else ["--timeout", "30"]
        if args.restart:
            options.append("--terminate-existing")
        run(*base, "process", "launch", "--device", device, *options, bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--credentials", type=Path)
    subs = parser.add_subparsers(dest="operation", required=True)
    inspect = subs.add_parser("inspect")
    inspect.add_argument("--ipa", type=Path, required=True)
    inspect.set_defaults(handler=inspect_ipa)
    package = subs.add_parser("prepare")
    package.add_argument("--ipa", type=Path, required=True)
    package.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    package.add_argument("--framework", type=Path)
    package.add_argument("--keep-bundle-id", action="store_true",
                         help="Keep the IPA identifier for a local, single-client test.")
    package.add_argument("--paimonia-icon", type=Path,
                         help="Set the test display name to Paimonia and use this square PNG.")
    package.add_argument("--archive", type=Path)
    package.set_defaults(handler=prepare)
    device = subs.add_parser("device")
    device.add_argument("--device", required=True)
    device.add_argument("--app", type=Path)
    device.add_argument("--launch", action="store_true")
    device.add_argument("--console", action="store_true")
    device.add_argument("--restart", action="store_true")
    device.set_defaults(handler=device_command)
    args = parser.parse_args()
    if args.operation != "inspect" and not args.credentials:
        parser.error("provide --credentials for prepare or device")
    try:
        args.handler(args)
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) else error.stderr)
        raise SystemExit(f"{Path(error.cmd[0]).name} failed with exit status {error.returncode}.")
    except (OSError, RuntimeError, ValueError, zipfile.BadZipFile) as error:
        raise SystemExit(str(error))


if __name__ == "__main__":
    os.umask(0o077)
    main()
