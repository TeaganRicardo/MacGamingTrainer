"""Pure-Python thin and universal Mach-O LC_UUID inspection."""

from __future__ import annotations

from pathlib import Path
import struct
from typing import Optional, Union

FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_X86_64 = 0x01000007
CPU_TYPE_ARM64 = 0x0100000C
MH_DYLIB = 6
LC_UUID = 0x1B

ARCH_TO_CPUTYPE: dict[str, int] = {
    "x86_64": CPU_TYPE_X86_64,
    "arm64": CPU_TYPE_ARM64,
}


def format_uuid(raw_bytes: bytes, *, dashed: bool = True) -> str:
    """Format 16 raw UUID bytes as uppercase hex, optionally hyphenated."""
    if len(raw_bytes) != 16:
        raise ValueError("LC_UUID payload must be exactly 16 bytes")
    hex_str = raw_bytes.hex().upper()
    if not dashed:
        return hex_str
    return f"{hex_str[0:8]}-{hex_str[8:12]}-{hex_str[12:16]}-{hex_str[16:20]}-{hex_str[20:32]}"


def _resolve_cputype(target_cputype: Optional[int], architecture: Optional[str]) -> int:
    if target_cputype is not None:
        return int(target_cputype)
    if architecture is not None:
        if architecture not in ARCH_TO_CPUTYPE:
            raise ValueError(f"Unsupported Mach-O architecture: {architecture!r}")
        return ARCH_TO_CPUTYPE[architecture]
    raise ValueError("Either target_cputype or architecture must be specified")


def _macho64_slice_uuid(
    stream,
    *,
    slice_offset: int,
    slice_size: int,
    target_cputype: int,
    require_filetype: Optional[int],
    dashed: bool,
) -> str:
    if slice_size < 32:
        raise ValueError("Incomplete Mach-O slice")
    stream.seek(slice_offset)
    header = stream.read(32)
    if len(header) != 32:
        raise ValueError("Incomplete Mach-O slice")
    magic, cpu, _, kind, count, command_bytes, _, _ = struct.unpack("<8I", header)
    if magic != MH_MAGIC_64 or cpu != target_cputype or command_bytes > slice_size - 32:
        raise ValueError(f"Not a 64-bit Mach-O image for cputype 0x{target_cputype:x}")
    if require_filetype is not None and kind != require_filetype:
        raise ValueError(f"Mach-O image has unexpected filetype 0x{kind:x} (expected 0x{require_filetype:x})")

    cursor = 0
    for _ in range(count):
        if cursor + 8 > command_bytes:
            break
        stream.seek(slice_offset + 32 + cursor)
        command_header = stream.read(8)
        if len(command_header) != 8:
            break
        command, length = struct.unpack("<II", command_header)
        if length < 8 or cursor + length > command_bytes:
            break
        if command == LC_UUID and length == 24:
            raw_uuid = stream.read(16)
            if len(raw_uuid) == 16:
                return format_uuid(raw_uuid, dashed=dashed)
            break
        cursor += length
    raise ValueError("Mach-O slice has no LC_UUID")


def macho_slice_uuid(
    path: Union[Path, str],
    *,
    target_cputype: Optional[int] = None,
    architecture: Optional[str] = None,
    require_filetype: Optional[int] = None,
    allow_fat: bool = True,
    dashed: bool = True,
) -> str:
    """Read LC_UUID from a thin or universal Mach-O without loading the image into memory."""
    cputype = _resolve_cputype(target_cputype, architecture)
    with Path(path).open("rb") as stream:
        stream.seek(0, 2)
        file_size = stream.tell()
        if file_size < 8:
            raise ValueError("Incomplete Mach-O image")
        stream.seek(0)
        header = stream.read(8)
        if len(header) != 8:
            raise ValueError("Incomplete Mach-O image")
        be_magic, nfat_arch = struct.unpack(">II", header)

        if be_magic in (FAT_MAGIC, FAT_MAGIC_64):
            if not allow_fat:
                raise ValueError("Universal Mach-O images are not supported for this target")
            arch_size = 20 if be_magic == FAT_MAGIC else 32
            table_size = nfat_arch * arch_size
            if nfat_arch == 0 or nfat_arch > 16 or 8 + table_size > file_size:
                raise ValueError("Invalid universal Mach-O header")
            arch_table = stream.read(table_size)
            if len(arch_table) != table_size:
                raise ValueError("Truncated universal Mach-O architecture table")
            for index in range(nfat_arch):
                if be_magic == FAT_MAGIC:
                    slice_cpu, _, offset, size, _ = struct.unpack_from(">5I", arch_table, index * arch_size)
                else:
                    slice_cpu, _, offset, size, _, _ = struct.unpack_from(">IIQQII", arch_table, index * arch_size)
                if slice_cpu == cputype:
                    if size < 32 or offset > file_size or size > file_size - offset:
                        raise ValueError("Truncated universal Mach-O slice")
                    return _macho64_slice_uuid(
                        stream,
                        slice_offset=offset,
                        slice_size=size,
                        target_cputype=cputype,
                        require_filetype=require_filetype,
                        dashed=dashed,
                    )
            raise ValueError(f"Universal Mach-O does not contain required slice 0x{cputype:x}")

        return _macho64_slice_uuid(
            stream,
            slice_offset=0,
            slice_size=file_size,
            target_cputype=cputype,
            require_filetype=require_filetype,
            dashed=dashed,
        )


def macho_uuid_or_none(
    path: Union[Path, str],
    *,
    target_cputype: Optional[int] = None,
    architecture: Optional[str] = None,
    require_filetype: Optional[int] = None,
    allow_fat: bool = True,
    dashed: bool = True,
) -> Optional[str]:
    """Return formatted `LC_UUID`, or `None` when the image is missing or malformed."""
    try:
        return macho_slice_uuid(
            path,
            target_cputype=target_cputype,
            architecture=architecture,
            require_filetype=require_filetype,
            allow_fat=allow_fat,
            dashed=dashed,
        )
    except (OSError, ValueError):
        return None
