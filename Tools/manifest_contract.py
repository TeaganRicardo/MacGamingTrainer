"""Passive module.json and JSONL metadata shared by build tools and the Python fallback."""

import json
import plistlib
import re
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple, Union

_ID_RE = re.compile(r'^[a-z][a-z0-9_]{0,63}$')
_PY_TARGET_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_.]*:[A-Za-z_][A-Za-z0-9_]*$')
_RESTORE_POLICIES = frozenset({'hotPreferred', 'stoppedOnly'})
_SUPPORTED_BUILD_RESOURCE_PREFIX = '@supportedBuild/'


# Host protocol covers only the JSONL envelope and request semantics. Each game
# module has its own independent protocol/schema version exposed alongside it.
HOST_PROTOCOL_VERSION = 6


def product_version(*info_plists: Path) -> str:
    """Read the app-level SemVer without introducing a second version source.

    Source-tree execution finds the repository Info.plist. A packaged backend
    finds Contents/Info.plist. Detached test fixtures may have neither; in that
    case 0.0.0 is an explicit non-release sentinel, not a product version.
    """
    for candidate in info_plists:
        if not candidate.is_file():
            continue
        try:
            with candidate.open('rb') as stream:
                value = plistlib.load(stream).get('CFBundleShortVersionString')
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue
        if isinstance(value, str):
            parts = value.split('.')
            if len(parts) == 3 and all(part.isdigit() for part in parts):
                return value
    return '0.0.0'


class ManifestError(ValueError):
    pass


def read_module_manifest(source: Path) -> dict:
    try:
        data = json.loads(source.read_text(encoding='utf-8'))
    except (OSError, ValueError) as error:
        raise ManifestError(f'Cannot read game module manifest: {source}') from error
    if not isinstance(data, dict):
        raise ManifestError('Game module manifest must be a JSON object.')
    return data


def module_manifest_path(package_name: str) -> Path:
    """Return the manifest selected by the resolver for a loaded game package."""
    namespace, _, remainder = package_name.partition('.')
    game_id = remainder.partition('.')[0]
    if namespace != 'games' or not _ID_RE.fullmatch(game_id):
        raise ImportError(f'Not a game package: {package_name!r}')
    package = sys.modules.get(f'{namespace}.{game_id}')
    spec = getattr(package, '__spec__', None)
    manifest = getattr(spec, 'loader_state', None)
    if not isinstance(manifest, Path):
        raise ImportError(f'No resolved module manifest for {package_name!r}')
    return manifest


def _module_backend_source(manifest: Path, raw: dict) -> Path:
    """Resolve the declared data directory without following symlinks."""
    module_dir = manifest.parent.resolve()
    backend = raw.get('backend')
    source = backend.get('sourceDirectory', 'backend') if isinstance(backend, dict) else None
    if not isinstance(source, str) or not source.strip() or '\\' in source:
        raise ManifestError('backend.sourceDirectory must be relative to the module.')
    relative = Path(source)
    if not relative.parts or relative.is_absolute() or '..' in relative.parts:
        raise ManifestError('backend.sourceDirectory must be relative to the module.')
    directory = module_dir
    for part in relative.parts:
        # A case-insensitive filesystem may accept a spelling that would stage
        # differently on Linux. The manifest must name the actual directory.
        if not directory.is_dir() or part not in {entry.name for entry in directory.iterdir()}:
            raise ManifestError('backend.sourceDirectory must use the actual directory spelling.')
        directory /= part
        if directory.is_symlink():
            raise ManifestError('backend.sourceDirectory must not use symlinks.')
    if not directory.is_dir():
        raise ManifestError('backend.sourceDirectory must name a directory inside the module.')
    return directory


def module_backend_directory(manifest: Path, raw: dict) -> Path:
    """Resolve an actual Python adapter package for the legacy importer."""
    directory = _module_backend_source(manifest, raw)
    initializer = directory / '__init__.py'
    if not initializer.is_file() or initializer.is_symlink():
        raise ManifestError('backend.sourceDirectory must be a Python package inside the module.')
    return directory


