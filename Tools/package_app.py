#!/usr/bin/env python3
"""Importable packaging helpers for the Swift App."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Sequence

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent

HOST_LANGUAGES = ("en", "zh-CN")


def manifest_field(manifest_path: Path, field_path: str) -> str:
    """Resolve a dotted field from a normalized build selection manifest for shell callers."""
    value: object = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    for part in field_path.split("."):
        value = value.get(part) if isinstance(value, dict) else None
        if value is None:
            break
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, list):
        return " ".join(str(item) for item in value)
    if value is None:
        return ""
    return str(value)


def prepare_swift_inputs(manifest_path: Path, root: Path, generated_dir: Path, lists_dir: Path) -> list[str]:
    """Write per-module Swift source lists and return TSV lines of `(name, role, dependencies)`."""
    root = Path(root)
    tools_path = str(root / "Tools")
    if tools_path not in sys.path:
        sys.path.insert(0, tools_path)
    from product_support import swift_module_sources

    lists = Path(lists_dir)
    lists.mkdir(parents=True, exist_ok=True)
    layout = json.loads(Path(manifest_path).read_text(encoding="utf-8"))["frontend"]["swift"]["modules"]
    roles = [module["role"] for module in layout]
    if roles[-1:] != ["app"] or roles.count("app") != 1:
        raise ValueError("The Swift layout must end with exactly one App module.")
    modules = swift_module_sources(layout, root, Path(generated_dir))
    lines = []
    for module, sources in modules:
        name = module["name"]
        (lists / f"{name}.txt").write_text("".join(f"{source}\n" for source in sources), encoding="utf-8")
        lines.append("\t".join((name, module["role"], ",".join(module["dependencies"]))))
    return lines


def _assemble_executable(destination: Path, slices: list[Path]) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    if len(slices) == 1:
        shutil.copyfile(slices[0], destination)
    else:
        subprocess.run(["xcrun", "lipo", "-create", *slices, "-output", destination], check=True)
    destination.chmod(0o755)


def build_swiftpm_products(selection: dict, contents: Path, root: Path, sdk: str) -> None:
    """Build one selected package graph per architecture and stage only its App and workers."""
    from build_inputs import runtime_source_files
    from swift_module_layout import SWIFT_APP_MODULE

    # An implicit SwiftPM directory scan also compiles untracked files. Supply the
    # same indexed source lists as a direct build, relative to each package target.
    targets = [path for module in selection["frontend"]["swift"]["modules"]
               if module["role"] != "app" for path in module["sources"]]
    targets.extend(f"{module['moduleDirectory']}/worker" for module in selection["modules"])
    inputs = {
        path: [file.relative_to(root / path).as_posix() for file in runtime_source_files(root, root / path)
               if file.suffix == ".swift"]
        for path in targets
    }
    modules = ",".join(selection["moduleIDs"])
    environment = dict(os.environ, MGT_SWIFTPM_MODULES=modules, MGT_SWIFTPM_SOURCES=json.dumps(inputs),
                       MGT_SWIFTPM_MINIMUM_MACOS=selection["frontend"]["minimumMacOS"])
    directories = []
    batch = os.environ.get("MGT_SWIFTPM_BATCH_SCRATCH_DIR")
    for arch in selection["frontend"]["architectures"]:
        if batch:
            # Only a fresh, serial CI batch supplies this directory, with one
            # selected SDK/toolchain. Share compatible objects, not the App
            # catalog: SwiftPM still gets the selected inputs and a fresh manifest.
            scratch = Path(batch) / selection["frontend"]["minimumMacOS"] / arch
        else:
            scratch = root / ".build" / "packaging" / modules / arch
        # Swift Build can drop SDKROOT from the final Clang invocation. Give
        # Clang the same SDK as Swift so it reads the linked SDK from SDKSettings.
        # Package.swift also reads app.json and module.json, which SwiftPM's
        # manifest cache does not track. Keep caching compiled products.
        command = ["xcrun", "swift", "build", "--package-path", root, "--scratch-path", scratch,
                   "--manifest-cache", "none", "--configuration", "release", "--arch", arch, "--sdk", sdk,
                   "-Xswiftc", "-Xclang-linker", "-Xswiftc", f"-isysroot{sdk}"]
        subprocess.run(command, env=environment, check=True)
        output = subprocess.check_output([*command, "--show-bin-path"], env=environment, text=True)
        directories.append(Path(output.strip()))

    host = contents / "MacOS" / selection["app"]["executable"]
    _assemble_executable(host, [directory / SWIFT_APP_MODULE for directory in directories])
    for game_id in selection["swiftWorkerIDs"]:
        worker = contents / "Helpers" / f"{game_id}-worker"
        _assemble_executable(worker, [directory / worker.name for directory in directories])


def build_swift_workers(selection: dict, contents: Path, compiler: str, *, typecheck: bool) -> None:
    """Build only the selected workers, with a private slice set per executable."""
    from build_swift_worker import build_worker
    from swift_build_cache import CACHE_DIR_ENV

    cache = os.environ.get(CACHE_DIR_ENV)
    frontend = selection["frontend"]
    worker_ids = selection["swiftWorkerIDs"]

    def build_one(game_id: str) -> None:
        worker = contents / "Helpers" / f"{game_id}-worker"
        with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-") as staging:
            slices = []
            for arch in frontend["architectures"]:
                binary = Path(staging) / f"{worker.name}.{arch}"
                build_worker(game_id, binary, target=f"{arch}-apple-macosx{frontend['minimumMacOS']}",
                             typecheck=typecheck, compiler=compiler,
                             cache=Path(cache) if cache else None)
                slices.append(binary)
            if not typecheck:
                _assemble_executable(worker, slices)

    # Only the hosted unified App job opts in. Each worker has its own
    # temporary slices/output; signing and verification still follow this join.
    if not typecheck and len(worker_ids) > 1 and os.environ.get("MGT_PARALLEL_SWIFT_WORKERS") == "1":
        with ThreadPoolExecutor(max_workers=2) as executor:
            for _ in executor.map(build_one, worker_ids):
                pass
    else:
        for game_id in worker_ids:
            build_one(game_id)


def sign_swift_workers(selection: dict, contents: Path, root: Path) -> None:
    """Never sign a worker with the Host's merged entitlements."""
    modules = {module["id"]: module for module in selection["modules"]}
    for game_id in selection["swiftWorkerIDs"]:
        worker = contents / "Helpers" / f"{game_id}-worker"
        identifier = f"{selection['app']['bundleIdentifier']}.{worker.name}"
        entitlements = modules[game_id]["buildRequirements"]["entitlements"]
        flags = ["--entitlements", root / entitlements] if entitlements else []
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none",
                        "--identifier", identifier, *flags, worker], check=True)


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

    if selection["pythonModuleIDs"]:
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


