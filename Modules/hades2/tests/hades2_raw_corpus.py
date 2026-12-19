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


def _check_lua_edit(encoded, fixed, expected, *, decompress):
    assert encoded[:4] == b"SGB1", "signature changed"
    assert encoded[8:8 + len(fixed)] == fixed, "unrelated header bytes changed"
    assert struct.unpack_from("<I", encoded, 4)[0] == zlib.adler32(encoded[8:]), "checksum differs"
    block = encoded[12 + len(fixed):]
    assert struct.unpack_from("<I", encoded, 8 + len(fixed))[0] == len(block), "compressed size differs"
    assert decompress(block, len(expected) + 1) == expected, "edit changed unrelated Lua bytes, ordering or values"


def check_edit(version, encoded, *, decompress):
    _check_lua_edit(encoded, header(version), payload(1.25), decompress=decompress)


LARGE_TEXT = "🦄".encode() * 14_000


def edit_header(version):
    def text(value):
        return struct.pack("<I", len(value)) + value

    return (
        struct.pack("<HHQ", version, 0xffff, 2**64 - 1)
        + text(b"Home") + struct.pack("<IIII", 7, 6, 5, 4)
        + (struct.pack("<I", 0xffffffff) if version == 18 else b"")
        + b"\xff\x01" + struct.pack("<I", 2)
        + text(b"GameState") + text("🌙".encode()) + text(b"Hub_Main") + text(b"End")
    )


def edit_payload(seconds, kills=None):
    def str_value(data):
        return b"S" + struct.pack("<I", len(data)) + data

    def number(value):
        return b"N" + struct.pack("<d", value)

    game = (
        b"T" + struct.pack("<ii", 0, 3 if kills is None else 4)
        + str_value(b"Unknown") + str_value(LARGE_TEXT)
        + str_value(b"GameplayTime") + number(seconds)
        + str_value(b"Future") + str_value(b"\xff\x00")
    )
    if kills is not None:
        game += str_value(b"TotalRequiredEnemyKills") + number(kills)
    return (
        b"\x06T" + struct.pack("<ii", 1, 4)
        + str_value(b"GameState") + game
        + (str_value(b"Echo") + number(7.25)) * 2
        + number(1) + b"1" + b"10"  # Numeric 1 → true; boolean true → false.
        + b"-" + number(-0.0) + b"N" + bytes.fromhex("121234560000f87f")
        + str_value(b"\x80") + b"T" + struct.pack("<ii", 0, 1) + b"0" + str_value(b"abc")
    )


def compressed_edit(version):
    # Encode the repeated UTF-8 character as one real LZ4 match with offset 4.
    # The golden itself never depends on an implementation's compression output.
    def extra(length):
        runs, tail = divmod(length - 15, 255)
        return b"\xff" * runs + bytes([tail])

    lua = edit_payload(7.25)
    start = lua.index(LARGE_TEXT)
    literals = lua[:start + 4]
    match_length_code = len(LARGE_TEXT) - 4 - 4
    block = (
        b"\xff" + extra(len(literals)) + literals + b"\x04\x00" + extra(match_length_code)
        + literal_lz4(lua[start + len(LARGE_TEXT):])
    )
    return with_checksum(edit_header(version) + struct.pack("<I", len(block)) + block)


def _lua_text(text):
    data = text.encode()
    return b"S" + struct.pack("<I", len(data)) + data


def _lua_table(array, entries):
    return b"T" + struct.pack("<ii", array, len(entries) - array) + b"".join(k + v for k, v in entries)


def ordered_payload(points):
    flags = _lua_table(0, [(_lua_text("First"), b"1"), (_lua_text("Second"), b"0")])
    future = _lua_table(0, [(_lua_text("KeepMe"), _lua_text("yes"))])
    game = _lua_table(0, [
        (_lua_text("MetaPoints"), b"N" + struct.pack("<d", points)),
        (_lua_text("UnknownFutureField"), future),
        (_lua_text("OrderedFlags"), flags),
    ])
    return b"\x01" + _lua_table(0, [(_lua_text("GameState"), game)])


def partition_payload(array_key=True, hash_key=True):
    def number(key):
        return b"N" + struct.pack("<d", key)

    entries = [(number(1), _lua_text("a"))] if array_key else []
    entries.append((number(2), _lua_text("b")))
    if hash_key:
        entries.append((_lua_text("named"), _lua_text("c")))
    return b"\x01" + _lua_table(2 if array_key else 1, entries)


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
        yield f"edit-{version}", compressed_edit(version)
    yield "ordered-edit", container(18, literal_lz4(ordered_payload(123.0)))
    yield "partition-edit", container(18, literal_lz4(partition_payload()))
    yield "empty-root", container(17, literal_lz4(b"\x01" + EMPTY_TABLE))
    yield "max-roots", container(18, literal_lz4(b"\xff" + EMPTY_TABLE + b"1" * 254))
    yield "max-length", bounded_document(MAX_DECODED_BYTES)


def refused():
    raw = original(18)
    for name, blob in (
        ("bad-magic", b"Nope" + raw[4:]),
        ("bad-checksum", raw[:4] + bytes([raw[4] ^ 1]) + raw[5:]),
        ("truncated-magic", raw[:3]),
        ("truncated-header", raw[:12]),
        ("truncated-file", raw[:-1]),
        ("unknown-version", with_checksum(bytes([19]) + raw[9:])),
        ("trailing-file", with_checksum(raw[8:] + b"extra")),
        ("truncated-block", with_checksum(raw[8:-1])),
    ):
        yield name, blob
    for name, block in (
        ("empty-lz4", b""),
        ("zero-match-offset", b"\x00\x00\x00"),
        ("match-before-output", b"\x00\x05\x00"),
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


def unpack_lz4(block, limit):
    import ctypes

    import sys

    buffer = ctypes.create_string_buffer(limit)
    if sys.platform == "linux":
        decode = ctypes.CDLL("liblz4.so.1").LZ4_decompress_safe
        decode.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
        decode.restype = ctypes.c_int
        count = decode(block, buffer, len(block), limit)
        return buffer.raw[:count] if count > 0 else b""
    decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
                       ctypes.c_void_p, ctypes.c_int]
    decode.restype = ctypes.c_size_t
    count = decode(buffer, limit, block, len(block), None, 0x101)  # COMPRESSION_LZ4_RAW
    return buffer.raw[:count]


def replay(binary, root):
    import subprocess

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
        check_edit(version, (root / f"physical-{version}.edited").read_bytes(), decompress=unpack_lz4)
        edited = (root / f"edit-{version}.edited").read_bytes()
        assert len(edited) < 5000, "structured edit did not keep the Unicode payload compressed"
        _check_lua_edit(edited, edit_header(version), edit_payload(1.25, 53), decompress=unpack_lz4)
    for filename, lua in (
        ("ordered-edit.edited", ordered_payload(999.0)),
        ("partition-edit.array-edited", partition_payload(array_key=False)),
        ("partition-edit.hash-edited", partition_payload(array_key=False, hash_key=False)),
    ):
        _check_lua_edit((root / filename).read_bytes(), header(18), lua, decompress=unpack_lz4)
    print(f"Hades II independent SGB1: {tests} valid, {refusals} refused; v17/v18 exact edits and Lua partitions")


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
