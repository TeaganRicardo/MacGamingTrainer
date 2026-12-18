"""Independent v17/v18 SGB1 vectors, not serialized by either Save implementation.

Replay on macOS: python3 -I -S hades2_raw_corpus.py /path/to/prebuilt/codec
"""

import struct
import zlib


def header(version):
    # Empty location, four counters, optional cosmetics, modes and three empty sections.
    return struct.pack("<HHQ", version, 3, 42) + bytes(20) + (bytes(4) if version == 18 else b"") + bytes(14)


def named_header(version):
    # Non-zero golden fields that expose misaligned v17/v18 counters and names.
    def text(value):
        return struct.pack("<I", len(value)) + value

    return (
        struct.pack("<HHQ", version, 3, 0x0102030405060708)
        + text(b"Crossroads")
        + struct.pack("<IIII", 42, 314, 9, 30)
        + (struct.pack("<I", 17) if version == 18 else b"")
        + b"\x00\x01"
        + struct.pack("<I", 2)
        + text(b"GameState")
        + text(b"CurrentRun")
        + text(b"Hub_Main")
        + text(b"F_Opening01")
    )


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


def literal_lz4(lua):
    if len(lua) < 15:
        return bytes([len(lua) << 4]) + lua
    runs, tail = divmod(len(lua) - 15, 255)
    return b"\xf0" + b"\xff" * runs + bytes([tail]) + lua


def with_checksum(body):
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


def container(version, block):
    return with_checksum(header(version) + struct.pack("<I", len(block)) + block)


def original(version):
    return container(version, literal_lz4(payload(7.25)))


def check_edit(version, encoded, *, decompress):
    fixed = header(version)
    assert encoded[:4] == b"SGB1", "signature changed"
    assert encoded[8:8 + len(fixed)] == fixed, "unrelated header bytes changed"
    assert struct.unpack_from("<I", encoded, 4)[0] == zlib.adler32(encoded[8:]), "checksum differs"
    block = encoded[12 + len(fixed):]
    assert struct.unpack_from("<I", encoded, 8 + len(fixed))[0] == len(block), "compressed size differs"
    assert decompress(block, 1024) == payload(1.25), "edit changed unrelated Lua bytes, ordering or values"


# Fixed decoded-byte boundary of the Save codec contract. Do not take it
# from either implementation: a regression in the limit must fail this test.
MAX_DECODED_BYTES = 6_258_688
EMPTY_TABLE = b"T" + bytes(8)
ONE_FIELD = b"T" + struct.pack("<ii", 0, 1)


def bounded_document(size):
    lua = b"\x02" + EMPTY_TABLE + b"S" + struct.pack("<i", size - 15) + bytes(size - 15)
    assert len(lua) == size
    return container(18, literal_lz4(lua))


def accepted():
    for version in (17, 18):
        yield f"physical-{version}", original(version)
        block = literal_lz4(payload(7.25))
        yield f"named-{version}", with_checksum(named_header(version) + struct.pack("<I", len(block)) + block)
    yield "empty-root", container(17, literal_lz4(b"\x01" + EMPTY_TABLE))
    yield "max-roots", container(18, literal_lz4(b"\xff" + EMPTY_TABLE + b"1" * 254))
    yield "max-length", bounded_document(MAX_DECODED_BYTES)


def refused():
    raw = original(18)
    for name, blob in (
        ("bad-magic", b"Nope" + raw[4:]),
        ("bad-checksum", raw[:4] + bytes([raw[4] ^ 1]) + raw[5:]),
        ("truncated-file", raw[:-1]),
        ("unknown-version", with_checksum(bytes([19]) + raw[9:])),
        ("trailing-file", with_checksum(raw[8:] + b"extra")),
        ("truncated-block", with_checksum(raw[8:-1])),
    ):
        yield name, blob
    for name, block in (
        ("empty-lz4", b""),
        ("zero-match-offset", b"\x00\x00\x00"),
        ("truncated-literal-extension", b"\xff"),
        ("truncated-literals", b"\xf0\x00"),
    ):
        yield name, container(18, block)
    for name, lua in (
        ("missing-root-count", b""),
        ("zero-roots", b"\x00"),
        ("scalar-root", b"\x011"),
        ("trailing-lua", b"\x01" + EMPTY_TABLE + b"-"),
        ("negative-table-count", b"\x01T" + struct.pack("<ii", -1, 1)),
        ("nil-key", b"\x01" + ONE_FIELD + b"--"),
        ("table-key", b"\x01" + ONE_FIELD + EMPTY_TABLE + b"-"),
        ("nan-key", b"\x01" + ONE_FIELD + b"N" + bytes.fromhex("000000000000f87f") + b"1"),
        ("negative-string-length", b"\x01" + ONE_FIELD + b"1S" + struct.pack("<i", -1)),
        ("unknown-value-tag", b"\x01" + ONE_FIELD + b"0X"),
        ("truncated-number", b"\x01" + ONE_FIELD + b"1N\x00"),
        ("table-depth", b"\x01" + (ONE_FIELD + b"1") * 129 + EMPTY_TABLE),
    ):
        yield name, container(18, literal_lz4(lua))
    yield "over-decoded-limit", bounded_document(MAX_DECODED_BYTES + 1)


def replay(binary, root):
    import ctypes
    import subprocess

    decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
                       ctypes.c_void_p, ctypes.c_int]
    decode.restype = ctypes.c_size_t

    def unpack(block, limit):
        buffer = ctypes.create_string_buffer(limit)
        count = decode(buffer, limit, block, len(block), None, 0x101)  # COMPRESSION_LZ4_RAW
        return buffer.raw[:count]

    tests = 0
    for name, data in accepted():
        (root / name).write_bytes(data)
        tests += 1
    refusals = 0
    for name, data in refused():
        (root / f"reject-{name}").write_bytes(data)
        refusals += 1
    subprocess.run([binary.resolve(), root], cwd=root, check=True, timeout=15)
    for version in (17, 18):
        check_edit(version, (root / f"physical-{version}.edited").read_bytes(), decompress=unpack)
    print(f"Hades II independent SGB1: {tests} valid, {refusals} refused, v17/v18 exact Lua edit bytes")


if __name__ == "__main__":
    from pathlib import Path
    import sys
    import tempfile

    binary = Path(sys.argv[1])
    if len(sys.argv) == 3:
        root = Path(sys.argv[2]).resolve()
        root.mkdir()
        replay(binary, root)
    else:
        with tempfile.TemporaryDirectory() as directory:
            replay(binary, Path(directory))