def write_game_modules_marker(manifest_path: Path, output_path: Path) -> None:
    """Write `Contents/Resources/GAME_MODULES.json` from the normalized selection manifest."""
    selection = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    Path(output_path).write_text(json.dumps(selection["moduleIDs"]) + "\n", encoding="utf-8")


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


def patch_info_plist(
    plist_path: Path,
    bundle_id: str,
    app_name: str,
    minimum_macos: str,
    has_icon: bool,
    asset_info_path: Path,
    architectures: Sequence[str],
    build_identity: dict,
) -> None:
    """Patch the selected and built App's identity before signing it."""
    path = Path(plist_path)
    asset_info = plistlib.loads(Path(asset_info_path).read_bytes())
    with path.open("rb") as stream:
        data = plistlib.load(stream)
    data["CFBundleIdentifier"] = bundle_id
    data["CFBundleName"] = app_name
    data["CFBundleDisplayName"] = app_name
    data["LSMinimumSystemVersion"] = minimum_macos
    data["LSArchitecturePriority"] = list(architectures)
    if has_icon:
        data["CFBundleIconFile"] = "AppIcon"
    else:
        data.pop("CFBundleIconFile", None)
    data["NSAccentColorName"] = asset_info["NSAccentColorName"]
    data["MGTBuildIdentity"] = build_identity
    with path.open("wb") as stream:
        plistlib.dump(data, stream, sort_keys=False)


