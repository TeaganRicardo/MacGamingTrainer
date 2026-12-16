#!/usr/bin/env python3
"""Importable packaging helpers and shared Python runtime metadata schema owner."""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Iterable, Sequence
from urllib.parse import urlparse

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent
BACKEND = ROOT / "Backend"

SUPPORTED_RUNTIME_ARCHITECTURES = ("arm64", "x86_64")
HOST_LANGUAGES = ("en", "zh-CN")
MANIFEST_CONTRACT_SOURCE = "Tools/manifest_contract.py"
MANIFEST_CONTRACT_RUNTIME = "Backend/manifest_contract.py"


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


def build_swift_workers(selection: dict, contents: Path, compiler: str, *, typecheck: bool) -> None:
    """Build only the selected workers, with a private slice set per executable."""
    from build_swift_worker import build_worker

    frontend = selection["frontend"]
    for game_id in selection["swiftWorkerIDs"]:
        worker = contents / "Helpers" / f"{game_id}-worker"
        with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-") as staging:
            slices = []
            for arch in frontend["architectures"]:
                binary = Path(staging) / f"{worker.name}.{arch}"
                build_worker(game_id, binary, target=f"{arch}-apple-macosx{frontend['minimumMacOS']}",
                             typecheck=typecheck, compiler=compiler)
                slices.append(binary)
            if typecheck:
                continue
            worker.parent.mkdir(parents=True, exist_ok=True)
            if len(slices) == 1:
                shutil.copyfile(slices[0], worker)
            else:
                subprocess.run(["xcrun", "lipo", "-create", *slices, "-output", worker], check=True)
            worker.chmod(0o755)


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


def build_python_runtime_metadata(source: dict, architectures: Iterable[str]) -> dict:
    """Construct the canonical packaged `Python/runtime.json` payload for `architectures`."""
    if not isinstance(source, dict):
        raise ValueError("Python runtime source manifest must be an object")
    if type(source.get('schemaVersion')) is not int or source['schemaVersion'] != 1:
        raise ValueError('Python runtime schemaVersion must be 1')
    for field in ('provider', 'release', 'version'):
        if not isinstance(source.get(field), str) or not source[field].strip():
            raise ValueError(f'Python runtime {field} must be a non-empty string')
    arch_list = list(architectures)
    if (
        not arch_list
        or any(not isinstance(arch, str) or not arch for arch in arch_list)
        or len(set(arch_list)) != len(arch_list)
    ):
        raise ValueError("packaged Python runtime architectures are invalid")
    distributions = source.get("distributions")
    if not isinstance(distributions, dict):
        raise ValueError("Python runtime distributions must be objects")
    selected = {}
    for arch in arch_list:
        declaration = distributions.get(arch)
        if not isinstance(declaration, dict):
            raise ValueError(f"packaged Python runtime architecture is not declared: {arch}")
        if not isinstance(declaration.get('target'), str) or not declaration['target'].strip():
            raise ValueError(f'Python runtime target is missing for {arch}')
        url = declaration.get('url')
        if not isinstance(url, str) or urlparse(url).scheme != 'https' or not urlparse(url).netloc:
            raise ValueError(f'Python runtime URL is invalid for {arch}')
        digest = declaration.get('sha256')
        if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-fA-F]{64}', digest):
            raise ValueError(f'Python runtime SHA-256 is invalid for {arch}')
        selected[arch] = declaration
    if any(arch not in SUPPORTED_RUNTIME_ARCHITECTURES for arch in arch_list):
        raise ValueError(f"Python runtime has unsupported target architecture: {arch_list}")
    return {
        "schemaVersion": source.get("schemaVersion"),
        "provider": source.get("provider"),
        "release": source.get("release"),
        "version": source.get("version"),
        "architectures": arch_list,
        "distributions": selected,
    }


def verify_python_runtime_metadata(
    source: dict,
    packaged: dict,
    *,
    expected_architectures: Sequence[str] | None = None,
) -> dict:
    """Validate a packaged `Python/runtime.json` mapping against the tracked `python_runtime.json` declaration."""
    if not isinstance(source, dict):
        raise ValueError("Python runtime source manifest must be an object")
    if not isinstance(packaged, dict):
        raise ValueError("packaged Python runtime manifest must be an object")
    for field in ("schemaVersion", "provider", "release", "version"):
        if packaged.get(field) != source.get(field):
            raise ValueError(f"packaged Python runtime {field} differs from tracked declaration")
    architectures = packaged.get("architectures")
    if (
        not isinstance(architectures, list)
        or not architectures
        or any(not isinstance(arch, str) or not arch for arch in architectures)
        or len(set(architectures)) != len(architectures)
    ):
        raise ValueError("packaged Python runtime architectures are invalid")
    if expected_architectures is not None:
        expected_list = list(expected_architectures)
        if any(arch not in SUPPORTED_RUNTIME_ARCHITECTURES for arch in expected_list):
            raise ValueError(f"Python runtime has unsupported target architecture: {expected_list}")
    source_distributions = source.get("distributions")
    packaged_distributions = packaged.get("distributions")
    if not isinstance(source_distributions, dict) or not isinstance(packaged_distributions, dict):
        raise ValueError("Python runtime distributions must be objects")
    target_arches = list(expected_architectures) if expected_architectures is not None else architectures
    expected = build_python_runtime_metadata(source, target_arches)
    if packaged_distributions != expected["distributions"]:
        raise ValueError("packaged Python runtime distributions differ from tracked declaration")
    if packaged != expected:
        raise ValueError("Python runtime metadata differs from pinned build input")
    return expected


