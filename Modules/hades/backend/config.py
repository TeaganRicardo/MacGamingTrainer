"""Read-only install, Steam manifest, and Mach-O identity discovery for Hades."""

import json
import os
from pathlib import Path
import platform
import sys
from typing import Any, Optional

from core.macho import CPU_TYPE_X86_64 as _CPU_TYPE_X86_64, macho_uuid_or_none
from core.module_manifest import GameModuleManifest
from core.steam_install import (
    is_complete_app_bundle as _core_is_complete_app_bundle,
    parse_vdf as parse_vdf,
    read_acf as _read_acf,
    resolve_steam_bundle_install,
    steam_library_entries as _core_steam_library_entries,
    steam_manifest_for_bundle as _core_steam_manifest_for_bundle,
    steamapps_candidates as _steamapps_candidates,
)
from core.target_probe import bounded_run
from .mailbox import DEFAULT_TRANSPORT_MODE
from .operation_budgets import LLDB_MODULE_PATH_TIMEOUT_SECONDS

MODULE_DIR = Path(__file__).resolve().parent
MODULE_MANIFEST_PATH = MODULE_DIR / 'module.json'
if not MODULE_MANIFEST_PATH.is_file():
    MODULE_MANIFEST_PATH = MODULE_DIR.parent / 'module.json'
MODULE_MANIFEST = GameModuleManifest.load(MODULE_MANIFEST_PATH)
_RAW_MODULE = json.loads(MODULE_MANIFEST_PATH.read_text(encoding='utf-8'))

STEAM_APP_ID = MODULE_MANIFEST.steam_app_id
SUPPORTED_BUILD = dict(_RAW_MODULE['supportedBuild'])
DISPLAY_NAME = MODULE_MANIFEST.display_name
PROCESS_NAME = MODULE_MANIFEST.process_name
BUNDLE_IDENTIFIER = MODULE_MANIFEST.bundle_identifier
EXECUTABLE_SUFFIX = MODULE_MANIFEST.executable_path_suffix or 'Hades/Game.macOS.app/Contents/MacOS/Game.macOS'
GAME_APP_DIRNAME = 'Hades'
GAME_APP_NAME = 'Game.macOS.app'
GAME_EXECUTABLE_NAME = PROCESS_NAME
GAME_ARCHITECTURE = str(SUPPORTED_BUILD.get('architecture', 'x86_64'))

HOME = Path.home()
_INITIAL_HOME = HOME


def _effective_home(home: Optional[Path] = None) -> Path:
    if home is not None:
        return Path(home)
    if HOME != _INITIAL_HOME:
        return HOME
    return Path.home()


def saves_dir(home: Optional[Path] = None) -> Path:
    """Resolve the primary save directory declared in module.json."""
    roots = (_RAW_MODULE.get('saveManagement') or {}).get('roots') or ()
    raw = roots[0].get('path') if roots and isinstance(roots[0], dict) else None
    if isinstance(raw, str) and raw.startswith('~/'):
        return _effective_home(home) / raw[2:]
    if isinstance(raw, str) and raw:
        return Path(raw)
    return _effective_home(home) / 'Library/Application Support/Supergiant Games/Hades'


def _steam_library_entries(home: Path) -> list[tuple[Path, set[str]]]:
    return _core_steam_library_entries(home, STEAM_APP_ID)


def _is_complete_game_bundle(candidate: Path) -> bool:
    return _core_is_complete_app_bundle(candidate, executable_name=GAME_EXECUTABLE_NAME)


def _steam_manifest_for_bundle(bundle: Path, *, home: Path) -> Path:
    return _core_steam_manifest_for_bundle(bundle, steam_app_id=STEAM_APP_ID, home=home)


def resolve_game_install(
    located_executable: Optional[Path] = None,
    *,
    home: Optional[Path] = None,
) -> tuple[Path, Path, Path]:
    """Return `(game_app, game_executable, steam_manifest)` from live executable or Steam."""
    return resolve_steam_bundle_install(
        steam_app_id=STEAM_APP_ID,
        app_dirname=GAME_APP_DIRNAME,
        app_name=GAME_APP_NAME,
        executable_name=GAME_EXECUTABLE_NAME,
        located_executable=located_executable,
        home=_effective_home(home),
    )


def executable_uuid(path: Path, *, target_cputype: int = _CPU_TYPE_X86_64) -> Optional[str]:
    """Return formatted `LC_UUID` for the target architecture slice, or None if unreadable."""
    return macho_uuid_or_none(path, target_cputype=target_cputype, dashed=True)


