"""Load a packaged native image into a stopped, verified game process.

The image stays loaded for the life of the game process, because callbacks it
installs can outlive the debugger attachment. An image that is already loaded
must match the packaged slice UUID; it is never unloaded to hide a mismatch.
"""

from dataclasses import dataclass
from pathlib import Path

from core.macho import MH_DYLIB, macho_slice_uuid


@dataclass(frozen=True)
class LoadedNativeImage:
    path: Path
    target_header_base: int
    addresses: dict


def _unique_code_address(target, module, lldb, name):
    addresses = set()
    for candidate in (name, "_" + name):
        matches = module.FindSymbols(candidate, lldb.eSymbolTypeCode)
        for index in range(matches.GetSize()):
            symbol = matches.GetContextAtIndex(index).GetSymbol()
            if symbol.IsValid():
                address = symbol.GetStartAddress().GetLoadAddress(target)
                if address not in (0, lldb.LLDB_INVALID_ADDRESS):
                    addresses.add(address)
    if len(addresses) != 1:
        raise ValueError("Native library export is missing or ambiguous: " + name)
    return addresses.pop()


def load_native_image(
    target, process, lldb, path, *, game_uuid, cputype, allow_fat, abi_symbol, abi_version=None, exports=()
):
    """Load `path` into the game whose main image has `game_uuid`; return its export addresses.

    `abi_symbol` must resolve. With `abi_version`, it is also called on the
    selected thread and must return that version. Raises ValueError or OSError.
    """
    game_module = target.GetModuleAtIndex(0)
    if not game_module.IsValid() or game_module.GetUUIDString() != game_uuid:
        raise ValueError("Native library game image no longer matches the verified target")
    base = game_module.GetObjectFileHeaderAddress().GetLoadAddress(target)
    if base in (0, lldb.LLDB_INVALID_ADDRESS):
        raise ValueError("Cannot locate the verified game image header")
    # dyld records canonical paths (for example /private/tmp on macOS).
    # Resolve the package alias before asking LLDB to match the loaded module.
    path = Path(path).resolve(strict=True)
    expected_uuid = macho_slice_uuid(
        path, target_cputype=cputype, require_filetype=MH_DYLIB, allow_fat=allow_fat, dashed=False
    )
    spec = lldb.SBFileSpec(str(path))
    module = target.FindModule(spec)
    if not module.IsValid():
        error = lldb.SBError()
        token = process.LoadImage(spec, error)
        if error.Fail() or token == lldb.LLDB_INVALID_IMAGE_TOKEN:
            raise ValueError("Cannot load native library: " + str(error))
        module = target.FindModule(spec)
    if not module.IsValid() or (module.GetUUIDString() or "").replace("-", "").upper() != expected_uuid:
        raise ValueError("Loaded native library differs from the packaged image; restart the game")
    addresses = {name: _unique_code_address(target, module, lldb, name) for name in (abi_symbol, *exports)}
    if abi_version is not None:
        options = lldb.SBExpressionOptions()
        options.SetLanguage(lldb.eLanguageTypeC_plus_plus)
        options.SetStopOthers(True)
        options.SetTryAllThreads(False)
        options.SetTimeoutInMicroSeconds(2_000_000)
        options.SetIgnoreBreakpoints(True)
        options.SetUnwindOnError(True)
        result = (
            process.GetSelectedThread()
            .GetFrameAtIndex(0)
            .EvaluateExpression(f"((unsigned int(*)()){addresses[abi_symbol]})()", options)
        )
        if result.GetError().Fail() or result.GetValueAsUnsigned() != abi_version:
            raise ValueError("Native library ABI is incompatible: " + str(result.GetError()))
    return LoadedNativeImage(path, base, addresses)
