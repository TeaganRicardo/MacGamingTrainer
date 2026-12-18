"""Compatibility imports and runtime layout for Python adapters."""

import json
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
        module_backend_directory as module_backend_directory,
        module_manifest_path as module_manifest_path,
        product_version as product_version,
        read_module_manifest as _read_module_manifest,
        resolved_resource_source as resolved_resource_source,
    )
finally:
    if _source_checkout:
        sys.path.pop(0)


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
