import json
import math
import plistlib
import re
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

ROOT = Path(__file__).resolve().parents[1]
BACKEND = ROOT / 'Backend'
if str(BACKEND) not in sys.path:
    sys.path.insert(0, str(BACKEND))

from core.module_manifest import AppResource, GameModuleManifest, ManifestError, module_backend_directory
from core.protocol import HOST_PROTOCOL_VERSION
from module_inventory import (
    ModuleInventoryError, find_module_manifest,
)
from build_inputs import runtime_source_files, source_tree_entries
from supported_build import validate_supported_build
from swift_module_layout import SWIFT_APP_MODULE, SWIFT_CORE_MODULE

_SWIFT_TYPE_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*$')
_BUNDLE_ID_RE = re.compile(r'^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$')
_MACOS_VERSION_RE = re.compile(r'^[0-9]{1,2}(?:\.[0-9]{1,2}){1,2}$')
_PREREQUISITE_RE = re.compile(r'^[a-z0-9_][a-z0-9_-]*$')
_SUPPORTED_SWIFT_ARCHES = frozenset({'arm64', 'x86_64'})
_ABSENT = object()

_RESERVED_SWIFT_MODULES = frozenset({SWIFT_CORE_MODULE, SWIFT_APP_MODULE})


def validate_swift_module_names(names) -> None:
    seen = set()
    for name in names:
        key = name.casefold()
        if key in seen:
            raise ManifestError(f'Duplicate Swift module name: {name}.')
        seen.add(key)


@dataclass(frozen=True)
class FrontendBuildSpec:
    source_directory: str
    module_type: str
    architectures: tuple
    minimum_macos: str
    swift_module: str


@dataclass(frozen=True)
class AppBuildSpec:
    bundle_identifier: str
    display_name: str
    executable: str


@dataclass(frozen=True)
class BuildRequirements:
    lldb_python: bool
    debugger_entitlement: bool
    entitlements: str
    test_prerequisites: tuple = ()
    process_time_warp: bool = False
    lua_scripts: tuple = ()
    python_runtime_stage: str = ''


@dataclass(frozen=True)
class CommandContractSpec:
    metadata: str
    enum_name: str
    default_timeout_seconds: float


@dataclass(frozen=True)
class NativeLibrary:
    source: str
    filename: str
    architectures: tuple = ()


@dataclass(frozen=True)
class BuildManifest:
    runtime: GameModuleManifest
    frontend: FrontendBuildSpec
    app: AppBuildSpec
    requirements: BuildRequirements
    app_resources: tuple
    native_libraries: tuple
    raw: dict
    module_directory: str
    backend_source_directory: str
    manifest_relative_path: str
    backend_files: tuple[str, ...]
    command_contract: Optional[CommandContractSpec] = None

    @property
    def id(self): return self.runtime.id
    @property
    def display_name(self): return self.runtime.display_name
    @property
    def module_protocol_version(self): return self.runtime.module_protocol_version


