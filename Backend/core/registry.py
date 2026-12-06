from importlib import import_module
import logging
import sys
from pathlib import Path
from typing import Optional

from core.adapter import GameAdapter, GameAdapterContext
from core.module_location import ModuleLocation, current_module_location, use_module_location
from core.module_manifest import GameModuleManifest, ManifestError, module_manifest_path


def _location(root: Optional[Path]) -> ModuleLocation:
    current = current_module_location()
    return current if root is None else ModuleLocation(root, current.layout)


def discover_manifests(root: Optional[Path] = None, *, selected_game_id=None):
    location = _location(root)
    rows = {}
    for path in sorted(location.root.glob('*/module.json')):
        manifest = None
        try:
            if path.resolve() != path:
                raise ManifestError(f'Module manifest path must not use symlinks: {path}')
            manifest = GameModuleManifest.load(path, layout=location.layout)
            if path.parent.name != manifest.id:
                raise ManifestError(f'Game module {manifest.id!r} must live at Modules/{manifest.id}/module.json.')
            manifest.validate_adapter_package()
        except ManifestError:
            if (
                selected_game_id is None
                or path.parent.name == selected_game_id
                or (manifest is not None and manifest.id == selected_game_id)
            ):
                raise
            logging.warning('Unselected game module is invalid: %s', path, exc_info=True)
            continue
        rows[manifest.id] = manifest
    return rows


def available_games(root: Optional[Path] = None):
    return [manifest.public_metadata() for _, manifest in sorted(discover_manifests(root).items())]


def create_adapter(game_id: str, root: Optional[Path] = None, *, home: Optional[Path] = None) -> GameAdapter:
    location = _location(root)
    with use_module_location(location):
        try:
            manifest = discover_manifests(selected_game_id=game_id)[game_id]
        except KeyError as error:
            raise ValueError(f'不支持的游戏模块：{game_id}') from error
        package_name = f'games.{game_id}'
        if package_name in sys.modules and module_manifest_path(package_name) != manifest.source_path:
            raise ManifestError(f'Game package {package_name} is already bound to another module root.')
        module_name, class_name = manifest.adapter.split(':', 1)
        module = import_module(module_name)
        if module_manifest_path(package_name) != manifest.source_path:
            raise ManifestError(f'Game package {package_name} did not resolve from the selected module root.')
        adapter_type = getattr(module, class_name, None)
        if not isinstance(adapter_type, type) or not issubclass(adapter_type, GameAdapter):
            raise TypeError(f'Adapter {manifest.adapter} must inherit GameAdapter.')
        context = GameAdapterContext.from_manifest(manifest, home=home)
        # Do not misreport a TypeError inside a valid adapter constructor.
        return adapter_type(context=context)
