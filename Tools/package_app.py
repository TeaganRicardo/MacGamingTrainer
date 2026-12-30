#!/usr/bin/env python3
"""Importable packaging helpers for the Swift App."""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Sequence

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent

HOST_LANGUAGES = ("en", "zh-CN")


def prepare_swift_inputs(manifest_path: Path, root: Path, lists_dir: Path) -> list[str]:
    """Write per-module Swift source lists and return TSV lines of `(name, role, dependencies)`."""
    root = Path(root)
    tools_path = str(root / "Tools")
    if tools_path not in sys.path:
        sys.path.insert(0, tools_path)
    from product_support import app_platform, swift_module_sources
    from swift_module_layout import SWIFT_PACKAGE_NAME

    selection = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    if (not isinstance(selection, dict) or selection.get("id") != "core-only" or "pythonModuleIDs" in selection
            or any(selection.get(key) != [] for key in ("moduleIDs", "swiftWorkerIDs", "modules", "appResources"))):
        raise ValueError("Expected an empty Core App inventory")
    requirements = selection.get("buildRequirements")
    if (not isinstance(requirements, dict) or requirements.get("processTimeWarp") is not False
            or requirements.get("debuggerEntitlement") is not False or requirements.get("entitlements") != []):
        raise ValueError("Invalid core-only build requirements")
    frontend = selection.get("frontend")
    if not isinstance(frontend, dict):
        raise ValueError("Expected a Core App frontend")
    app_platform(frontend)
    swift = frontend.get("swift")
    if not isinstance(swift, dict) or swift.get("packageName") != SWIFT_PACKAGE_NAME:
        raise ValueError("Invalid core-only Swift package")
    modules = swift_module_sources(swift.get("modules"), root)
    lists = Path(lists_dir)
    lists.mkdir(parents=True, exist_ok=True)
    lines = []
    for module, sources in modules:
        name = module["name"]
        (lists / f"{name}.txt").write_text("".join(f"{source}\n" for source in sources), encoding="utf-8")
        lines.append("\t".join((name, module["role"], ",".join(module["dependencies"]))))
    return lines


def verify_host_localization(
    source_root: Path,
    resources_dir: Path,
    *,
    languages: Sequence[str] = HOST_LANGUAGES,
) -> None:
    """Verify packaged Host.strings tables match their tracked source tables byte-for-byte."""
    source_root, resources_dir = Path(source_root), Path(resources_dir)
    for language in languages:
        source = source_root / f"{language}.lproj/Host.strings"
        packaged = resources_dir / f"{language}.lproj/Host.strings"
        if not packaged.is_file() or packaged.read_bytes() != source.read_bytes():
            raise ValueError(f"Host localization package mismatch: {packaged}")



def _runtime_source(directory: Path, relative: str) -> Path:
    source = directory / relative
    if directory not in source.parents or source.resolve() != source:
        raise ValueError(f"Runtime source escapes its directory or uses a symlink: {source}")
    return source


def _copy_runtime_file(source: Path, destination: Path) -> None:
    if not source.is_file():
        raise ValueError(f"Missing runtime file: {source}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    if sys.platform == "darwin":
        # Python copy2 does not preserve macOS extended attributes.
        subprocess.run(("/bin/cp", "-p", source, destination), check=True)
    else:
        shutil.copy2(source, destination)


def _copy_directory_metadata(source: Path, destination: Path) -> None:
    if sys.platform == "darwin":
        import ctypes

        copyfile = ctypes.CDLL(None, use_errno=True).copyfile
        copyfile.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint32)
        copyfile.restype = ctypes.c_int
        # copyfile.h: COPYFILE_METADATA copies stat, ACLs and xattrs without the directory's contents.
        metadata_no_follow = 0x7 | (1 << 18) | (1 << 19)

        def copy_metadata(original: Path, staged: Path) -> None:
            if copyfile(os.fsencode(original), os.fsencode(staged), None, metadata_no_follow) != 0:
                error = ctypes.get_errno()
                raise OSError(error, os.strerror(error), str(staged))
    else:
        copy_metadata = shutil.copystat

    directories = sorted((path for path in destination.rglob("*") if path.is_dir()), reverse=True)
    for directory in (*directories, destination):
        copy_metadata(source / directory.relative_to(destination), directory)


def stage_source_tree(root: Path, source: Path, destination: Path) -> None:
    """Copy only indexed input files, preserving directory metadata."""
    from build_inputs import runtime_source_files

    root, source, destination = Path(root).resolve(), Path(source).resolve(), Path(destination)
    if destination.exists() or destination.is_symlink():
        raise ValueError(f"Expected a fresh staging directory: {destination}")
    destination.mkdir(parents=True)
    for entry in runtime_source_files(root, source):
        _copy_runtime_file(entry, destination / entry.relative_to(source))
    _copy_directory_metadata(source, destination)


