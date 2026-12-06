"""Game packages use the same import names in the checkout and shipped App."""

from importlib.abc import MetaPathFinder
from importlib.util import spec_from_file_location
from pathlib import Path
import re
import sys

from core.module_manifest import (
    ManifestError,
    module_backend_directory,
    read_module_manifest,
    source_modules_directory,
)


class _SourceGameFinder(MetaPathFinder):
    """Resolve direct children of this checkout's games package on demand."""

    def __init__(self, package_path, modules):
        self.package_path = tuple(package_path)
        self.modules = modules

    def find_spec(self, fullname, path=None, target=None):
        if path is None or tuple(path) != self.package_path:
            return None
        parent, _, game_id = fullname.rpartition(".")
        if parent != __name__ or not re.fullmatch(r"[a-z][a-z0-9_]{0,63}", game_id):
            return None

        manifest = self.modules / game_id / "module.json"
        if not manifest.is_file():
            raise ModuleNotFoundError(f"No module named {fullname!r}", name=fullname)
        try:
            if manifest.resolve() != manifest:
                raise ManifestError(f"{manifest}: module manifest path must not use symlinks")
            raw = read_module_manifest(manifest)
            if raw.get("id") != game_id:
                raise ManifestError(f"Game module {raw.get('id')!r} must live at Modules/{raw.get('id')}/module.json.")
            directory = module_backend_directory(manifest, raw)
        except ManifestError as error:
            raise ImportError(f"Cannot load {fullname}: {error}", name=fullname) from error
        return spec_from_file_location(
            fullname, directory / "__init__.py", submodule_search_locations=[str(directory)]
        )


# A staged or standalone runtime has ordinary Python packages under games/.
# Install a resolver only for a source checkout; no per-game registration.
_modules = source_modules_directory(Path(__file__).resolve().parent)
if _modules is not None:
    sys.meta_path.insert(0, _SourceGameFinder(__path__, _modules))