def write_python_runtime_metadata(source_path: Path, output_path: Path, architectures: Sequence[str]) -> dict:
    """Write `Python/runtime.json` for the selected architectures."""
    source = json.loads(Path(source_path).read_text(encoding="utf-8"))
    metadata = build_python_runtime_metadata(source, architectures)
    Path(output_path).write_text(
        json.dumps(metadata, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return metadata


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
        backend.mkdir(parents=True, exist_ok=True)
        shared = ["core"]
        if selection["buildRequirements"]["lldbPython"]:
            shared.append("debugger")
        for package in shared:
            source = _runtime_source(root, f"Backend/{package}")
            destination = backend / package
            stage_source_tree(root, source, destination)
        (backend / "MODULE_LAYOUT").write_bytes(b"packaged\n")
        _copy_runtime_file(_runtime_source(root, MANIFEST_CONTRACT_SOURCE), resources / MANIFEST_CONTRACT_RUNTIME)
        games = backend / "games"
        _copy_runtime_file(_runtime_source(root, "Backend/games/__init__.py"), games / "__init__.py")

    host_localization = _runtime_source(root, "Resources/Localization")
    for language in HOST_LANGUAGES:
        relative = f"{language}.lproj/Host.strings"
        _copy_runtime_file(_runtime_source(host_localization, relative), resources / relative)
    verify_host_localization(host_localization, resources)

    for module in selection["modules"]:
        # Each module keeps its source shape: Modules/<id>/module.json beside its backend package.
        module_dir = modules_resources / module["id"]
        if module_dir.parent != modules_resources:
            raise ValueError(f"Invalid runtime module directory: {module_dir}")
        source = _runtime_source(root, module["backend"]["sourceDirectory"])
        package = module_dir / source.relative_to(_runtime_source(root, module["moduleDirectory"]))
        # A native worker may need no module data. Preserve the declared
        # directory and its metadata even when its Python sources are omitted.
        package.mkdir(parents=True, exist_ok=True)
        for relative in module["backend"]["files"]:
            _copy_runtime_file(_runtime_source(source, relative), package / relative)
        _copy_runtime_file(_runtime_source(root, module["manifestPath"]), module_dir / "module.json")
        _copy_directory_metadata(source, package)
    if selection["buildRequirements"]["lldbPython"] and (resources / "Python").is_dir():
        script = Path(__file__).with_name("bundled_lldb_runtime.py")
        subprocess.run([sys.executable, "-I", "-B", script, "stage", resources / "Python"], check=True)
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


def smoke_packaged_adapters(
    backend_dir: Path, requires_lldb: bool, game_ids: Sequence[str], *, precompile: bool = False,
) -> None:
    """Use a fresh process so build-tool imports never enter the startup profile."""
    result = subprocess.run([
        sys.executable, "-I", "-B", "-u", Path(__file__).with_name("startup_bytecode.py"),
        backend_dir, str(int(requires_lldb)), str(int(precompile)), *game_ids,
    ], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f'Packaged adapter smoke failed: {result.stderr.strip()}')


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

    p_workers = subparsers.add_parser("build-swift-workers")
    p_workers.add_argument("manifest", type=Path)
    p_workers.add_argument("contents", type=Path)
    p_workers.add_argument("compiler")
    p_workers.add_argument("--typecheck", action="store_true")

    p_sign = subparsers.add_parser("sign-swift-workers")
    p_sign.add_argument("manifest", type=Path)
    p_sign.add_argument("contents", type=Path)

    p_runtime = subparsers.add_parser("write-runtime-metadata")
    p_runtime.add_argument("source", type=Path)
    p_runtime.add_argument("output", type=Path)
    p_runtime.add_argument("architectures", nargs="+")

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

    p_smoke = subparsers.add_parser("smoke-adapters")
    p_smoke.add_argument("--precompile", action="store_true")
    p_smoke.add_argument("backend", type=Path)
    p_smoke.add_argument("requires_lldb")
    p_smoke.add_argument("game_ids", nargs="+")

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
        elif args.command == "build-swift-workers":
            selection = json.loads(args.manifest.read_text(encoding="utf-8"))
            build_swift_workers(selection, args.contents, args.compiler, typecheck=args.typecheck)
        elif args.command == "sign-swift-workers":
            sign_swift_workers(json.loads(args.manifest.read_text(encoding="utf-8")), args.contents, ROOT)
        elif args.command == "write-runtime-metadata":
            write_python_runtime_metadata(args.source, args.output, args.architectures)
        elif args.command == "verify-host-localization":
            verify_host_localization(args.source_root, args.resources)
        elif args.command == "stage-source-tree":
            stage_source_tree(args.root, args.source, args.destination)
        elif args.command == "stage-runtime":
            selection = json.loads(args.manifest.read_text(encoding="utf-8"))
            stage_runtime(selection, args.root, args.resources)
        elif args.command == "package-app-resources":
            package_app_resources(args.manifest, args.root, args.resources)
        elif args.command == "smoke-adapters":
            smoke_packaged_adapters(args.backend, args.requires_lldb == "1", args.game_ids, precompile=args.precompile)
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
