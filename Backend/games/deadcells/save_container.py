"""PC save envelope. Untouched chunks and header fields retain their bytes."""

from __future__ import annotations

import hashlib
import json
import struct
import zlib
from dataclasses import dataclass
from pathlib import Path

_HEADER_SIZE = 59
_CHECKSUM = slice(5, 25)
_DATA_FLAGS = (1, 2, 4, 8, 128, 256)
_MAX_PAYLOAD = 64 * 1024 * 1024


class SaveFormatError(ValueError):
    """An unsupported or incomplete Dead Cells save document."""


def _checksum(raw: bytes) -> bytes:
    return hashlib.sha1(raw[:5] + bytes(20) + raw[25:]).digest()


@dataclass(frozen=True)
class SaveContainer:
    original: bytes
    chunks: dict[int, bytes]

    @classmethod
    def decode(cls, raw: bytes) -> SaveContainer:
        if len(raw) < _HEADER_SIZE or raw[:5] != bytes.fromhex("DE AD CE 11 01"):
            raise SaveFormatError("Expected a PC Dead Cells save (format 1).")
        if raw[_CHECKSUM] != _checksum(raw):
            raise SaveFormatError("Dead Cells save checksum does not match.")
        flags = struct.unpack_from("<I", raw, 55)[0]
        if flags & ~0x1FF or not flags & 1:
            raise SaveFormatError("Unsupported Dead Cells save flags.")
        try:
            inflater = zlib.decompressobj()
            body = inflater.decompress(raw[_HEADER_SIZE:], _MAX_PAYLOAD + 1)
        except zlib.error as error:
            raise SaveFormatError("Invalid Dead Cells save compression.") from error
        if not inflater.eof or inflater.unused_data or len(body) > _MAX_PAYLOAD:
            raise SaveFormatError("Invalid Dead Cells compressed payload length.")
        chunks: dict[int, bytes] = {}
        offset = 0
        for bit in _DATA_FLAGS:
            if flags & bit:
                if offset + 4 > len(body):
                    raise SaveFormatError("Truncated Dead Cells chunk size.")
                size = struct.unpack_from("<I", body, offset)[0]
                offset += 4
                if offset + size > len(body):
                    raise SaveFormatError("Truncated Dead Cells chunk.")
                chunks[bit] = body[offset : offset + size]
                offset += size
        if offset != len(body):
            raise SaveFormatError("Unrecognized bytes follow the Dead Cells chunks.")
        return cls(raw, chunks)

    def encode(self, replacements: dict[int, bytes]) -> bytes:
        if replacements.keys() - self.chunks.keys():
            raise SaveFormatError("Cannot insert an absent save chunk.")
        if all(self.chunks[bit] == chunk for bit, chunk in replacements.items()):
            return self.original
        selected = [replacements.get(bit, chunk) for bit, chunk in self.chunks.items()]
        body = b"".join(struct.pack("<I", len(chunk)) + chunk for chunk in selected)
        if len(body) > _MAX_PAYLOAD:
            raise SaveFormatError("Edited save exceeds the maximum payload size.")
        raw = self.original[:_HEADER_SIZE] + zlib.compress(body, level=9)
        return raw[:5] + _checksum(raw) + raw[25:]


def read_json_object(raw: bytes) -> dict:
    def unique_object(pairs: list[tuple[str, object]]) -> dict:
        result = dict(pairs)
        if len(result) != len(pairs):
            raise SaveFormatError("Dead Cells JSON contains duplicate fields.")
        return result

    def invalid_constant(value: str) -> None:
        raise SaveFormatError(f"Unsupported JSON constant {value}.")

    try:
        value = json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except (UnicodeError, json.JSONDecodeError, RecursionError) as error:
        raise SaveFormatError("Unsupported Dead Cells JSON file.") from error
    if not isinstance(value, dict):
        raise SaveFormatError("Dead Cells JSON must contain an object.")
    return value


def read_file(path: Path) -> bytes:
    with path.open("rb") as source:
        contents = source.read(_MAX_PAYLOAD + 1)
    if len(contents) > _MAX_PAYLOAD:
        raise SaveFormatError("Dead Cells document exceeds the maximum file size.")
    return contents
