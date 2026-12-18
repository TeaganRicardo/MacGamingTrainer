"""Compatibility imports and runtime layout for Python adapters."""

import json
import re
import sys
from pathlib import Path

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
        SaveManagementSpec as SaveManagementSpec,
        SaveRootSpec as SaveRootSpec,
        product_version as product_version,
        read_module_manifest as _read_module_manifest,
        resolved_resource_source as resolved_resource_source,
    )
finally:
    if _source_checkout:
        sys.path.pop(0)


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


class GameModuleManifest(_GameModuleManifest):
    _read_declaration = staticmethod(read_module_manifest)

    @classmethod
    def load(cls, path, *, layout=None):
        return super().load(path, layout=current_module_location().layout if layout is None else layout)