def _validate_module_output_paths(manifest: BuildManifest) -> None:
    """Ensure every file in the unified module layout has exactly one owner."""
    backend = Path(manifest.backend_source_directory).relative_to(manifest.module_directory)
    destinations = [
        ('module.json', 'module manifest'),
        *(((backend / relative).as_posix(), 'backend file') for relative in manifest.backend_files),
        *((f'native/{library.filename}', 'native library') for library in manifest.native_libraries),
        *((resource.destination, 'app resource') for resource in manifest.app_resources),
    ]
    owners: dict[str, tuple[str, str]] = {}
    for path, owner in destinations:
        key = unicodedata.normalize('NFC', path).casefold()
        if key in owners:
            previous_path, previous_owner = owners[key]
            raise ManifestError(
                f'{manifest.id}: packaged module path conflict: {path!r} ({owner}) '
                f'and {previous_path!r} ({previous_owner}).'
            )
        owners[key] = (path, owner)
    for key, (path, owner) in owners.items():
        for parent in Path(key).parents:
            previous = owners.get(parent.as_posix())
            if previous is not None:
                previous_path, previous_owner = previous
                raise ManifestError(
                    f'{manifest.id}: packaged module path conflict: {path!r} ({owner}) '
                    f'and {previous_path!r} ({previous_owner}).'
                )

    # A directory may have several file owners, but it must have one exact
    # spelling. On case-insensitive volumes otherwise the first copy wins.
    directories: dict[str, str] = {}
    for path, owner in destinations:
        for part in Path(path).parts:
            if unicodedata.normalize('NFC', part).casefold() in {'__pycache__', '.ds_store'}:
                raise ManifestError(f'{manifest.id}: reserved packaged module path: {path!r} ({owner}).')
        for parent in Path(path).parents:
            if parent == Path('.'):
                continue
            spelling = parent.as_posix()
            key = unicodedata.normalize('NFC', spelling).casefold()
            previous = directories.setdefault(key, spelling)
            if previous != spelling:
                raise ManifestError(
                    f'{manifest.id}: packaged module directory spelling conflict: {previous!r} and {spelling!r}.'
                )


def manifest_path(game_id: str) -> Path:
    return find_module_manifest(game_id, root=ROOT)


def _safe_relative_path(value, field):
    if not isinstance(value, str) or not value.strip():
        raise ManifestError(f'{field} must be a non-empty relative path.')
    path = Path(value)
    if not path.parts or path.is_absolute() or '..' in path.parts or '\\' in value:
        raise ManifestError(f'{field} must stay inside the project root.')
    return value


def _backend_files(backend_dir: Path, entitlements: Optional[Path]) -> tuple[str, ...]:
    """List the files allowed in the runtime backend, excluding build inputs."""
    try:
        entries = runtime_source_files(ROOT, backend_dir)
    except ValueError as error:
        raise ManifestError(str(error)) from error
    files = []
    for entry in entries:
        relative = entry.relative_to(backend_dir)
        if entry == entitlements:
            continue
        if relative == Path('module.json'):
            raise ManifestError('Place module.json beside the backend directory.')
        files.append(relative.as_posix())
    if '__init__.py' not in files:
        raise ManifestError(f'Backend package initializer must be a tracked build input: {backend_dir / "__init__.py"}')
    return tuple(files)


def _default_app_name(display_name, game_id):
    safe = ''.join('-' if ch in '/:' or ord(ch) < 32 else ch for ch in display_name).strip()
    return 'Mac Gaming Trainer - ' + (safe[:80].strip() or game_id)


def app_spec_from_manifest(raw, game_id, game_display_name, executable):
    """Resolve module-owned app identity for builds and artifact verification."""
    app = raw.get('app', {})
    if not isinstance(app, dict):
        raise ManifestError('app must be an object.')
    if 'executable' in app:
        raise ManifestError('app.executable is owned by Info.plist CFBundleExecutable.')
    default_bundle = f"com.gao.macgamingtrainer.{game_id.replace('_', '-')}"
    bundle_identifier = app.get('bundleIdentifier', default_bundle)
    if not isinstance(bundle_identifier, str) or not _BUNDLE_ID_RE.fullmatch(bundle_identifier):
        raise ManifestError('app.bundleIdentifier must be a reverse-DNS identifier.')
    display_name = app.get('displayName', _default_app_name(game_display_name, game_id))
    if (not isinstance(display_name, str) or not display_name.strip()
            or display_name.strip() in ('.', '..')
            or any(character in display_name for character in ('/', ':', '\\'))
            or any(ord(character) < 32 for character in display_name)):
        raise ManifestError('app.displayName must be a safe non-empty app name.')
    return AppBuildSpec(bundle_identifier, display_name.strip(), executable)