def merge_entitlements(manifest_path: Path, root: Path, destination: Path) -> None:
    """Merge declared module entitlements into a single plist, rejecting conflicting values."""
    manifest = Path(manifest_path)
    root = Path(root)
    merged: dict[str, object] = {}
    for relative in json.loads(manifest.read_text(encoding="utf-8"))["buildRequirements"]["entitlements"]:
        values = plistlib.loads((root / relative).read_bytes())
        for key, value in values.items():
            if key in merged and merged[key] != value:
                raise ValueError(f"Incompatible module entitlement: {key}")
            merged[key] = value
    Path(destination).write_bytes(plistlib.dumps(merged))


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    p_field = subparsers.add_parser("manifest-field")
    p_field.add_argument("manifest", type=Path)
    p_field.add_argument("field")

    p_swift = subparsers.add_parser("prepare-swift-inputs")
    p_swift.add_argument("manifest", type=Path)
    p_swift.add_argument("root", type=Path)
    p_swift.add_argument("generated", type=Path)
    p_swift.add_argument("lists", type=Path)

    p_products = subparsers.add_parser("build-swiftpm-products")
    p_products.add_argument("manifest", type=Path)
    p_products.add_argument("contents", type=Path)

    p_workers = subparsers.add_parser("build-swift-workers")
    p_workers.add_argument("manifest", type=Path)
    p_workers.add_argument("contents", type=Path)
    p_workers.add_argument("compiler")
    p_workers.add_argument("--typecheck", action="store_true")

    p_sign = subparsers.add_parser("sign-swift-workers")
    p_sign.add_argument("manifest", type=Path)
    p_sign.add_argument("contents", type=Path)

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

    p_modules = subparsers.add_parser("write-game-modules")
    p_modules.add_argument("manifest", type=Path)
    p_modules.add_argument("output", type=Path)

    p_plist = subparsers.add_parser("patch-info-plist")
    p_plist.add_argument("plist", type=Path)
    p_plist.add_argument("bundle_id")
    p_plist.add_argument("app_name")
    p_plist.add_argument("minimum_macos")
    p_plist.add_argument("has_icon")
    p_plist.add_argument("asset_info", type=Path)
    p_plist.add_argument("architectures", nargs="+")
    p_plist.add_argument("--source-root", type=Path, required=True)
    p_plist.add_argument("--selection-manifest", type=Path, required=True)

    p_ent = subparsers.add_parser("merge-entitlements")
    p_ent.add_argument("manifest", type=Path)
    p_ent.add_argument("root", type=Path)
    p_ent.add_argument("destination", type=Path)

    args = parser.parse_args(argv)
    try:
        if args.command == "manifest-field":
            print(manifest_field(args.manifest, args.field))
        elif args.command == "prepare-swift-inputs":
            for line in prepare_swift_inputs(args.manifest, args.root, args.generated, args.lists):
                print(line)
        elif args.command == "build-swiftpm-products":
            build_swiftpm_products(json.loads(args.manifest.read_text(encoding="utf-8")), args.contents, ROOT,
                                   os.environ["SDKROOT"])
        elif args.command == "build-swift-workers":
            selection = json.loads(args.manifest.read_text(encoding="utf-8"))
            build_swift_workers(selection, args.contents, args.compiler, typecheck=args.typecheck)
        elif args.command == "sign-swift-workers":
            sign_swift_workers(json.loads(args.manifest.read_text(encoding="utf-8")), args.contents, ROOT)
        elif args.command == "verify-host-localization":
            verify_host_localization(args.source_root, args.resources)
        elif args.command == "stage-source-tree":
            stage_source_tree(args.root, args.source, args.destination)
        elif args.command == "stage-runtime":
            selection = json.loads(args.manifest.read_text(encoding="utf-8"))
            stage_runtime(selection, args.root, args.resources)
        elif args.command == "package-app-resources":
            package_app_resources(args.manifest, args.root, args.resources)
        elif args.command == "write-game-modules":
            write_game_modules_marker(args.manifest, args.output)
        elif args.command == "patch-info-plist":
            patch_info_plist(
                args.plist,
                args.bundle_id,
                args.app_name,
                args.minimum_macos,
                args.has_icon == "1",
                args.asset_info,
                args.architectures,
                app_build_identity(args.source_root, json.loads(args.selection_manifest.read_text(encoding="utf-8"))),
            )
        elif args.command == "merge-entitlements":
            merge_entitlements(args.manifest, args.root, args.destination)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
