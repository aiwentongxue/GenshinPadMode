"""Exercise layout recognition without a copy of the game."""

import hashlib
from pathlib import Path
import struct
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from layouts import FINGERPRINT_BYTES, Image, Layout, Layouts, match_layout
from package import LOAD_PATH, patch_game


BASE = 0x100000000
TEXT = BASE + 0x1000
DATA = BASE + 0x2000
SLOT = DATA + 0xF00
ANCHOR = bytes.fromhex("f85fbca9f65701a9f44f02a9fd7b03a9")
FRAGMENT = struct.pack("<I", 0xD503201F) * (FINGERPRINT_BYTES // 4)
UPDATE = ANCHOR + FRAGMENT[len(ANCHOR):]
SECOND = TEXT + 0x200
PROFILE = Layout("fixture", {"Update": TEXT, "Another": SECOND}, {"InputSlots": SLOT}, {},
                 hashlib.sha256(UPDATE + FRAGMENT).hexdigest())
LAYOUTS = Layouts((PROFILE,), ("Update",), "", ("Update", ANCHOR))


def segment(name, address, start, stored, prot, section, va, size, offset, flags):
    return struct.pack("<II16sQQQQIIII", 0x19, 152, name, address, 0x1000 if name == b"__DATA" else 0x2000,
                       start, stored, prot, prot, 1, 0) + struct.pack(
        "<16s16sQQ8I", section, name, va, size, offset, 0, 0, 0, flags, 0, 0, 0)


def fixture(image_id, *, platform=2, data_size=0x20, relocation=0, data_relocation=None):
    if data_relocation is None:
        data_relocation = relocation
    data_address = DATA + data_relocation
    commands = [
        segment(b"__TEXT", BASE + relocation, 0, 0x2000, 5, b"__text", TEXT + relocation,
                0x400, 0x1000, 0x80000400),
        segment(b"__DATA", data_address, 0x2000, 0x100, 3, b"__bss", data_address + 0x100,
                data_size, 0, 1),
        struct.pack("<II16s", 0x1B, 24, image_id.bytes),
        struct.pack("<6I", 0x32, 24, platform, 0, 0, 0),
    ]
    rpath = b"@executable_path/Frameworks\0"
    length = (12 + len(rpath) + 7) & ~7
    commands.append((struct.pack("<3I", 0x8000001C, length, 12) + rpath).ljust(length, b"\0"))
    data = b"".join(commands)
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 2, len(commands), len(data), 0, 0)
    first = (header + data).ljust(0x1000, b"\0") + UPDATE
    return (first.ljust(0x1200, b"\0") + FRAGMENT).ljust(0x2100, b"\0")


def refused(path, data, message):
    path.write_bytes(data)
    try:
        match_layout(path, LAYOUTS)
    except ValueError as error:
        assert message in str(error), error
    else:
        raise AssertionError("Unexpected layout match.")
    assert path.read_bytes() == data


with tempfile.TemporaryDirectory(prefix="gpm-layout-test-") as stage:
    path = Path(stage) / "Game"
    for image_id in (uuid.uuid4(), uuid.uuid4()):
        path.write_bytes(fixture(image_id))
        image, layout = match_layout(path, LAYOUTS)
        assert image.uuid == image_id and layout is PROFILE
    modified = bytearray(path.read_bytes())
    modified[0x1010] ^= 1
    refused(path, modified, "No unique supported layout")
    refused(path, fixture(uuid.uuid4(), data_size=0xF00), "No unique supported layout")
    refused(path, fixture(uuid.uuid4(), platform=6), "Expected an iPhoneOS executable")
    refused(path, fixture(uuid.uuid4(), relocation=0x4000, data_relocation=0x8000),
            "No unique supported layout")
    refused(path, fixture(uuid.uuid4(), relocation=8), "No unique supported layout")
    changed = bytearray(fixture(uuid.uuid4(), relocation=0x4000))
    changed[0x1200] ^= 1
    refused(path, changed, "No unique supported layout")
    refused(path, fixture(uuid.uuid4(), relocation=0x4000, data_size=0xF00), "No unique supported layout")
    for delta in (0, 0x4000, -0x8000):
        path.write_bytes(fixture(uuid.uuid4(), relocation=delta))
        image, layout = match_layout(path, LAYOUTS)
        assert layout.code == {"Update": TEXT + delta, "Another": SECOND + delta}
        assert layout.data == {"InputSlots": SLOT + delta} and layout.relocation == delta
        patch_game(path, image, layout, LAYOUTS.hooks)
        patched = Image.read(path)
        assert patched.uuid == image.uuid
        assert any(tag == 0xC and LOAD_PATH.encode() in raw for tag, raw in patched.commands)
        assert path.read_bytes()[0x1010:0x1000 + FINGERPRINT_BYTES] == UPDATE[16:]

print("iOS layout recognition, relocation, unknown layouts, callback storage and patching passed.")
