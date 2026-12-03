"""Match the native iOS layouts used by the Framework and package builder."""

from dataclasses import dataclass
import hashlib
import json
import mmap
from pathlib import Path
import plistlib
import struct
import sys
import uuid


MANIFEST = Path(__file__).resolve().parents[1] / "Profiles/Layouts.json"
FINGERPRINT_BYTES = 96
HOOK_SIZE = 16
IOS_PLATFORM = 2
FRAMEWORK_PROFILE_KEY = "GPMLayoutManifestSHA256"
RELOCATION_KEY = "GPMLayoutRelocation"
ADRP_PAGE_SIZE = 1 << 12


@dataclass
class Layout:
    name: str
    code: dict
    data: dict
    managed: dict
    digest: str
    relocation: int = 0


@dataclass
class Layouts:
    entries: tuple
    hooks: tuple
    manifest_digest: str
    relocation_anchor: tuple

    @classmethod
    def load(cls):
        raw = MANIFEST.read_bytes()
        document = json.loads(raw)

        def column(key, index):
            return {name: int(values[index], 16) for name, values in document[key].items()}

        entries = tuple(
            Layout(entry["id"], column("code", index), column("data", index),
                   column("managed", index), entry["codeDigest"])
            for index, entry in enumerate(document["layouts"])
        )
        anchor = document["relocationAnchor"]
        instructions = [int(word, 16) for word in anchor["instructions"]]
        signature = struct.pack(f"<{len(instructions)}I", *instructions)
        return cls(entries, tuple(document["hookOrder"]), hashlib.sha256(raw).hexdigest(),
                   (anchor["symbol"], signature))


@dataclass
class Section:
    address: int
    size: int
    offset: int
    flags: int


@dataclass
class Segment:
    address: int
    size: int
    offset: int
    stored: int
    protection: int
    sections: tuple

    def contains(self, address, size):
        return self.address <= address and address + size <= self.address + self.size


@dataclass
class Image:
    commands: list
    command_size: int
    uuid: uuid.UUID
    segments: dict

    @classmethod
    def read(cls, executable):
        with executable.open("rb") as stream:
            raw = stream.read(32)
            if len(raw) != 32:
                raise ValueError("Incomplete Mach-O header.")
            magic, cpu, subtype, filetype, count, size, _, _ = struct.unpack("<8I", raw)
            if (magic, cpu, subtype, filetype) != (0xFEEDFACF, 0x0100000C, 0, 2) or size > 1 << 20:
                raise ValueError("Expected a thin iPhoneOS arm64 main executable.")
            binary_size = executable.stat().st_size
            data = stream.read(size)
        offset, commands = 0, []
        image_ids, platforms, segments = [], [], {}
        while offset < len(data) and len(commands) < count:
            if offset + 8 > len(data):
                raise ValueError("Incomplete Mach-O load command.")
            tag, length = struct.unpack_from("<II", data, offset)
            if length < 8 or length % 8 or offset + length > len(data):
                raise ValueError("Invalid Mach-O load command.")
            raw = data[offset:offset + length]
            offset += length
            commands.append((tag, raw))
            if tag == 0x1B and length == 24:
                image_ids.append(uuid.UUID(bytes=raw[8:24]))
            elif tag == 0x32 and length >= 24:
                platforms.append(struct.unpack_from("<I", raw, 8)[0])
            elif tag in (0x21, 0x2C):
                if length < 20 or struct.unpack_from("<I", raw, 16)[0]:
                    raise ValueError("Expected an unencrypted iPhoneOS executable.")
            elif tag == 0x19:
                if length < 72:
                    raise ValueError("Incomplete Mach-O segment.")
                _, _, name, address, extent, start, stored, _, prot, sections, _ = \
                    struct.unpack_from("<II16sQQQQIIII", raw)
                name = name.rstrip(b"\0")
                if name in segments or stored > extent or start + stored > binary_size:
                    raise ValueError("Invalid Mach-O segment extent.")
                if length != 72 + 80 * sections:
                    raise ValueError("Invalid Mach-O section table.")
                entries = []
                for index in range(sections):
                    pos = 72 + 80 * index
                    va, length, file_offset = struct.unpack_from("<QQI", raw, pos + 32)
                    flags = struct.unpack_from("<I", raw, pos + 64)[0]
                    if va < address or va + length > address + extent:
                        raise ValueError("Mach-O section falls outside its segment.")
                    entries.append(Section(va, length, file_offset, flags))
                segments[name] = Segment(address, extent, start, stored, prot, tuple(entries))
        if offset != size or len(commands) != count:
            raise ValueError("Incomplete Mach-O load commands.")
        if platforms != [IOS_PLATFORM] or len(image_ids) != 1 or not image_ids[0].int:
            raise ValueError("Expected an iPhoneOS executable with a build UUID.")
        return cls(commands, size, image_ids[0], segments)

    def code_offset(self, address, size):
        text = self.segments.get(b"__TEXT")
        if text and text.protection == 5:
            for section in text.sections:
                if (section.flags & 0x80000400 and section.address <= address
                        and address + size <= section.address + section.size):
                    offset = section.offset + address - section.address
                    if text.offset <= offset and offset + size <= text.offset + text.stored:
                        return offset
        raise ValueError(f"Code address {address:#x} is outside the executable section.")

    def validate_data(self, data, num_hooks):
        segment = self.segments.get(b"__DATA")
        if not segment or segment.protection != 3:
            raise ValueError("The game has no compatible writable data segment.")
        slots = data["InputSlots"]
        if not (slots % 8 == 0 and segment.contains(slots, 8 * num_hooks)
                and segment.address + segment.stored <= slots
                and all(s.address + s.size <= slots for s in segment.sections)):
            raise ValueError("The input callback storage is unavailable.")
        for name, address in data.items():
            if name == "InputSlots":
                continue
            width = 4 if name.startswith(("Scene", "Alternate")) else 8
            if address % width or not any(
                s.address <= address and address + width <= s.address + s.size
                for s in segment.sections
            ):
                raise ValueError(f"Invalid data layout for {name}.")


