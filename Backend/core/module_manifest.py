"""Compatibility imports and runtime layout for Python adapters."""

from dataclasses import dataclass, replace
import json
import re
import sys
from pathlib import Path
from typing import Optional, Tuple

from core.module_location import current_module_location

# In source the neutral contract belongs to Tools. A Python App stages that
# same file alongside core, already on the fallback server's import path.
_backend = Path(__file__).resolve().parents[1]
_layout_marker = _backend / 'MODULE_LAYOUT'
_source_checkout = not (_layout_marker.exists() or _layout_marker.is_symlink())
if _source_checkout:
    sys.path.insert(0, str(_backend.parent / 'Tools'))
try:
    from manifest_contract import (
        HOST_PROTOCOL_VERSION as HOST_PROTOCOL_VERSION,
        AppResource as AppResource,
        GameModuleManifest as _GameModuleManifest,
        ManifestError as ManifestError,
        SaveRootSpec as SaveRootSpec,
        product_version as product_version,
        read_module_manifest as _read_module_manifest,
        resolved_resource_source as resolved_resource_source,
    )
finally:
    if _source_checkout:
        sys.path.pop(0)


_PY_TARGET_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_.]*:[A-Za-z_][A-Za-z0-9_]*$')


def module_manifest_path(package_name: str) -> Path:
    """Return the manifest selected by the resolver for a loaded game package."""
    namespace, _, remainder = package_name.partition('.')
    game_id = remainder.partition('.')[0]
    if namespace != 'games' or not re.fullmatch(r'[a-z][a-z0-9_]{0,63}', game_id):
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


def read_module_manifest(path):
    declaration = _read_module_manifest(path)
    fixture = path.parent / 'tests' / 'fixtures' / 'retired-python-adapter.json'
    if _source_checkout and 'backend' not in declaration and fixture.is_file():
        legacy = json.loads(fixture.read_text(encoding='utf-8'))
        declaration['backend'] = legacy['backend']
        if 'saveProvider' in legacy:
            declaration['saveManagement']['provider'] = legacy['saveProvider']
    return declaration


@dataclass(frozen=True)
class SaveManagementSpec:
    """Historical Python Save service constructor and provider reference."""

    roots: Tuple[SaveRootSpec, ...]
    provider: Optional[str]
    hot_backup: bool
    restore_policy: str
    staged_restore: bool


@dataclass(frozen=True)
class GameModuleManifest(_GameModuleManifest):
    adapter: str = ''

    @classmethod
    def load(cls, path, *, layout=None):
        source = Path(path)
        raw = read_module_manifest(source)
        backend = raw.get('backend')
        adapter = backend.get('adapter') if isinstance(backend, dict) else None
        requirements = raw.get('buildRequirements')
        if 'backend' not in raw and isinstance(requirements, dict) and requirements.get('swiftWorker') is True:
            adapter = ''
        elif not isinstance(adapter, str) or not _PY_TARGET_RE.fullmatch(adapter):
            raise ManifestError('backend.adapter must be module.path:ClassName.')
        raw.pop('backend', None)

        save = raw.get('saveManagement')
        provider = save.pop('provider', None) if isinstance(save, dict) else None
        active_layout = current_module_location().layout if layout is None else layout
        manifest = cls.from_declaration(source, raw, layout=active_layout)
        if provider is not None:
            if not isinstance(provider, str) or not _PY_TARGET_RE.fullmatch(provider):
                raise ManifestError('saveManagement.provider must be module.path:ClassName or null.')
            if not provider.startswith(f'games.{manifest.id}.'):
                raise ManifestError('saveManagement.provider must stay inside the game package.')
        spec = manifest.save_management
        if spec is not None:
            spec = SaveManagementSpec(spec.roots, provider, spec.hot_backup, spec.restore_policy, spec.staged_restore)
        return replace(manifest, adapter=adapter, save_management=spec)

    def validate_adapter_package(self) -> None:
        required_adapter_prefix = f'games.{self.id}.'
        if self.adapter and not self.adapter.startswith(required_adapter_prefix):
            raise ManifestError(f'backend.adapter must stay inside the game package ({required_adapter_prefix}...).')