def read_build_version(game_app: Path) -> str:
    buildinfo = game_app / 'Contents' / 'Resources' / 'Content' / 'buildinfo.txt'
    try:
        for line in buildinfo.read_text(encoding='utf-8', errors='replace').splitlines():
            stripped = line.strip()
            if stripped:
                return stripped
    except OSError:
        pass
    return ''


def inspect_install(
    located_executable: Optional[Path] = None,
    *,
    home: Optional[Path] = None,
) -> dict[str, Any]:
    """Inspect Hades bundle installation and supportedBuild compatibility without attaching."""
    game_app, executable, manifest_path = resolve_game_install(located_executable, home=home)
    installed = game_app.is_dir() and executable.is_file()
    version = read_build_version(game_app) if installed else ''
    acf = _read_acf(manifest_path)
    steam_build = str(acf.get('buildid') or '') if isinstance(acf, dict) else ''
    image_uuid = executable_uuid(executable) if installed else None

    expected_version = str(SUPPORTED_BUILD.get('contentBuildInfo', ''))
    expected_uuid = str(SUPPORTED_BUILD.get('uuid', '')).upper()
    expected_steam_build = str(SUPPORTED_BUILD.get('steamBuildID', ''))

    warnings: list[str] = []
    release_metadata_warnings: list[str] = []
    if not installed:
        warnings.append('not_installed')
    else:
        if expected_version and version != expected_version:
            release_metadata_warnings.append(f'contentBuildInfo {version or "?"} != {expected_version}')
        if expected_uuid and image_uuid != expected_uuid:
            warnings.append(f'uuid {image_uuid or "?"} != {expected_uuid}')
        if steam_build and expected_steam_build and steam_build != expected_steam_build:
            release_metadata_warnings.append(f'steamBuildID {steam_build} != {expected_steam_build}')

    compatible = (
        installed
        and (not expected_uuid or image_uuid == expected_uuid)
    )
    return {
        'gameApp': game_app,
        'executable': executable,
        'manifestPath': manifest_path,
        'installed': installed,
        'version': version,
        'steamBuild': steam_build,
        'uuid': image_uuid,
        'compatible': compatible,
        'warnings': warnings,
        'releaseMetadataWarnings': release_metadata_warnings,
    }


def installed_version(located_executable: Optional[Path] = None, *, home: Optional[Path] = None) -> str:
    return inspect_install(located_executable, home=home)['version']


def is_installed(home: Optional[Path] = None) -> bool:
    return bool(inspect_install(home=home)['installed'])


def is_compatible_executable(executable: Path) -> bool:
    return bool(inspect_install(executable)['compatible'])


def probe_lldb() -> tuple[bool, str]:
    try:
        result = bounded_run(['/usr/bin/xcrun', '--find', 'lldb'], LLDB_MODULE_PATH_TIMEOUT_SECONDS, text=True)
        return result.returncode == 0, (result.stdout.strip() or result.stderr.strip())
    except Exception as error:
        return False, str(error)


def probe_lldb_python() -> tuple[bool, str]:
    probe = (
        'import subprocess,sys; p=subprocess.check_output(["/usr/bin/xcrun","lldb","-P"], text=True).strip(); '
        'sys.path.insert(0,p); import lldb; print(lldb.SBDebugger)'
    )
    try:
        result = bounded_run(['/usr/bin/xcrun', 'python3', '-c', probe], LLDB_MODULE_PATH_TIMEOUT_SECONDS, text=True)
        return result.returncode == 0, (result.stdout.strip() or result.stderr.strip())
    except Exception as error:
        return False, str(error)


def probe_rosetta() -> tuple[bool, str]:
    machine = platform.machine().lower()
    if machine == 'x86_64':
        return True, 'x86_64'
    if sys.platform != 'darwin':
        return False, platform.platform()
    rosetta_runtime = Path('/Library/Apple/usr/libexec/oah/libRosettaRuntime')
    if rosetta_runtime.exists():
        return True, str(rosetta_runtime)
    return bool(os.path.exists('/Library/Apple/usr/share/rosetta/rosetta')), 'Rosetta 2'


def probe_native_mailbox() -> tuple[bool, str, str]:
    """Return `(ok, mode, detail)` for the native x86_64/arm64 command mailbox library."""
    from . import native_mailbox

    mode = os.environ.get('MGT_HADES_TRANSPORT', DEFAULT_TRANSPORT_MODE)
    dylib = native_mailbox.command_mailbox_library_path()
    if not dylib.is_file():
        return False, mode, str(dylib)
    try:
        uuid_hex = native_mailbox.slice_uuid(dylib, target_cputype=native_mailbox.CPU_TYPE_X86_64)
        return True, mode, f'{mode} · {uuid_hex}'
    except ValueError as error:
        return False, mode, str(error)