def module_build_data_directory(manifest: Path, raw: dict) -> Path:
    """Swift build inputs are data; other selections still stage Python packages."""
    requirements = raw.get('buildRequirements')
    if isinstance(requirements, dict) and requirements.get('swiftWorker') is True:
        return _module_backend_source(manifest, raw) if 'backend' in raw else manifest.parent.resolve()
    return module_backend_directory(manifest, raw)


@dataclass(frozen=True)
class AppResource:
    source: str
    destination: str


def _app_resource_relative_path(value: object, field: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ManifestError(f'{field} must be a non-empty relative path.')
    path = Path(value)
    if path.is_absolute() or not path.parts or '..' in path.parts or '\\' in value:
        raise ManifestError(f'{field} must stay inside the project root.')
    return path.as_posix()


def resolved_resource_source(value: str, build: Optional[dict]) -> str:
    if not isinstance(value, str):
        raise ManifestError('appResources source must be a string')
    if not value.startswith(_SUPPORTED_BUILD_RESOURCE_PREFIX):
        return value
    if not isinstance(build, dict):
        raise ManifestError('appResources references supportedBuild without a declaration')
    reference = _app_resource_relative_path(build.get('referenceDirectory'), 'supportedBuild.referenceDirectory')
    relative = _app_resource_relative_path(
        value[len(_SUPPORTED_BUILD_RESOURCE_PREFIX) :], 'appResources supportedBuild reference'
    )
    return f'{reference}/{relative}'


def _parse_app_resources(data: dict) -> Tuple[AppResource, ...]:
    resources = data.get('appResources', [])
    if not isinstance(resources, list):
        raise ManifestError('appResources must be a list.')
    parsed = []
    destinations: set[str] = set()
    for index, item in enumerate(resources):
        field = f'appResources[{index}]'
        if not isinstance(item, dict) or set(item) != {'source', 'destination'}:
            raise ManifestError(f'{field} must contain exactly source and destination.')
        source = _app_resource_relative_path(
            resolved_resource_source(item['source'], data.get('supportedBuild')), f'{field}.source'
        )
        destination = _app_resource_relative_path(item['destination'], f'{field}.destination')
        key = unicodedata.normalize('NFC', destination).casefold()
        if key in destinations:
            raise ManifestError(f'appResources has duplicate destination: {destination}.')
        if any(key.startswith(other + '/') or other.startswith(key + '/') for other in destinations):
            raise ManifestError(f'appResources has overlapping file/directory destinations: {destination}.')
        destinations.add(key)
        parsed.append(AppResource(source, destination))
    return tuple(parsed)


@dataclass(frozen=True)
class SaveRootSpec:
    id: str
    path: str
    include: Tuple[str, ...]


@dataclass(frozen=True)
class SaveManagementSpec:
    roots: Tuple[SaveRootSpec, ...]
    provider: Optional[str]
    hot_backup: bool
    restore_policy: str
    staged_restore: bool


def _parse_save_management(data, game_id):
    raw = data.get('saveManagement')
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise ManifestError('saveManagement must be an object.')

    roots = raw.get('roots')
    if not isinstance(roots, list) or not roots:
        raise ManifestError('saveManagement.roots must be a non-empty array.')
    parsed_roots = []
    seen_root_ids = set()
    for root in roots:
        if not isinstance(root, dict):
            raise ManifestError('saveManagement.roots entries must be objects.')
        root_id = root.get('id')
        if not isinstance(root_id, str) or not _ID_RE.fullmatch(root_id):
            raise ManifestError('saveManagement root id must be a lowercase safe identifier.')
        if root_id in seen_root_ids:
            raise ManifestError('saveManagement root ids must be unique.')
        seen_root_ids.add(root_id)

        root_path = root.get('path')
        if not isinstance(root_path, str) or not root_path.strip():
            raise ManifestError('saveManagement root path must be non-empty.')
        root_path = root_path.strip()
        expanded = Path(root_path).expanduser()
        if not (root_path.startswith('~/') or expanded.is_absolute()):
            raise ManifestError('saveManagement root path must be absolute or ~-relative.')

        includes = root.get('include')
        if not isinstance(includes, list) or not includes:
            raise ManifestError('saveManagement root include must be a non-empty array.')
        parsed_includes = []
        for pattern in includes:
            if not isinstance(pattern, str) or not pattern.strip():
                raise ManifestError('saveManagement include patterns must be non-empty strings.')
            pattern = pattern.strip()
            path = Path(pattern)
            if path.is_absolute() or '..' in path.parts or '\\' in pattern:
                raise ManifestError('saveManagement include patterns must stay inside their root.')
            parsed_includes.append(pattern)
        parsed_roots.append(SaveRootSpec(root_id, root_path, tuple(parsed_includes)))

    provider = raw.get('provider')
    if provider is not None:
        if not isinstance(provider, str) or not _PY_TARGET_RE.fullmatch(provider):
            raise ManifestError('saveManagement.provider must be module.path:ClassName or null.')
        if not provider.startswith('games.{}.'.format(game_id)):
            raise ManifestError('saveManagement.provider must stay inside the game package.')

    hot_backup = raw.get('hotBackup', True)
    staged_restore = raw.get('stagedRestore', False)
    restore_policy = raw.get('restorePolicy', 'hotPreferred')
    if type(hot_backup) is not bool:
        raise ManifestError('saveManagement.hotBackup must be boolean.')
    if type(staged_restore) is not bool:
        raise ManifestError('saveManagement.stagedRestore must be boolean.')
    if restore_policy not in _RESTORE_POLICIES:
        raise ManifestError('saveManagement.restorePolicy must be hotPreferred or stoppedOnly.')

    return SaveManagementSpec(
        roots=tuple(parsed_roots),
        provider=provider,
        hot_backup=hot_backup,
        restore_policy=restore_policy,
        staged_restore=staged_restore,
    )


@dataclass(frozen=True)
class GameModuleManifest:
    """Runtime-only view of module.json.

    Backend core intentionally knows nothing about Swift source layout, app
    bundle metadata, architectures, entitlements, or presentation. Those fields
    are build-tool concerns and are validated under Tools/.
    """

    id: str
    display_name: str
    module_protocol_version: int
    adapter: str
    process_name: str
    bundle_identifier: str
    source_path: Path
    save_management: Optional[SaveManagementSpec] = None
    executable_path_suffix: str = ''
    steam_app_id: Optional[str] = None
    app_resources: Tuple[AppResource, ...] = ()
    layout: str = 'source'

    _read_declaration = staticmethod(read_module_manifest)

    @classmethod
    def load(cls, path: Union[str, Path], *, layout: str = 'source') -> 'GameModuleManifest':
        if layout not in ('source', 'packaged'):
            raise ManifestError(f'Unknown module layout: {layout!r}')
        source = Path(path)
        data = cls._read_declaration(source)

        game_id = data.get('id')
        if not isinstance(game_id, str) or not _ID_RE.fullmatch(game_id):
            raise ManifestError('id must be a lowercase Python-package-safe identifier.')
        display_name = data.get('displayName')
        if not isinstance(display_name, str) or not display_name.strip() or len(display_name) > 120:
            raise ManifestError('displayName must be a non-empty string.')
        protocol_version = data.get('protocolVersion')
        if type(protocol_version) is not int or not 1 <= protocol_version <= 1_000_000:
            raise ManifestError('protocolVersion must be a positive integer.')
        backend = data.get('backend')
        adapter = backend.get('adapter') if isinstance(backend, dict) else None
        requirements = data.get('buildRequirements')
        swift_only = isinstance(requirements, dict) and requirements.get('swiftWorker') is True
        if swift_only and 'backend' not in data:
            adapter = ''
        elif not isinstance(adapter, str) or not _PY_TARGET_RE.fullmatch(adapter):
            raise ManifestError('backend.adapter must be module.path:ClassName.')

        target_application = data.get('targetApplication')
        if not isinstance(target_application, dict):
            raise ManifestError('targetApplication must be an object.')
        process_name = target_application.get('processName')
        if not isinstance(process_name, str) or not process_name.strip() or len(process_name) > 120:
            raise ManifestError('targetApplication.processName must be a non-empty string.')
        bundle_identifier = target_application.get('bundleIdentifier', '')
        if not isinstance(bundle_identifier, str) or len(bundle_identifier) > 255:
            raise ManifestError('targetApplication.bundleIdentifier must be a string of at most 255 characters.')
        executable_suffix = target_application.get('executablePathSuffix', '')
        if (
            not isinstance(executable_suffix, str)
            or '\\' in executable_suffix
            or executable_suffix.startswith('/')
            or '..' in Path(executable_suffix).parts
        ):
            raise ManifestError('targetApplication.executablePathSuffix must be a contained relative path.')
        if not bundle_identifier.strip() and not executable_suffix.strip():
            raise ManifestError('targetApplication requires bundleIdentifier or executablePathSuffix.')

        steam_app_id = data.get('steamAppId')
        if 'steamAppId' in data and (
            not isinstance(steam_app_id, str) or not re.fullmatch(r'[1-9][0-9]*', steam_app_id)
        ):
            raise ManifestError('steamAppId must be a string containing a positive decimal Steam app ID.')

        return cls(
            id=game_id,
            display_name=display_name.strip(),
            module_protocol_version=protocol_version,
            adapter=adapter,
            process_name=process_name.strip(),
            bundle_identifier=bundle_identifier.strip(),
            source_path=source,
            save_management=_parse_save_management(data, game_id),
            executable_path_suffix=executable_suffix.strip(),
            steam_app_id=steam_app_id,
            app_resources=_parse_app_resources(data),
            layout=layout,
        )

    def module_resource_path(self, destination: str) -> Path:
        """Resolve a declared resource by its destination, in a checkout or the App.

        The App copies each resource to its destination in the module folder, where
        the Host reads it. A checkout uses the declared source. File presence must
        not decide which location is authoritative.
        """
        destination = _app_resource_relative_path(destination, 'Module resource destination')
        resource = next((resource for resource in self.app_resources if destination == resource.destination), None)
        if resource is None:
            raise LookupError(f'{self.id}: undeclared appResources destination {destination!r}.')

        module_dir = self.source_path.parent.resolve()
        relative = resource.destination if self.layout == 'packaged' else resource.source
        target = (module_dir / relative).resolve()
        if module_dir not in target.parents:
            raise ManifestError(f'{self.id}: resource escapes its directory: {destination!r}.')
        return target

    @property
    def steam_launch_url(self) -> Optional[str]:
        if self.steam_app_id is None:
            return None
        return f'steam://run/{self.steam_app_id}'

    def public_metadata(self) -> dict:
        metadata = {
            'id': self.id,
            'displayName': self.display_name,
            'protocolVersion': self.module_protocol_version,
            'targetApplication': {
                'processName': self.process_name,
                'bundleIdentifier': self.bundle_identifier,
            },
        }
        if self.executable_path_suffix:
            metadata['targetApplication']['executablePathSuffix'] = self.executable_path_suffix
        if self.save_management is not None:
            metadata['saveManagement'] = {
                'supported': True,
                'hotBackup': self.save_management.hot_backup,
                'restorePolicy': self.save_management.restore_policy,
                'stagedRestore': self.save_management.staged_restore,
            }
        return metadata

    def validate_adapter_package(self) -> None:
        required_adapter_prefix = f'games.{self.id}.'
        if self.adapter and not self.adapter.startswith(required_adapter_prefix):
            raise ManifestError(f'backend.adapter must stay inside the game package ({required_adapter_prefix}...).')
