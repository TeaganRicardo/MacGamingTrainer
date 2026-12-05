import json
from pathlib import Path
from typing import Optional

from core import __file__ as CORE_PACKAGE_FILE
from core.module_manifest import GameModuleManifest
from core.steam_install import (
    acf_install_dir as _acf_install_dir,
    is_complete_app_bundle as _core_is_complete_app_bundle,
    parse_vdf as parse_vdf,
    resolve_steam_bundle_install,
    steam_library_entries as _core_steam_library_entries,
    steam_manifest_for_bundle as _core_steam_manifest_for_bundle,
    steamapps_candidates as _steamapps_candidates,
)

BACKEND_ROOT = Path(CORE_PACKAGE_FILE).resolve().parents[1]
MODULE_DIR = Path(__file__).resolve().parent
MODULE_MANIFEST_PATH = MODULE_DIR / 'module.json'
if not MODULE_MANIFEST_PATH.is_file():
    MODULE_MANIFEST_PATH = MODULE_DIR.parent / 'module.json'
MODULE_MANIFEST = GameModuleManifest.load(MODULE_MANIFEST_PATH)

# Resident Lua source is trusted Trainer-owned code and is substantially larger
# than a normal dispatch. Keep its input budget bounded, but separate it from
# the response buffer budget so runtime growth does not silently consume output
# headroom or fail before luaL_loadbufferx sees a valid bootstrap.
LUA_TRANSPORT_SOURCE_LIMIT_BYTES = 1_048_576
LUA_TRANSPORT_RESULT_LIMIT_BYTES = 262_144

# Game-owned safety budget for one LLDB sidecar request/reply. Host command
# deadlines are separate and may be shorter or longer; Core owns only the
# generic timeout mechanism, not this debugger/runtime policy.
LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS = 30.0

HOME = Path.home()
_INITIAL_HOME = HOME
STEAMAPPS = HOME / 'Library/Application Support/Steam/steamapps'
_RAW_MODULE = json.loads(MODULE_MANIFEST_PATH.read_text(encoding='utf-8'))
MODULE_NATIVE_DIR = MODULE_DIR / 'native'
if not MODULE_NATIVE_DIR.is_dir():
    MODULE_NATIVE_DIR = MODULE_MANIFEST_PATH.parent / 'native'
STEAM_APP_ID = MODULE_MANIFEST.steam_app_id
SUPPORTED_BUILD = _RAW_MODULE['supportedBuild']
if STEAM_APP_ID is None:
    raise RuntimeError('Hades II module manifest is missing a valid steamAppId.')
# Target identity is owned by module.json; the install, save and Steam
# locations below are this module's macOS fallback projection of it.
DISPLAY_NAME = MODULE_MANIFEST.display_name
PROCESS_NAME = MODULE_MANIFEST.process_name
BUNDLE_IDENTIFIER = MODULE_MANIFEST.bundle_identifier
GAME_APP_DIRNAME = 'Hades II'
GAME_APP_NAME = 'Hades II.app'
GAME_APP = STEAMAPPS / 'common' / GAME_APP_DIRNAME / GAME_APP_NAME
GAME_EXECUTABLE_NAME = 'Hades II'
GAME_EXECUTABLE = GAME_APP / 'Contents' / 'MacOS' / GAME_EXECUTABLE_NAME
GAME_SAVES = HOME / 'Library/Application Support/Supergiant Games/Hades II'
GAME_ARCHITECTURE = SUPPORTED_BUILD['architecture']
STEAM_MANIFEST = STEAMAPPS / f'appmanifest_{STEAM_APP_ID}.acf'


def _effective_home(home: Optional[Path] = None) -> Path:
    if home is not None:
        return Path(home)
    if HOME != _INITIAL_HOME:
        return HOME
    return Path.home()


def _steam_library_entries(home: Path) -> list[tuple[Path, set[str]]]:
    return _core_steam_library_entries(home, STEAM_APP_ID)


def steam_manifest_for_bundle(
    bundle_path: Path,
    steam_app_id: Optional[str] = None,
    *,
    home: Optional[Path] = None,
) -> Path:
    """Resolve the Steam appmanifest matching `bundle_path`, falling back cleanly."""
    app_id = STEAM_APP_ID if steam_app_id is None else steam_app_id
    return _core_steam_manifest_for_bundle(
        bundle_path,
        steam_app_id=app_id,
        home=_effective_home(home),
        default_app_dirname=GAME_APP_DIRNAME,
        app_name=GAME_APP_NAME,
    )


def _is_complete_game_bundle(candidate: Path) -> bool:
    """Return true only when a Steam candidate has the declared executable identity."""
    return _core_is_complete_app_bundle(
        candidate,
        executable_name=GAME_EXECUTABLE_NAME,
        bundle_identifier=BUNDLE_IDENTIFIER,
    )


def resolve_game_install(
    located_bundle: Optional[Path] = None,
    *,
    home: Optional[Path] = None,
) -> tuple[Path, Path, Path]:
    """Return `(game_app, game_executable, steam_manifest)` from live bundle or Steam libraries."""
    return resolve_steam_bundle_install(
        steam_app_id=STEAM_APP_ID,
        app_dirname=GAME_APP_DIRNAME,
        app_name=GAME_APP_NAME,
        executable_name=GAME_EXECUTABLE_NAME,
        bundle_identifier=BUNDLE_IDENTIFIER,
        located_bundle=located_bundle,
        home=_effective_home(home),
    )


def supported_reference_path(name: str, module_file: Path = Path(__file__)) -> Path:
    """Locate a supported-build reference file declared as a packaged app resource.

    Only `@supportedBuild/<name>` appResources reach the packaged app, at their
    declared destination; development execution reads the module-declared
    reference directory. An undeclared file is never read in either mode.
    """
    destinations = [item.get('destination') for item in _RAW_MODULE.get('appResources', ())
                    if isinstance(item, dict) and item.get('source') == '@supportedBuild/' + name]
    if len(destinations) != 1 or not isinstance(destinations[0], str):
        raise LookupError(f'Hades II reference file {name!r} is not a declared supportedBuild app resource.')
    module_dir = Path(module_file).resolve().parent
    backend_source = _RAW_MODULE.get('backend', {}).get('sourceDirectory')
    if (backend_source and module_dir.name == backend_source
            and module_dir.parent.name == MODULE_MANIFEST.id
            and module_dir.parent.parent.name == 'Modules'):
        module_dir = module_dir.parent
    return MODULE_MANIFEST.module_resource_path(destinations[0], module_dir=module_dir)
