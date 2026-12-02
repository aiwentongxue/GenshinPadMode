#!/usr/bin/env python3
"""Build a locally signed, separately identified iPad test copy of Genshin."""

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import secrets
import shutil
import struct
import subprocess
import tempfile
import uuid
import zipfile
from contextlib import contextmanager
from datetime import datetime, timezone


GAME_BUNDLE = "com.miHoYo.Yuanshen"
GAME_UUID = uuid.UUID("2a90763f-bd0e-3a09-954d-931a5815a5b2")
FRAMEWORK = "GenshinPadMode"
LOAD_PATH = f"@rpath/{FRAMEWORK}.framework/{FRAMEWORK}"
DEFAULT_OUTPUT = Path.home() / "Library/Caches/com.iven.genshinpadmode"

# A data-only callback table in the unused end of the fixed build's __DATA
# segment. The companion Framework initializes it before the game starts.
INPUT_SLOTS = 0x11633FF00
INPUT_HOOKS = (
    (0x10F31C9C0, bytes.fromhex("f85fbca9 f65701a9 f44f02a9 fd7b03a9 fdc30091 f30300aa")),
    (0x1022E8F38, bytes.fromhex("f657bda9 f44f01a9 fd7b02a9 fd830091 f40300aa e0bc8d52")),
    (0x1043ED698, bytes.fromhex("fa67bba9 f85f01a9 f65702a9 f44f03a9 fd7b04a9 fd030191")),
    (0x1043FC248, bytes.fromhex("f44fbea9 fd7b01a9 fd430091 f30301aa f40300aa e0468e52")),
    (0x102120E98, bytes.fromhex("ff4301d1 e923016d f65702a9 f44f03a9 fd7b04a9 fd030191")),
    (0x1002D69D8, bytes.fromhex("ff4303d1 e923086d f85f09a9 f6570aa9 f44f0ba9 fd7b0ca9")),
    (0x1002D795C, bytes.fromhex("ff0307d1 fc6f17a9 f85f18a9 f65719a9 f44f1aa9 fd7b1ba9")),
    (0x10F7B10B4, bytes.fromhex("fd7bbfa9 fd030091 0e0e1796 fd7bc1a8 c0035fd6")),
    (0x10FE542DC, bytes.fromhex("ff0301d1 e923016d f44f02a9 fd7b03a9 fdc30091 0840201e")),
    (0x108CACE6C, bytes.fromhex("ff0301d1 e923016d f44f02a9 fd7b03a9 fdc30091 2840201e")),
    (0x10023D66C, bytes.fromhex("ff4301d1 f65702a9 f44f03a9 fd7b04a9 fd030191 08a04039")),
    (0x10FE5CFC8, bytes.fromhex("ffc301d1 f44f05a9 fd7b06a9 fd830191 c002f837 f30301aa")),
    (0x10FE5D048, bytes.fromhex("fd7bbfa9 fd030091 5371c697 fd7bc1a8 c0035fd6")),
)
UID_CANVAS_HOOK = (0x10ED4F1D8, bytes.fromhex("887203b0 08213091 080140f9 088950f9 a80000b4 020d40f9"))
CAMERA_SCALE_READS = (
    (0x1002D6A08, bytes.fromhex("08804539 08102e1e 1f050071 41000054 686a41bd")),
    (0x1002D7A9C, bytes.fromhex("6a824539 00102e1e 5f050071 41000054 606a41bd")),
)


def run(*words, **kwargs):
    return subprocess.run([str(word) for word in words], check=True, **kwargs)


