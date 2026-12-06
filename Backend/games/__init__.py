"""Resolve `games.<id>` to Modules/<id>/ beside Backend/, in a checkout and in the App."""

from importlib.abc import MetaPathFinder
from importlib.util import spec_from_file_location
from pathlib import Path
import re
import sys

from core.module_manifest import ManifestError, module_backend_directory, read_module_manifest


class _ModuleGameFinder(MetaPathFinder):
    """Resolve direct children of the games package on demand."""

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
        spec = spec_from_file_location(
            fullname, directory / "__init__.py", submodule_search_locations=[str(directory)]
        )
        if spec is None:
            raise ImportError(f"Cannot create package spec for {fullname}", name=fullname)
        spec.loader_state = manifest
        return spec


def module_manifest_path(package_name: str) -> Path:
    """Return the manifest selected by the resolver for a loaded game package."""
    parent, _, game_id = package_name.partition(".")
    if parent != __name__ or not game_id:
        raise ImportError(f"Not a game package: {package_name!r}")
    package = sys.modules.get(f"{parent}.{game_id.split('.')[0]}")
    spec = getattr(package, "__spec__", None)
    manifest = getattr(spec, "loader_state", None)
    if not isinstance(manifest, Path):
        raise ImportError(f"No resolved module manifest for {package_name!r}")
    return manifest


sys.meta_path.insert(0, _ModuleGameFinder(__path__, Path(__file__).resolve().parents[2] / "Modules"))
