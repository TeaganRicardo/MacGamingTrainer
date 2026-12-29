"""Passive module.json and JSONL metadata used by the host build and test tools."""

import json
import re
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple, Union

_ID_RE = re.compile(r'^[a-z][a-z0-9_]{0,63}$')
_PRESENTATION_PREFIX_RE = re.compile(r'^[A-Za-z][A-Za-z0-9_]*\.$')
_PACK_VERSION_RE = re.compile(r'(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}')
_RESTORE_POLICIES = frozenset({'hotPreferred', 'stoppedOnly'})
_SUPPORTED_BUILD_RESOURCE_PREFIX = '@supportedBuild/'


# Host protocol covers only the JSONL envelope and request semantics. Each game
# module has its own independent protocol/schema version exposed alongside it.
# Keep this test/maintenance tooling portable: read the literal declaration
# from Core's shared Swift contract without compiling a tool or defining a
# second version. The BuildSupport path is a symlink to the Core source.
_contract_text = (Path(__file__).resolve().parent / "BuildSupport/ModuleManifestContract.swift").read_text(
    encoding="utf-8"
)
(_host_protocol_version,) = re.findall(
    r"(?m)^    static let hostProtocolVersion = ([1-9][0-9]*)$",
    _contract_text,
)
HOST_PROTOCOL_VERSION = int(_host_protocol_version)
(_minimum_host_protocol_version,) = re.findall(
    r"(?m)^    static let minimumHostProtocolVersion = ([1-9][0-9]*|hostProtocolVersion)$",
    _contract_text,
)
MINIMUM_HOST_PROTOCOL_VERSION = (
    HOST_PROTOCOL_VERSION
    if _minimum_host_protocol_version == "hostProtocolVersion"
    else int(_minimum_host_protocol_version)
)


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
    hot_backup: bool
    restore_policy: str
    staged_restore: bool


def _parse_save_management(data):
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

    if 'provider' in raw:
        raise ManifestError('saveManagement.provider is a retired Python adapter field.')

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
        hot_backup=hot_backup,
        restore_policy=restore_policy,
        staged_restore=staged_restore,
    )


@dataclass(frozen=True)
class HostCapabilitiesSpec:
    recovers_lost_outcomes: bool
    quit_reset_settings_paths: Tuple[str, ...]
    presentation_key_prefix: str
    sidebar_icon_resource: Optional[str] = None
    workbench: Optional[str] = None
    resident_resources: Tuple[str, ...] = ()

    def to_dict(self) -> dict:
        result = {
            'recoversLostOutcomes': self.recovers_lost_outcomes,
            'quitResetSettingsPaths': list(self.quit_reset_settings_paths),
            'presentationKeyPrefix': self.presentation_key_prefix,
        }
        if self.sidebar_icon_resource is not None:
            result['sidebarIconResource'] = self.sidebar_icon_resource
        if self.workbench is not None:
            result['workbench'] = self.workbench
        if self.resident_resources:
            result['residentResources'] = list(self.resident_resources)
        return result