def read_profile(path):
    decoded = run("/usr/bin/security", "cms", "-D", "-i", path, capture_output=True)
    profile = plistlib.loads(decoded.stdout)
    if profile["ExpirationDate"].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        raise ValueError("The provisioning profile has expired.")
    entitlements = profile["Entitlements"]
    prefix, separator, bundle = entitlements["application-identifier"].partition(".")
    if not separator or "*" in bundle or bundle.lower() == GAME_BUNDLE.lower():
        raise ValueError("Use a profile with an explicit App ID separate from the App Store copy.")
    if not re.fullmatch(r"[A-Za-z0-9.-]+", bundle):
        raise ValueError("Invalid provisioning bundle identifier.")
    signed_entitlements = {key: entitlements[key] for key in (
        "application-identifier", "com.apple.developer.team-identifier", "get-task-allow"
    ) if key in entitlements}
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
            security_command("import", p12, "-f", "pkcs12", "-k", keychain,
                             "-P", password, "-T", "/usr/bin/codesign")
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


def mach_commands(executable):
    with executable.open("rb") as stream:
        raw = stream.read(32)
        magic, cpu, subtype, _, count, size, _, _ = struct.unpack("<8I", raw)
        if (magic, cpu, subtype) != (0xFEEDFACF, 0x0100000C, 0) or size > 1 << 20:
            raise ValueError("Expected a thin iPhoneOS arm64 main executable.")
        data = stream.read(size)
    offset, commands = 0, []
    while offset + 8 <= len(data) and len(commands) < count:
        command, length = struct.unpack_from("<II", data, offset)
        if length < 8 or length % 8 or offset + length > len(data):
            raise ValueError("Invalid Mach-O load commands.")
        commands.append((command, data[offset:offset + length]))
        offset += length
    if offset != size or len(commands) != count:
        raise ValueError("Incomplete Mach-O load commands.")
    return commands, size


def check_game(executable):
    commands, size = mach_commands(executable)
    load_uuid = next((uuid.UUID(bytes=raw[8:24]) for cmd, raw in commands if cmd == 0x1B), None)
    platform = next((struct.unpack_from("<I", raw, 8)[0] for cmd, raw in commands if cmd == 0x32), 0)
    encrypted = any(struct.unpack_from("<I", raw, 16)[0] for cmd, raw in commands if cmd in (0x21, 0x2C))
    if load_uuid != GAME_UUID or platform != 2 or encrypted:
        raise ValueError("Expected the supplied unencrypted iPhoneOS 7.2.0 build 1257 executable.")
    return commands, size


def add_framework_load(executable):
    commands, size = check_game(executable)
    first_section = min(
        offset for cmd, raw in commands if cmd == 0x19
        for index in range(struct.unpack_from("<I", raw, 64)[0])
        if (offset := struct.unpack_from("<I", raw, 72 + 80 * index + 48)[0])
    )
    if not any(cmd == 0x8000001C and b"@executable_path/Frameworks\0" in raw for cmd, raw in commands):
        raise ValueError("IPA is missing its Frameworks runtime search path.")
    name = LOAD_PATH.encode() + b"\0"
    length = (24 + len(name) + 7) & ~7
    raw = struct.pack("<6I", 0xC, length, 24, 0, 0x10000, 0x10000) + name
    raw = raw.ljust(length, b"\0")
    with executable.open("r+b") as stream:
        stream.seek(32 + size)
        if first_section - (32 + size) < length or stream.read(length) != b"\0" * length:
            raise ValueError("IPA does not have room for the framework load command.")
        stream.seek(32 + size)
        stream.write(raw)
        stream.seek(16)
        stream.write(struct.pack("<II", len(commands) + 1, size + length))