def load_product_declaration(required=True):
    """Read the unified product declaration owned by app.json.

    A module-only project (for example the isolated reference fixture) has no
    product declaration; callers that only compare identities pass
    required=False and receive None. A present declaration is always
    validated, so malformed product metadata never weakens an identity check.
    """
    path = ROOT / 'app.json'
    if not path.exists():
        if required:
            raise ManifestError('app.json product declaration is missing.')
        return None
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except json.JSONDecodeError as error:
        raise ManifestError('app.json must contain valid JSON.') from error
    if not isinstance(raw, dict) or raw.get('schemaVersion') != 1:
        raise ManifestError('app.json schemaVersion must be 1.')
    return raw


def product_app_spec(raw, executable):
    """Resolve the product App identity; app.json is its only owner."""
    return app_spec_from_manifest(raw, 'product', 'Product', executable)


def load_manifest(game_id: str) -> BuildManifest:
    path = manifest_path(game_id)
    resolved_root = ROOT.resolve()
    runtime = GameModuleManifest.load(path)
    if path.parent.name != runtime.id:
        raise ManifestError(f'Game module {runtime.id!r} must live at Modules/{runtime.id}/module.json.')
    runtime.validate_adapter_package()
    raw = json.loads(path.read_text(encoding='utf-8'))
    module_dir = path.parent.resolve()
    module_directory = module_dir.relative_to(resolved_root).as_posix()
    manifest_relative_path = path.resolve().relative_to(resolved_root).as_posix()
    try:
        backend_dir = module_backend_directory(path, raw)
        validate_supported_build(path)
    except (ModuleInventoryError, ValueError, OSError) as error:
        raise ManifestError(str(error)) from error
    backend_source_directory = backend_dir.relative_to(resolved_root).as_posix()

    with (ROOT / 'Info.plist').open('rb') as stream:
        root_plist = plistlib.load(stream)
    duplicate_keys = sorted({'CFBundleDisplayName', 'CFBundleName', 'CFBundleIdentifier', 'LSMinimumSystemVersion'} & root_plist.keys())
    if duplicate_keys:
        raise ManifestError(
            'Info.plist declares build-owned keys ' + ', '.join(duplicate_keys)
            + '; remove these keys and edit module app.displayName/app.bundleIdentifier or minimumMacOS in app.json/module frontend instead.'
        )
    executable = root_plist.get('CFBundleExecutable')
    if (not isinstance(executable, str) or not executable or executable in ('.', '..')
            or '/' in executable or ':' in executable or '\\' in executable
            or any(ord(character) < 32 for character in executable)):
        raise ManifestError('Info.plist CFBundleExecutable must be a safe executable filename.')

    frontend = raw.get('frontend')
    if not isinstance(frontend, dict):
        raise ManifestError('frontend must be an object.')
    raw_source_directory = _safe_relative_path(frontend.get('sourceDirectory'), 'frontend.sourceDirectory')
    swift_module = frontend.get('swiftModule')
    if not isinstance(swift_module, str) or not _SWIFT_TYPE_RE.fullmatch(swift_module):
        raise ManifestError('frontend.swiftModule must be a Swift module identifier.')
    frontend_path = (module_dir / raw_source_directory).resolve()
    if not frontend_path.is_dir() or module_dir not in frontend_path.parents:
        raise ManifestError('frontend.sourceDirectory must exist inside the game module.')
    source_directory = frontend_path.relative_to(resolved_root).as_posix()
    module_type = frontend.get('moduleType')
    if not isinstance(module_type, str) or not _SWIFT_TYPE_RE.fullmatch(module_type):
        raise ManifestError('frontend.moduleType must be a Swift type identifier.')
    arches = frontend.get('architectures', [])
    if not isinstance(arches, list) or any(not isinstance(item, str) or item not in _SUPPORTED_SWIFT_ARCHES for item in arches):
        raise ManifestError('frontend.architectures may contain only arm64/x86_64.')
    if len(set(arches)) != len(arches):
        raise ManifestError('frontend.architectures contains duplicates.')
    minimum_macos = frontend.get('minimumMacOS')
    if not isinstance(minimum_macos, str) or not _MACOS_VERSION_RE.fullmatch(minimum_macos):
        raise ManifestError('frontend.minimumMacOS must look like 14.0 or 14.4.1.')
    frontend_spec = FrontendBuildSpec(
        source_directory, module_type, tuple(arches), minimum_macos, swift_module
    )
    if swift_module.casefold() in {name.casefold() for name in _RESERVED_SWIFT_MODULES}:
        raise ManifestError(
            'frontend.swiftModule must be a Swift module name other than '
            + ' or '.join(sorted(_RESERVED_SWIFT_MODULES)) + '.'
        )
    if frontend_spec.swift_module == module_type:
        raise ManifestError('frontend.moduleType must differ from its Swift module name.')

    app_spec = app_spec_from_manifest(raw, runtime.id, runtime.display_name, executable)

    req = raw.get('buildRequirements', {})
    if not isinstance(req, dict):
        raise ManifestError('buildRequirements must be an object.')
    lldb_python = req.get('lldbPython', False)
    debugger_entitlement = req.get('debuggerEntitlement', False)
    process_time_warp = req.get('processTimeWarp', False)
    if (
        type(lldb_python) is not bool
        or type(debugger_entitlement) is not bool
        or type(process_time_warp) is not bool
    ):
        raise ManifestError('build requirement flags must be boolean.')
    entitlements = req.get('entitlements', '')
    if entitlements:
        entitlements = _safe_relative_path(entitlements, 'buildRequirements.entitlements')
    if debugger_entitlement and not entitlements:
        raise ManifestError('debuggerEntitlement requires an entitlements file.')
    raw_prereqs = req.get('testPrerequisites', [])
    if not isinstance(raw_prereqs, list):
        raise ManifestError('buildRequirements.testPrerequisites must be a list of unique names.')
    test_prerequisites = []
    seen_prereqs = set()
    for prereq in raw_prereqs:
        if not isinstance(prereq, str) or not _PREREQUISITE_RE.fullmatch(prereq):
            raise ManifestError(f'buildRequirements.testPrerequisites contains invalid name: {prereq!r}.')
        if prereq in seen_prereqs:
            raise ManifestError('buildRequirements.testPrerequisites must not contain duplicates.')
        seen_prereqs.add(prereq)
        if not (ROOT / 'Tools' / 'ci_prerequisites' / f'{prereq}.sh').is_file():
            raise ManifestError(f'buildRequirements.testPrerequisites references unknown prerequisite: {prereq!r}.')
        test_prerequisites.append(prereq)
    raw_lua_scripts = req.get('luaScripts', [])
    if not isinstance(raw_lua_scripts, list):
        raise ManifestError('buildRequirements.luaScripts must be a list of unique relative Lua script paths.')
    lua_scripts = []
    seen_lua_scripts = set()
    for raw_lua in raw_lua_scripts:
        lua_rel = Path(_safe_relative_path(raw_lua, 'buildRequirements.luaScripts')).as_posix()
        if '\\' in lua_rel or Path(lua_rel).suffix != '.lua':
            raise ManifestError(f'buildRequirements.luaScripts entries must be .lua files: {lua_rel!r}.')
        if lua_rel in seen_lua_scripts:
            raise ManifestError('buildRequirements.luaScripts must not contain duplicates.')
        seen_lua_scripts.add(lua_rel)
        lua_candidate = backend_dir / lua_rel
        cursor = backend_dir
        for part in Path(lua_rel).parts:
            cursor = cursor / part
            if cursor.is_symlink():
                raise ManifestError(f'buildRequirements.luaScripts file must not use symlinks: {lua_rel!r}.')
        lua_path = lua_candidate.resolve()
        if not lua_path.is_file() or backend_dir not in lua_path.parents:
            raise ManifestError(f'buildRequirements.luaScripts file must exist inside the game module: {lua_rel!r}.')
        lua_scripts.append(lua_rel)
    resolved_app_resources = []
    for index, resource in enumerate(runtime.app_resources):
        source_path = (module_dir / resource.source).resolve()
        if not source_path.is_file() or module_dir not in source_path.parents:
            raise ManifestError(f'appResources[{index}].source must exist inside the game module.')
        resolved_app_resources.append(AppResource(source_path.relative_to(resolved_root).as_posix(), resource.destination))

    entitlement_path = None
    if entitlements:
        entitlement_path = (module_dir / entitlements).resolve()
        if not entitlement_path.is_file() or module_dir not in entitlement_path.parents:
            raise ManifestError('entitlements must exist inside the selected game module.')
        entitlements = entitlement_path.relative_to(resolved_root).as_posix()
    python_stage = ''
    if 'pythonRuntimeStage' in req:
        field = 'buildRequirements.pythonRuntimeStage'
        relative = Path(_safe_relative_path(req['pythonRuntimeStage'], field))
        candidate = module_dir / relative
        tools = module_dir / 'tools'
        if candidate.suffix != '.py' or tools not in candidate.parents:
            raise ManifestError(f'{field} must be a Python script under the module tools directory.')
        if candidate.resolve() != candidate or not candidate.is_file():
            raise ManifestError(f'{field} must be a regular file without symlinks.')
        if candidate not in source_tree_entries(resolved_root, tools):
            raise ManifestError(f'{field} must be in the module build inputs.')
        python_stage = candidate.relative_to(resolved_root).as_posix()
    requirements = BuildRequirements(
        lldb_python,
        debugger_entitlement,
        entitlements,
        tuple(test_prerequisites),
        process_time_warp=process_time_warp,
        lua_scripts=tuple(lua_scripts),
        python_runtime_stage=python_stage,
    )

    native_libraries = []
    native_value = raw.get('nativeLibraries', [])
    if not isinstance(native_value, list):
        raise ManifestError('nativeLibraries must be a list.')
    filenames = set()
    for index, item in enumerate(native_value):
        field = f'nativeLibraries[{index}]'
        if not isinstance(item, dict) or not {'source', 'filename'} <= set(item) or set(item) - {'source', 'filename', 'architectures'}:
            raise ManifestError(f'{field} must contain exactly source and filename.')
        source = _safe_relative_path(item['source'], f'{field}.source')
        source_path = (module_dir / source).resolve()
        if source_path.suffix != '.c' or not source_path.is_file() or module_dir not in source_path.parents:
            raise ManifestError(f'{field}.source must be a C source inside the selected module.')
        filename = item['filename']
        if not isinstance(filename, str) or not re.fullmatch(r'lib[A-Za-z0-9_]+\.dylib', filename):
            raise ManifestError(f'{field}.filename must be a library filename.')
        if filename in filenames:
            raise ManifestError(f'nativeLibraries has duplicate filename: {filename}.')
        filenames.add(filename)
        library_arches = item.get('architectures', [])
        if (not isinstance(library_arches, list) or any(arch not in _SUPPORTED_SWIFT_ARCHES for arch in library_arches)
                or len(set(library_arches)) != len(library_arches)):
            raise ManifestError(f'{field}.architectures must contain unique arm64/x86_64 values.')
        native_libraries.append(NativeLibrary(source, filename, tuple(library_arches)))

    command_contract = None
    if 'commandContract' in raw:
        raw_contract = raw['commandContract']
        if not isinstance(raw_contract, dict):
            raise ManifestError('commandContract must be an object.')
        unknown_keys = set(raw_contract) - {'metadata', 'enumName', 'defaultTimeoutSeconds'}
        if unknown_keys:
            raise ManifestError(f'commandContract contains unknown keys: {", ".join(sorted(unknown_keys))}.')
        metadata = raw_contract.get('metadata')
        if not isinstance(metadata, str) or ':' not in metadata:
            raise ManifestError('commandContract.metadata must look like games.<id>.<module>:<callable>.')
        module_name, attr_name = metadata.split(':', 1)
        if (not module_name.startswith(f'games.{runtime.id}.')
                or not all(part.isidentifier() for part in module_name.split('.'))
                or not attr_name.isidentifier()):
            raise ManifestError(f'commandContract.metadata must stay inside games.{runtime.id}.')
        enum_name = raw_contract.get('enumName', f'{frontend_spec.swift_module}Command')
        if not isinstance(enum_name, str) or not _SWIFT_TYPE_RE.fullmatch(enum_name):
            raise ManifestError('commandContract.enumName must be a Swift type identifier.')
        default_timeout = raw_contract.get('defaultTimeoutSeconds', 6.0)
        if (type(default_timeout) not in (int, float)
                or isinstance(default_timeout, bool)
                or not math.isfinite(default_timeout)
                or default_timeout <= 0):
            raise ManifestError('commandContract.defaultTimeoutSeconds must be a finite positive number.')
        command_contract = CommandContractSpec(metadata, enum_name, float(default_timeout))

    backend_files = _backend_files(backend_dir, entitlement_path)
    for lua_rel in lua_scripts:
        if lua_rel not in backend_files:
            raise ManifestError(f'buildRequirements.luaScripts file must be in the backend packaging inventory: {lua_rel!r}.')

    manifest = BuildManifest(
        runtime,
        frontend_spec,
        app_spec,
        requirements,
        tuple(resolved_app_resources),
        tuple(native_libraries),
        raw,
        command_contract=command_contract,
        module_directory=module_directory,
        backend_source_directory=backend_source_directory,
        manifest_relative_path=manifest_relative_path,
        backend_files=backend_files,
    )
    _validate_module_output_paths(manifest)
    return manifest


