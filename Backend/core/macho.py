"""Checkout compatibility for retained Python adapters; the implementation lives in Tools."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
try:
    from macho_uuid import (
        ARCH_TO_CPUTYPE as ARCH_TO_CPUTYPE,
        CPU_TYPE_ARM64 as CPU_TYPE_ARM64,
        CPU_TYPE_X86_64 as CPU_TYPE_X86_64,
        FAT_MAGIC as FAT_MAGIC,
        FAT_MAGIC_64 as FAT_MAGIC_64,
        LC_UUID as LC_UUID,
        MH_DYLIB as MH_DYLIB,
        MH_MAGIC_64 as MH_MAGIC_64,
        format_uuid as format_uuid,
        macho_slice_uuid as macho_slice_uuid,
        macho_uuid_or_none as macho_uuid_or_none,
    )
finally:
    sys.path.pop(0)