def stage_runtime(selection: dict, root: Path, resources_dir: Path) -> None:
    """Project one build selection into a fresh App-shaped runtime tree."""
    root = Path(root).resolve()
    resources = Path(resources_dir).resolve()
    if resources.name != "Resources" or resources.parent.name != "Contents":
        raise ValueError("Runtime staging requires a Contents/Resources directory.")
    backend = resources / "Backend"
    modules_resources = resources / "Modules"
    if backend.is_symlink() or (backend.exists() and (not backend.is_dir() or any(backend.iterdir()))):
        raise ValueError(f"Runtime staging requires an empty Backend directory: {backend}")
    if modules_resources.exists() or modules_resources.is_symlink():
        raise ValueError(f"Runtime staging requires a fresh Modules directory: {modules_resources}")

    if "pythonModuleIDs" in selection or selection["swiftWorkerIDs"] != selection["moduleIDs"]:
        raise ValueError("Runtime staging requires a Swift worker for every selected module.")

    host_localization = _runtime_source(root, "Resources/Localization")
    for language in HOST_LANGUAGES:
        relative = f"{language}.lproj/Host.strings"
        _copy_runtime_file(_runtime_source(host_localization, relative), resources / relative)
    verify_host_localization(host_localization, resources)

    for module in selection["modules"]:
        module_dir = modules_resources / module["id"]
        if module_dir.parent != modules_resources:
            raise ValueError(f"Invalid runtime module directory: {module_dir}")
        module_source = _runtime_source(root, module["moduleDirectory"])
        _copy_runtime_file(_runtime_source(root, module["manifestPath"]), module_dir / "module.json")
        _copy_directory_metadata(module_source, module_dir)
    _package_app_resources(selection, root, resources)


def package_app_resources(manifest_path: Path, root: Path, resources_dir: Path) -> None:
    """Copy declared module `appResources` into `Contents/Resources/`."""
    root = Path(root).resolve()
    resources = Path(resources_dir).resolve()
    manifest = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    _package_app_resources(manifest, root, resources)


def _package_app_resources(manifest: dict, root: Path, resources: Path) -> None:
    for item in manifest.get("appResources", []):
        source = (root / item["source"]).resolve()
        destination = (resources / item["destination"]).resolve()
        if root not in source.parents or not source.is_file():
            raise ValueError(f"Invalid/missing app resource source: {item['source']}")
        if resources not in destination.parents:
            raise ValueError(f"App resource destination escapes Contents/Resources: {item['destination']}")
        destination.parent.mkdir(parents=True, exist_ok=True)
        _copy_runtime_file(source, destination)
        if not destination.is_file():
            raise ValueError(f"App resource was not packaged: {item['destination']}")


def app_build_identity(root: Path, selection: dict) -> dict:
    """Record what this build read, not GitHub's triggering ref or a later checkout."""
    def git(*args: str) -> str:
        return subprocess.check_output(["git", "-C", str(root), *args], stderr=subprocess.DEVNULL,
                                       encoding="utf-8", errors="replace").rstrip("\n")

    revision = "unknown"
    source_state = "unknown"
    try:
        if Path(git("rev-parse", "--show-toplevel")).resolve() == root.resolve():
            head = git("rev-parse", "--verify", "HEAD")
            if re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", head):
                revision = head
                source_state = "dirty" if git("status", "--porcelain=v1", "--untracked-files=normal") else "clean"
    except (OSError, subprocess.CalledProcessError):
        pass
    origin = "unknown"
    if revision != "unknown":
        origin = "ci" if os.environ.get("GITHUB_ACTIONS") == "true" else "local"
    return {
        "origin": origin,
        "sourceRevision": revision,
        "sourceState": source_state,
        "productSelection": selection["id"],
        "moduleIDs": selection["moduleIDs"],
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    p_swift = subparsers.add_parser("prepare-swift-inputs")
    p_swift.add_argument("manifest", type=Path)
    p_swift.add_argument("root", type=Path)
    p_swift.add_argument("lists", type=Path)

    p_loc = subparsers.add_parser("verify-host-localization")
    p_loc.add_argument("source_root", type=Path)
    p_loc.add_argument("resources", type=Path)

    p_tree = subparsers.add_parser("stage-source-tree")
    p_tree.add_argument("root", type=Path)
    p_tree.add_argument("source", type=Path)
    p_tree.add_argument("destination", type=Path)

    p_stage = subparsers.add_parser("stage-runtime")
    p_stage.add_argument("manifest", type=Path)
    p_stage.add_argument("root", type=Path)
    p_stage.add_argument("resources", type=Path)

    p_res = subparsers.add_parser("package-app-resources")
    p_res.add_argument("manifest", type=Path)
    p_res.add_argument("root", type=Path)
    p_res.add_argument("resources", type=Path)

    args = parser.parse_args(argv)
    try:
        if args.command == "prepare-swift-inputs":
            for line in prepare_swift_inputs(args.manifest, args.root, args.lists):
                print(line)
        elif args.command == "verify-host-localization":
            verify_host_localization(args.source_root, args.resources)
        elif args.command == "stage-source-tree":
            stage_source_tree(args.root, args.source, args.destination)
        elif args.command == "stage-runtime":
            selection = json.loads(args.manifest.read_text(encoding="utf-8"))
            stage_runtime(selection, args.root, args.resources)
        elif args.command == "package-app-resources":
            package_app_resources(args.manifest, args.root, args.resources)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