def normalized_manifest(manifest: BuildManifest) -> dict:
    return {
        **manifest.runtime.public_metadata(),
        'hostProtocolVersion': HOST_PROTOCOL_VERSION,
        **({'supportedBuild': manifest.raw['supportedBuild']} if 'supportedBuild' in manifest.raw else {}),
        **({'commandContract': {
            'metadata': manifest.command_contract.metadata,
            'enumName': manifest.command_contract.enum_name,
            'defaultTimeoutSeconds': manifest.command_contract.default_timeout_seconds,
        }} if manifest.command_contract is not None else {}),
        'moduleDirectory': manifest.module_directory,
        'manifestPath': manifest.manifest_relative_path,
        'backend': {
            'adapter': manifest.runtime.adapter,
            'sourceDirectory': manifest.backend_source_directory,
            'files': list(manifest.backend_files),
        },
        'frontend': {
            'sourceDirectory': manifest.frontend.source_directory,
            'swiftModule': manifest.frontend.swift_module,
            'moduleType': manifest.frontend.module_type,
            'architectures': list(manifest.frontend.architectures),
            'minimumMacOS': manifest.frontend.minimum_macos,
        },
        'app': {
            'bundleIdentifier': manifest.app.bundle_identifier,
            'displayName': manifest.app.display_name,
            'executable': manifest.app.executable,
        },
        'buildRequirements': {
            'lldbPython': manifest.requirements.lldb_python,
            'processTimeWarp': manifest.requirements.process_time_warp,
            'debuggerEntitlement': manifest.requirements.debugger_entitlement,
            'entitlements': manifest.requirements.entitlements,
            **({'luaScripts': list(manifest.requirements.lua_scripts)} if manifest.requirements.lua_scripts else {}),
            **({'pythonRuntimeStage': manifest.requirements.python_runtime_stage}
               if manifest.requirements.python_runtime_stage else {}),
        },
        'appResources': [
            {'source': resource.source, 'destination': resource.destination}
            for resource in manifest.app_resources
        ],
        'nativeLibraries': [
            {'source': library.source, 'filename': library.filename,
             **({'architectures': list(library.architectures)} if library.architectures else {})}
            for library in manifest.native_libraries
        ],
    }


def swift_string(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)
