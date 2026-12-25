"""Lets the engine start without Homebrew's compression library.

Homebrew's .NET links libbrotli, which the engine never uses. macOS can only
refuse foreign code in the engine when the engine loads nothing but parts of
macOS, so the library is marked as "may be missing" in the packed program.
"""
import struct
import sys

LOAD_DYLIB_KINDS = (0xC, 0x80000018, 0x8000001F, 0x80000023)
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_DYLD_CHAINED_FIXUPS = 0x80000034
WEAK_IMPORT = 0x100

path = sys.argv[1]
with open(path, "rb") as file:
    data = bytearray(file.read())


def u32(at):
    return struct.unpack_from("<I", data, at)[0]


if u32(0) != 0xFEEDFACF:
    sys.exit(f"{path} is not a 64-bit Mac program")

at, ordinal, brotli, fixups = 32, 0, set(), None
for _ in range(u32(16)):
    kind, length = u32(at), u32(at + 4)
    if kind in LOAD_DYLIB_KINDS:
        ordinal += 1
        name = at + u32(at + 8)
        if b"libbrotli" in data[name:at + length]:
            brotli.add(ordinal)
            struct.pack_into("<I", data, at, LC_LOAD_WEAK_DYLIB)
            missing = b"/nowhere/libbrotli%d.dylib" % ordinal
            data[name:at + length] = missing.ljust(at + length - name, b"\0")
    elif kind == LC_DYLD_CHAINED_FIXUPS:
        fixups = u32(at + 8)
    at += length

if brotli:
    if fixups is None or u32(fixups + 20) != 1:
        sys.exit("The engine's list of borrowed functions has an unknown form")
    imports, count = fixups + u32(fixups + 8), u32(fixups + 16)
    for entry in range(imports, imports + 4 * count, 4):
        if u32(entry) & 0xFF in brotli:
            struct.pack_into("<I", data, entry, u32(entry) | WEAK_IMPORT)
    with open(path, "wb") as file:
        file.write(data)
