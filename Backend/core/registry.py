from importlib import import_module
import logging
from pathlib import Path
from typing import Optional

from core.adapter import GameAdapter, GameAdapterContext
from core.module_manifest import GameModuleManifest, ManifestError

_ROOT = Path(__file__).resolve().parents[1] / 'games'


def discover_manifests(root: Path = _ROOT, *, selected_game_id=None):
    rows = {}
    root = Path(root)
    backend_root = root.parent
    resource_root = backend_root.parent
    packaged = resource_root.name == 'Resources' and resource_root.parent.name == 'Contents'
    if packaged:
        candidates = sorted(root.glob('*/module.json'))
        source_checkout = False
    else:
        candidates = sorted((resource_root / 'Modules').glob('*/module.json'))
        source_checkout = bool(candidates) or (resource_root / 'app.json').is_file()
        if not source_checkout:
            candidates = sorted(root.glob('*/module.json'))
    for path in candidates:
        manifest = None
        try:
            manifest = GameModuleManifest.load(path)
            # A shipped backend validates its own layout, without requiring
            # the frontend/build sources omitted from the App bundle.
            if source_checkout:
                if path.parent.name != manifest.id:
                    raise ManifestError(f'Game module {manifest.id!r} must live at Modules/{manifest.id}/module.json.')
                manifest.validate_adapter_package()
            else:
                manifest.validate_backend_layout(backend_root)
        except ManifestError:
            if (
                selected_game_id is None
                or path.parent.name == selected_game_id
                or (manifest is not None and manifest.id == selected_game_id)
            ):
                raise
            logging.warning('Unselected game module is invalid: %s', path, exc_info=True)
            continue
        if manifest.id in rows:
            raise ManifestError(f'Duplicate game module id: {manifest.id}')
        rows[manifest.id] = manifest
    return rows


def available_games(root: Path = _ROOT):
    return [manifest.public_metadata() for _, manifest in sorted(discover_manifests(root).items())]


def create_adapter(game_id: str, root: Path = _ROOT, *, home: Optional[Path] = None) -> GameAdapter:
    try:
        manifest = discover_manifests(root, selected_game_id=game_id)[game_id]
    except KeyError as error:
        raise ValueError(f'不支持的游戏模块：{game_id}') from error
    module_name, class_name = manifest.adapter.split(':', 1)
    module = import_module(module_name)
    adapter_type = getattr(module, class_name, None)
    if not isinstance(adapter_type, type) or not issubclass(adapter_type, GameAdapter):
        raise TypeError(f'Adapter {manifest.adapter} must inherit GameAdapter.')
    context = GameAdapterContext.from_manifest(manifest, home=home)
    # Do not catch TypeError here: a TypeError raised *inside* a valid adapter
    # constructor is a real module bug and must not be misreported as a bad
    # constructor signature.
    return adapter_type(context=context)
