"""Exact-image loading for Hades-owned, process-lifetime native libraries."""

from core.macho import CPU_TYPE_ARM64, MH_DYLIB, macho_slice_uuid
from debugger.native_image import load_native_image


def image_uuid(path):
    return macho_slice_uuid(
        path,
        target_cputype=CPU_TYPE_ARM64,
        require_filetype=MH_DYLIB,
        allow_fat=False,
        dashed=False,
    )


def load_native_library(transport, lldb, path, *, abi_symbol, abi_version, exports):
    """Load only into the independently verified supported game, while stopped."""
    if transport.runtime_uuid != transport.known_uuid:
        raise ValueError("Native library requires the supported Hades II image UUID")
    return load_native_image(
        transport.target,
        transport.process,
        lldb,
        path,
        game_uuid=transport.known_uuid,
        cputype=CPU_TYPE_ARM64,
        allow_fat=False,
        abi_symbol=abi_symbol,
        abi_version=abi_version,
        exports=exports,
    )
