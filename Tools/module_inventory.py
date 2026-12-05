#!/usr/bin/env python3
"""Discover buildable game modules in Modules/<id>."""
from __future__ import annotations

import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
MODULES_RELATIVE = Path("Modules")
_ID_RE = re.compile(r"[a-z][a-z0-9_]{0,63}")


class ModuleInventoryError(RuntimeError):
    pass


def module_backend_directory(manifest: Path, raw: dict) -> Path:
    """Resolve the source Python package relative to its manifest."""
    module_dir = manifest.parent.resolve()
    backend = raw.get("backend")
    source = backend.get("sourceDirectory", "backend") if isinstance(backend, dict) else None
    if not isinstance(source, str) or not source.strip() or "\\" in source:
        raise ModuleInventoryError("backend.sourceDirectory must be relative to the module.")
    relative = Path(source)
    if relative.is_absolute() or ".." in relative.parts:
        raise ModuleInventoryError("backend.sourceDirectory must be relative to the module.")
    directory = (module_dir / relative).resolve()
    if module_dir not in directory.parents or not (directory / "__init__.py").is_file():
        raise ModuleInventoryError("backend.sourceDirectory must be a Python package inside the module.")
    return directory


def _module_id(manifest_path: Path, data) -> str:
    if manifest_path.parent.parent != MODULES_RELATIVE:
        raise ModuleInventoryError(
            f"{manifest_path}: buildable module manifests must live directly under {MODULES_RELATIVE.as_posix()}/<id>/"
        )
    if not isinstance(data, dict):
        raise ModuleInventoryError(f"{manifest_path}: module manifest must be a JSON object")
    game_id = data.get("id")
    if not isinstance(game_id, str) or not _ID_RE.fullmatch(game_id):
        raise ModuleInventoryError(f"{manifest_path}: module id must be a lowercase Python-package-safe identifier")
    if manifest_path.parent.name != game_id:
        raise ModuleInventoryError(
            f"{manifest_path}: module id {game_id!r} must match directory {manifest_path.parent.name!r}"
        )
    return game_id


def discover_module_manifests(root: Path = ROOT) -> dict[str, Path]:
    """Return {game_id: manifest_path} for the source modules."""
    resolved_root = Path(root).resolve()
    modules_dir = resolved_root / MODULES_RELATIVE
    if not modules_dir.is_dir():
        raise ModuleInventoryError(f"module directory is missing: {modules_dir}")
    discovered: dict[str, Path] = {}
    # Discover nested manifests so invalid build layouts get reported.
    for manifest in sorted(modules_dir.rglob("module.json")):
        if manifest.resolve() != manifest:
            raise ModuleInventoryError(f"{manifest}: module manifest path must not use symlinks")
        try:
            data = json.loads(manifest.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise ModuleInventoryError(f"{manifest}: cannot read module manifest: {error}") from error
        game_id = _module_id(manifest.relative_to(resolved_root), data)
        discovered[game_id] = manifest
    if not discovered:
        raise ModuleInventoryError("no game module manifests found")
    return dict(sorted(discovered.items()))


def find_module_manifest(game_id: str, root: Path = ROOT) -> Path:
    """Return the source manifest path for game_id."""
    if not _ID_RE.fullmatch(game_id):
        raise ModuleInventoryError(f"Invalid game module id: {game_id!r}")
    manifest = Path(root).resolve() / MODULES_RELATIVE / game_id / "module.json"
    if manifest.resolve() != manifest:
        raise ModuleInventoryError(f"{manifest}: module manifest path must not use symlinks")
    return manifest


def discover_module_ids(root: Path = ROOT) -> tuple[str, ...]:
    return tuple(discover_module_manifests(root).keys())


def main(argv=None) -> int:
    import argparse

    argparse.ArgumentParser(description=__doc__).parse_args(argv)
    for game_id in discover_module_ids():
        print(game_id)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