def install_input_hooks(executable, *, uid_canvas=False):
    commands, _ = check_game(executable)
    hooks = INPUT_HOOKS + (UID_CANVAS_HOOK,) if uid_canvas else INPUT_HOOKS
    segments = {}
    for command, data in commands:
        if command != 0x19:
            continue
        _, _, name, address, size, offset, file_size, _, protection, sections, _ = \
            struct.unpack_from("<II16sQQQQIIII", data)
        ranges = [struct.unpack_from("<QQ", data, 72 + index * 80 + 32)
                  for index in range(sections)]
        segments[name.rstrip(b"\0")] = (address, size, offset, file_size, protection, ranges)
    data, size, _, stored, protection, sections = segments[b"__DATA"]
    slots_end = INPUT_SLOTS + 8 * len(hooks)
    if not (data + stored <= INPUT_SLOTS < slots_end <= data + size and protection == 3
            and all(start + length <= INPUT_SLOTS for start, length in sections)):
        raise ValueError("The expected iPad input callback storage is unavailable.")
    text, _, start, size, protection, sections = segments[b"__TEXT"]
    if protection != 5 or start:
        raise ValueError("Unexpected executable segment.")
    with executable.open("r+b") as stream:
        for address, expected in CAMERA_SCALE_READS:
            stream.seek(address - text)
            if stream.read(len(expected)) != expected:
                raise ValueError("Camera scale calculation did not match build 1257.")
        replacements = []
        for index, (address, expected) in enumerate(hooks):
            offset = address - text
            if not (0 <= offset <= size - len(expected)):
                raise ValueError("Game input entry lies outside the expected executable segment.")
            stream.seek(offset)
            if stream.read(len(expected)) != expected:
                raise ValueError(f"Game input entry {index} did not match build 1257.")
            slot = INPUT_SLOTS + 8 * index
            pages = (slot >> 12) - (address >> 12)
            if not -(1 << 20) <= pages < 1 << 20:
                raise ValueError("Input callback table lies outside the addressable range.")
            # adrp x16, slot page; ldr x16, [x16, slot offset]; br x16; nop
            load_page = 0x90000010 | ((pages & 3) << 29) | (((pages >> 2) & 0x7FFFF) << 5)
            load_pointer = 0xF9400210 | (((slot & 0xFFF) // 8) << 10)
            replacements.append((offset, struct.pack("<4I", load_page, load_pointer,
                                                     0xD61F0200, 0xD503201F)))
        for offset, code in replacements:
            stream.seek(offset)
            stream.write(code)


def extract_game(ipa, destination):
    with zipfile.ZipFile(ipa) as archive:
        plists = [n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(plists) != 1:
            raise ValueError("Expected one main app bundle in the IPA.")
        info = plistlib.loads(archive.read(plists[0]))
        identity = (info["CFBundleIdentifier"], info["CFBundleShortVersionString"],
                    info["CFBundleVersion"], info["CFBundleExecutable"])
        if identity != (GAME_BUNDLE, "7.2.0", "1257", "Yuanshen"):
            raise ValueError("The input is not the supported Genshin CN client.")
        prefix = plists[0].removesuffix("Info.plist")
        seen = set()
        for item in archive.infolist():
            if not item.filename.startswith(prefix):
                continue
            relative = item.filename.removeprefix(prefix).rstrip("/")
            if not relative:
                continue
            path = PurePosixPath(relative)
            if path.is_absolute() or ".." in path.parts or "\\" in relative:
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
    check_game(destination / info["CFBundleExecutable"])
    return info


def sign_app(app, credentials, profile, entitlements, work):
    profile_path = credentials / "描述文件.mobileprovision"
    shutil.copyfile(profile_path, app / "embedded.mobileprovision")
    for framework in app.glob("Frameworks/*.framework"):
        info = plistlib.loads((framework / "Info.plist").read_bytes())
        (framework / info["CFBundleExecutable"]).chmod(0o755)
    (app / "Yuanshen").chmod(0o755)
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
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="archive-", dir=target.parent) as temp:
        candidate = Path(temp) / target.name
        run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app.parent, candidate)
        candidate.replace(target)


def localize_test_name(app, info):
    info["CFBundleDisplayName"] = "原神 iPad 测试"
    for strings in sorted(app.glob("*.lproj/InfoPlist.strings")):
        locale = strings.parent.name.removesuffix(".lproj")
        name = {"zh-Hans": "原神 iPad 测试", "zh-Hant": "原神 iPad 測試"}.get(locale, "Genshin iPad Test")
        decoded = run("/usr/bin/plutil", "-convert", "xml1", "-o", "-", strings, capture_output=True)
        localized = plistlib.loads(decoded.stdout)
        localized["CFBundleDisplayName"] = name
        strings.write_bytes(plistlib.dumps(localized, fmt=plistlib.FMT_BINARY))


def prepare(args):
    profile, bundle, entitlements = read_profile(args.credentials / "描述文件.mobileprovision")
    build = args.output.resolve()
    build.mkdir(parents=True, exist_ok=True)
    mode = "plugin" if args.framework else "baseline"
    destination = build / mode
    if destination.exists():
        raise ValueError(f"Choose a fresh output directory for the {mode} app.")
    with tempfile.TemporaryDirectory(prefix=f"{mode}-", dir=build) as name:
        stage = Path(name)
        payload = stage / mode / "Payload"
        app = payload / "Yuanshen.app"
        app.mkdir(parents=True)
        print(f"Extracting the IPA into the {mode} staging directory.", flush=True)
        info = extract_game(args.ipa, app)
        info["CFBundleIdentifier"] = bundle
        localize_test_name(app, info)
        # Leave the App Store copy as the handler of its original URL schemes.
        info.pop("CFBundleURLTypes", None)
        if args.framework:
            framework = args.framework.resolve()
            if framework.name != f"{FRAMEWORK}.framework" or not (framework / FRAMEWORK).is_file():
                raise ValueError("Pass the compiled GenshinPadMode.framework directory.")
            framework_info = plistlib.loads((framework / "Info.plist").read_bytes())
            info["MinimumOSVersion"] = max(
                info["MinimumOSVersion"], framework_info["MinimumOSVersion"],
                key=lambda version: tuple(int(part) for part in version.split("."))
            )
            info["UIApplicationSupportsIndirectInputEvents"] = True
            shutil.copytree(framework, app / "Frameworks" / framework.name)
            add_framework_load(app / "Yuanshen")
            install_input_hooks(app / "Yuanshen", uid_canvas=framework_info.get("GPMCanvasUIDVisibility") is True)
        (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        print("Signing nested frameworks and the test app.", flush=True)
        sign_app(app, args.credentials, profile, entitlements, stage)
        (stage / mode).replace(destination)
    app = destination / "Payload" / "Yuanshen.app"
    print(f"Verified signed {mode} app at {app}", flush=True)
    if args.archive:
        export_ipa(app, args.archive.resolve())
        print(f"Exported {args.archive.resolve()}", flush=True)


def device_command(args):
    profile, bundle, _ = read_profile(args.credentials / "描述文件.mobileprovision")
    device = args.device
    if device not in profile.get("ProvisionedDevices", []):
        raise ValueError("The requested iPad is not listed in the provisioning profile.")
    base = ("xcrun", "devicectl", "device")
    if args.app:
        info = plistlib.loads((args.app / "Info.plist").read_bytes())
        if info["CFBundleIdentifier"] != bundle:
            raise ValueError("The app at this path does not match the profile's test ID.")
        run(*base, "install", "app", "--device", device, "--timeout", "180", args.app)
    if args.launch:
        options = ["--console"] if args.console else ["--timeout", "30"]
        if args.restart:
            options.append("--terminate-existing")
        run(*base, "process", "launch", "--device", device, *options, bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--credentials", type=Path, required=True)
    subs = parser.add_subparsers(dest="operation", required=True)
    package = subs.add_parser("prepare")
    package.add_argument("--ipa", type=Path, required=True)
    package.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    package.add_argument("--framework", type=Path)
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
    try:
        args.handler(args)
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) else error.stderr)
        raise SystemExit(f"{Path(error.cmd[0]).name} failed with exit status {error.returncode}.")
    except (RuntimeError, ValueError) as error:
        raise SystemExit(str(error))


if __name__ == "__main__":
    os.umask(0o077)
    main()
