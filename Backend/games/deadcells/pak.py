"""Read selected local game assets and write regular, unstamped Workshop PAKs."""

from __future__ import annotations

import io
import struct
import zlib
from pathlib import Path


class PakFormatError(ValueError):
    """A game asset archive or its requested entry is invalid."""


class Pak:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.entries: dict[str, tuple[int, int, int]] = {}
        with path.open("rb") as source:
            tag, version, self.data_start, size = _read(source, "<3sBII")
            if (
                tag != b"PAK" or version not in (0, 1)
                or not 16 <= self.data_start <= 16 * 1024 * 1024
                or self.data_start + size != path.stat().st_size
            ):
                raise PakFormatError("Unsupported Dead Cells asset archive.")
            header = io.BytesIO(source.read(self.data_start - 12))
            if version == 1:
                header.seek(64)  # The base archive's version stamp is a read-only header field.
            self._entry(header, "", size, 0)
            if header.read() != b"DATA":
                raise PakFormatError("Invalid PAK directory length.")

    def _entry(self, stream: io.BytesIO, parent: str, size: int, depth: int) -> None:
        (length,) = _read(stream, "<B")
        name = stream.read(length).decode("utf-8")
        (flags,) = _read(stream, "<B")
        if depth > 32 or flags & ~3 or "/" in name or "\\" in name or name in {".", ".."}:
            raise PakFormatError("Invalid entry in Dead Cells archive.")
        if (depth == 0 and (name or flags != 1)) or (depth > 0 and not name):
            raise PakFormatError("Invalid PAK root or entry name.")
        full_name = f"{parent}/{name}" if parent else name
        if flags & 1:
            (count,) = _read(stream, "<I")
            if count > 200_000:
                raise PakFormatError("Invalid PAK directory size.")
            for _ in range(count):
                self._entry(stream, full_name, size, depth + 1)
        else:
            offset, length, check = _read(stream, "<QII" if flags & 2 else "<III")
            if offset + length > size or full_name in self.entries:
                raise PakFormatError("Invalid PAK file offset or duplicate entry.")
            self.entries[full_name] = (offset, length, check)

    def read(self, name: str) -> bytes:
        if name not in self.entries:
            raise PakFormatError(f"Missing game asset {name}.")
        offset, length, check = self.entries[name]
        if length > 64 * 1024 * 1024:
            raise PakFormatError("Game asset is too large.")
        with self.path.open("rb") as source:
            source.seek(self.data_start + offset)
            contents = source.read(length)
        if len(contents) != length or zlib.adler32(contents) != check:
            raise PakFormatError(f"Game asset {name} failed its checksum.")
        return contents


def _read(stream, fmt):
    size = struct.calcsize(fmt)
    data = stream.read(size)
    if len(data) != size:
        raise PakFormatError("Truncated PAK header.")
    return struct.unpack(fmt, data)


def workshop_pak(name: str, contents: bytes) -> bytes:
    file_name = name.encode("utf-8")
    if not 0 < len(file_name) <= 255 or "/" in name or "\\" in name:
        raise PakFormatError("Expected a Workshop archive root file.")
    root = b"\0\1" + struct.pack("<I", 1)
    entry = bytes((len(file_name),)) + file_name + b"\0" + struct.pack(
        "<III", 0, len(contents), zlib.adler32(contents)
    )
    index = root + entry + b"DATA"
    return struct.pack("<3sBII", b"PAK", 0, 12 + len(index), len(contents)) + index + contents