def fingerprint_matches(stream, image, layout, hook_count):
    try:
        image.validate_data(layout.data, hook_count)
        digest = hashlib.sha256()
        for address in layout.code.values():
            stream.seek(image.code_offset(address, FINGERPRINT_BYTES))
            blob = stream.read(FINGERPRINT_BYTES)
            if len(blob) != FINGERPRINT_BYTES:
                return False
            digest.update(blob)
        return digest.hexdigest() == layout.digest
    except ValueError:
        return False


def relocated_layouts(stream, image, layouts):
    text = image.segments.get(b"__TEXT")
    if not text or text.protection != 5:
        return
    symbol, signature = layouts.relocation_anchor
    hook_count = len(layouts.hooks)
    checked = set()
    with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as binary:
        for section in text.sections:
            end = section.offset + section.size
            if not (section.flags & 0x80000400 and text.offset <= section.offset
                    and end <= text.offset + text.stored):
                continue
            position = binary.find(signature, section.offset, end)
            while position != -1:
                address = section.address + position - section.offset
                for layout in layouts.entries:
                    delta = address - layout.code[symbol]
                    # ADRP encodes a page-relative address. A full-page move keeps
                    # both its immediate and the following in-page offset valid.
                    if not delta or delta % ADRP_PAGE_SIZE or (layout.name, delta) in checked:
                        continue
                    checked.add((layout.name, delta))
                    candidate = Layout(layout.name,
                                       {key: value + delta for key, value in layout.code.items()},
                                       {key: value + delta for key, value in layout.data.items()},
                                       layout.managed, layout.digest, delta)
                    if fingerprint_matches(binary, image, candidate, hook_count):
                        yield candidate
                position = binary.find(signature, position + 1, end)


def match_layout(executable, layouts):
    image = Image.read(executable)
    with executable.open("rb") as stream:
        matched = [layout for layout in layouts.entries
                   if fingerprint_matches(stream, image, layout, len(layouts.hooks))]
        if not matched:
            matched = list(relocated_layouts(stream, image, layouts))
    if len(matched) != 1:
        raise ValueError(f"No unique supported layout for executable UUID {image.uuid}.")
    return image, matched[0]


def write_build_inputs(header, plist_template, output_plist):
    layouts = Layouts.load()
    first = layouts.entries[0]
    symbols = tuple(first.code) + tuple(first.data)
    fields = tuple(first.managed)
    lines = [
        "// Generated from Profiles/Layouts.json.",
        "#pragma once",
        "#include <array>",
        "#include <cstddef>",
        "#include <cstdint>",
        "namespace PadMode {",
        "enum class GameSymbol : size_t {",
        *(f"    {name}," for name in symbols),
        "    Count",
        "};",
        "enum class GameHook : size_t {",
        *(f"    {name}," for name in layouts.hooks),
        "    Count",
        "};",
        "struct ManagedLayout {",
        *(f"    unsigned {field};" for field in fields),
        "};",
        "struct GameLayout {",
        "    const char *name;",
        "    std::array<uintptr_t, static_cast<size_t>(GameSymbol::Count)> addresses;",
        "    ManagedLayout managed;",
        "};",
        "inline constexpr GameLayout gameLayouts[] = {",
    ]
    for layout in layouts.entries:
        addresses = {**layout.code, **layout.data}
        lines.extend([
            f'    {{"{layout.name}",',
            "     {" + ",\n      ".join(
                ", ".join(f"{addresses[name]:#x}" for name in symbols[index:index + 6])
                for index in range(0, len(symbols), 6)
            ) + "},",
            "     {" + ", ".join(str(layout.managed[name]) for name in fields) + "}},",
        ])
    lines.extend([
        "};",
        "inline constexpr GameSymbol gameHookSymbols[] = {",
        *(f"    GameSymbol::{name}," for name in layouts.hooks),
        "};",
        f"inline constexpr unsigned GameHookSize = {HOOK_SIZE};",
        f"inline constexpr uintptr_t AddressPageSize = {ADRP_PAGE_SIZE};",
        f'inline constexpr char LayoutManifestDigest[] = "{layouts.manifest_digest}";',
        "}  // namespace PadMode",
    ])
    header.write_text("\n".join(lines) + "\n")
    info = plistlib.loads(plist_template.read_bytes())
    info[FRAMEWORK_PROFILE_KEY] = layouts.manifest_digest
    output_plist.write_bytes(plistlib.dumps(info))


if __name__ == "__main__":
    write_build_inputs(*(Path(argument) for argument in sys.argv[1:]))
