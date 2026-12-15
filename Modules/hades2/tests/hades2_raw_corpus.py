"""Independent v17/v18 SGB1 vectors, not serialized by either Save implementation.

Replay on macOS: python3 -I -S hades2_raw_corpus.py /path/to/prebuilt/codec
"""

import struct
import zlib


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


def check_edit(version, encoded, *, decompress=None):
    from save_conformance import check_bytes

    if decompress is None:  # Existing differential and portable Python tests.
        from core import lz4_block
        decompress = lz4_block.decompress
    fixed = header(version)
    check_bytes("signature", encoded[:4], b"SGB1")
    check_bytes("untouched header", encoded[8:8 + len(fixed)], fixed)
    assert struct.unpack_from("<I", encoded, 4)[0] == zlib.adler32(encoded[8:])
    block = encoded[12 + len(fixed):]
    assert struct.unpack_from("<I", encoded, 8 + len(fixed))[0] == len(block)
    check_bytes("one-number edit", decompress(block, 1024), payload(1.25))


if __name__ == "__main__":
    import ctypes
    from pathlib import Path
    import subprocess
    import sys
    import tempfile

    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
    decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
                       ctypes.c_void_p, ctypes.c_int]
    decode.restype = ctypes.c_size_t

    def unpack(block, limit):
        buffer = ctypes.create_string_buffer(limit)
        count = decode(buffer, limit, block, len(block), None, 0x101)  # COMPRESSION_LZ4_RAW
        return buffer.raw[:count]

    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for version in (17, 18):
            (root / f"physical-{version}").write_bytes(original(version))
        subprocess.run([Path(sys.argv[1]).resolve(), root], cwd=root, check=True, timeout=15)
        for version in (17, 18):
            check_edit(version, (root / f"physical-{version}.edited").read_bytes(), decompress=unpack)
        print("Hades II independent v17/v18 physical key order and unknown bytes passed")
