"""Core LZ4 block compression/decompression contract."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core import lz4_block  # noqa: E402


def rejects(action, kind=ValueError):
    try:
        action()
    except kind:
        return
    raise AssertionError("Malformed LZ4 input or capacity was accepted")


payload = (b"Core LZ4 block primitive\x00" * 300) + bytes(range(256))
compressed = lz4_block.compress(payload, len(payload))
assert lz4_block.decompress(compressed, len(payload)) == payload
rejects(lambda: lz4_block.decompress(compressed, len(payload) - 1), lz4_block.LZ4BlockError)
rejects(lambda: lz4_block.compress(payload, len(payload) - 1), lz4_block.LZ4BlockError)
rejects(lambda: lz4_block.decompress(b"\x10", 1), lz4_block.LZ4BlockError)

print("core_lz4_block_ok")