def _parse_host_capabilities(data: dict) -> Optional[HostCapabilitiesSpec]:
    if 'hostCapabilities' not in data:
        return None
    raw = data['hostCapabilities']
    if not isinstance(raw, dict):
        raise ManifestError('hostCapabilities must be an object.')
    required = {'recoversLostOutcomes', 'quitResetSettingsPaths', 'presentationKeyPrefix'}
    allowed = required | {'sidebarIconResource', 'workbench', 'residentResources'}
    if not required <= raw.keys() or raw.keys() - allowed:
        raise ManifestError('hostCapabilities has missing or unknown fields.')
    recovers = raw.get('recoversLostOutcomes')
    if type(recovers) is not bool:
        raise ManifestError('hostCapabilities.recoversLostOutcomes must be boolean.')
    raw_paths = raw.get('quitResetSettingsPaths')
    if not isinstance(raw_paths, list):
        raise ManifestError('hostCapabilities.quitResetSettingsPaths must be an array.')
    reset_paths = []
    seen_paths = set()
    for item in raw_paths:
        normalized = _app_resource_relative_path(item, 'hostCapabilities.quitResetSettingsPaths')
        if normalized in seen_paths:
            raise ManifestError('hostCapabilities.quitResetSettingsPaths must not contain duplicates.')
        seen_paths.add(normalized)
        reset_paths.append(normalized)
    prefix = raw.get('presentationKeyPrefix')
    if (
        not isinstance(prefix, str)
        or not _PRESENTATION_PREFIX_RE.fullmatch(prefix)
        or prefix.startswith('host.')
        or 'host.'.startswith(prefix)
    ):
        raise ManifestError(
            'hostCapabilities.presentationKeyPrefix must be a dot-terminated identifier not overlapping host.'
        )
    sidebar_icon: Optional[str] = None
    if 'sidebarIconResource' in raw:
        sidebar_icon = _app_resource_relative_path(raw['sidebarIconResource'], 'hostCapabilities.sidebarIconResource')
    workbench: Optional[str] = None
    if 'workbench' in raw:
        workbench = _app_resource_relative_path(raw['workbench'], 'hostCapabilities.workbench')
    resident = raw.get('residentResources', [])
    if not isinstance(resident, list):
        raise ManifestError('hostCapabilities.residentResources must be an array.')
    return HostCapabilitiesSpec(
        recovers_lost_outcomes=recovers,
        quit_reset_settings_paths=tuple(reset_paths),
        presentation_key_prefix=prefix,
        sidebar_icon_resource=sidebar_icon,
        workbench=workbench,
        resident_resources=tuple(
            _app_resource_relative_path(item, 'hostCapabilities.residentResources') for item in resident
        ),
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
    pack_version: str
    module_protocol_version: int
    process_name: str
    bundle_identifier: str
    source_path: Path
    save_management: Optional[SaveManagementSpec] = None
    executable_path_suffix: str = ''
    steam_app_id: Optional[str] = None
    app_resources: Tuple[AppResource, ...] = ()
    host_capabilities: Optional[HostCapabilitiesSpec] = None
    layout: str = 'source'

    @classmethod
    def load(cls, path: Union[str, Path], *, layout: str = 'source') -> 'GameModuleManifest':
        source = Path(path)
        return cls.from_declaration(source, read_module_manifest(source), layout=layout)

    @classmethod
    def from_declaration(cls, source: Path, data: dict, *, layout: str) -> 'GameModuleManifest':
        if layout not in ('source', 'packaged'):
            raise ManifestError(f'Unknown module layout: {layout!r}')
        if 'backend' in data:
            raise ManifestError('backend is retired; declare module files in appResources.')

        game_id = data.get('id')
        if not isinstance(game_id, str) or not _ID_RE.fullmatch(game_id):
            raise ManifestError('id must be a lowercase safe identifier.')
        display_name = data.get('displayName')
        if not isinstance(display_name, str) or not display_name.strip() or len(display_name) > 120:
            raise ManifestError('displayName must be a non-empty string.')
        pack_version = data.get('packVersion')
        if not isinstance(pack_version, str) or not _PACK_VERSION_RE.fullmatch(pack_version):
            raise ManifestError('packVersion must be MAJOR.MINOR.PATCH.')
        protocol_version = data.get('protocolVersion')
        if type(protocol_version) is not int or not 1 <= protocol_version <= 1_000_000:
            raise ManifestError('protocolVersion must be a positive integer.')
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
            pack_version=pack_version,
            module_protocol_version=protocol_version,
            process_name=process_name.strip(),
            bundle_identifier=bundle_identifier.strip(),
            source_path=source,
            save_management=_parse_save_management(data),
            executable_path_suffix=executable_suffix.strip(),
            steam_app_id=steam_app_id,
            app_resources=_parse_app_resources(data),
            host_capabilities=_parse_host_capabilities(data),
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
