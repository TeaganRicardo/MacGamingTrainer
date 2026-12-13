"""Independent v17/v18 SGB1 vectors, not serialized by either Save implementation."""

import struct
import zlib

from core import lz4_block
from save_conformance import check_bytes


def header(version):
    # Empty location, four counters, optional cosmetics, modes and three empty sections.
    return struct.pack("<HHQ", version, 3, 42) + bytes(20) + (bytes(4) if version == 18 else b"") + bytes(14)


def payload(seconds):
    # Two roots. The first allocates one array slot + five hash entries.
    # Keep duplicate strings, boolean vs numeric keys, NaN payload, binary string
    # and a second negative-zero root even though the editor sees only one number.
    return (
        b"\x02T" + struct.pack("<ii", 1, 5)
        + b"S\x09\0\0\0GameStateT" + struct.pack("<ii", 0, 1)
        + b"S\x0c\0\0\0GameplayTimeN" + struct.pack("<d", seconds)
        + b"S\x04\0\0\0Echo0S\x04\0\0\0Echo1"
        + b"1S\x02\0\0\0\xff\0N" + struct.pack("<d", 1)
        + b"N" + bytes.fromhex("121234560000f87f")
        + b"N" + struct.pack("<d", 1.0) + b"0"
        + b"N" + bytes.fromhex("0000000000000080")
    )


def original(version):
    lua = payload(7.25)
    block = bytes([0xF0, len(lua) - 15]) + lua  # one literal run
    body = header(version) + struct.pack("<I", len(block)) + block
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


def check_edit(version, encoded):
    fixed = header(version)
    check_bytes("signature", encoded[:4], b"SGB1")
    check_bytes("untouched header", encoded[8:8 + len(fixed)], fixed)
    assert struct.unpack_from("<I", encoded, 4)[0] == zlib.adler32(encoded[8:])
    block = encoded[12 + len(fixed):]
    assert struct.unpack_from("<I", encoded, 8 + len(fixed))[0] == len(block)
    check_bytes("one-number edit", lz4_block.decompress(block, 1024), payload(1.25))
