#!/usr/bin/env python3
"""Single supported-game-build contract for module.json, symbols and native headers."""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
from manifest_contract import module_build_data_directory
from manifest_contract import resolved_resource_source as resolved_resource_source
from module_inventory import ModuleInventoryError, discover_module_manifests, find_module_manifest

_HEADER_KEY = "nativeUUIDHeader"
_SOURCE_HASHES = "installed_source_hashes.json"
_UUID = re.compile(r"^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$")
_SHA256 = re.compile(r"^[0-9a-f]{64}$")
_DECIMAL = re.compile(r"^[1-9][0-9]*$")
_REQUIRED = {
    "architecture", "uuid",
    "originalExecutableSHA256", "referenceDirectory",
}
_OPTIONAL = {"steamBuildID", "bundleVersion", "contentBuildInfo", "buildVersion", _HEADER_KEY}
_VERSION_KEYS = ("bundleVersion", "contentBuildInfo", "buildVersion")


def supported_reference_directory(game_id: str, *, root: Path = ROOT) -> Path:
    """Directory of the reference snapshot for the game's declared supported build."""
    manifest_file = find_module_manifest(game_id, root=root)
    declaration = json.loads(manifest_file.read_text(encoding="utf-8"))
    return _reference_directory(manifest_file.parent, game_id, declaration["supportedBuild"]["referenceDirectory"])


def _reference_directory(base: Path, game_id: str, reference: object) -> Path:
    if not isinstance(reference, str) or not reference.strip():
        raise ValueError(f"{game_id}: supportedBuild reference directory must be game-owned")
    parts = Path(reference)
    if parts.is_absolute() or ".." in parts.parts or "\\" in reference:
        raise ValueError(f"{game_id}: supportedBuild reference directory escapes its source root")
    directory = base / parts
    if base.resolve() not in directory.resolve().parents:
        raise ValueError(f"{game_id}: supportedBuild reference directory escapes its source root")
    return directory


def _build_version(build: dict) -> str:
    if "bundleVersion" in build:
        return "1." + build["bundleVersion"]
    if "contentBuildInfo" in build:
        return build["contentBuildInfo"]
    return build["buildVersion"]


def native_header(build: dict, *, game_name: str) -> str:
    if not isinstance(game_name, str) or not game_name or '"' in game_name or chr(92) in game_name:
        raise ValueError("native header game display name is invalid")
    raw = bytes.fromhex(build["uuid"].replace("-", ""))
    identity = f"{game_name} {_build_version(build)} {build['architecture']}"
    return (
        "/* GENERATED FROM module.json supportedBuild; regenerate with Tools/supported_build.py. */\n"
        "#ifndef MGT_SUPPORTED_BUILD_IDENTITY_H\n"
        "#define MGT_SUPPORTED_BUILD_IDENTITY_H\n"
        "#define MGT_SUPPORTED_GAME_UUID_BYTES "
        + ", ".join(f"0x{byte:02x}" for byte in raw) + "\n"
        + '#define MGT_SUPPORTED_GAME_DESCRIPTION "' + identity + '"\n'
        + "#endif\n"
    )


def validate_supported_build(module: Path, *, verify_generated: bool = True) -> dict | None:
    """Validate game-owned build identity without adding fields to Core's runtime manifest."""
    raw = json.loads(module.read_text(encoding="utf-8"))
    game_id = raw["id"]
    build = raw.get("supportedBuild")
    symbols_resource = next((
        resource for resource in raw.get("appResources", [])
        if isinstance(resource, dict) and resource.get("destination") == "backend/symbols.json"
    ), None)
    if symbols_resource is None:
        symbols_path = module_build_data_directory(module, raw) / "symbols.json"
    else:
        relative = Path(resolved_resource_source(symbols_resource.get("source"), build))
        if relative.is_absolute() or not relative.parts or ".." in relative.parts or "\\" in str(relative):
            raise ValueError(f"{game_id}: symbol map source must be relative to the module")
        symbols_path = module.parent / relative
        if not symbols_path.is_file() or not symbols_path.resolve().is_relative_to(module.parent.resolve()):
            raise ValueError(f"{game_id}: declared symbol map must exist inside the module")
    catalog_path = module.parent / "data/catalog.json"
    for path in (symbols_path, catalog_path):
        if path.is_symlink():
            raise ValueError(f"{game_id}: supportedBuild input must not use a symlink: {path.name}")
    if build is None:
        if symbols_path.exists():
            raise ValueError(f"{game_id}: native symbols require supportedBuild")
        return None
    if not isinstance(build, dict) or not _REQUIRED <= build.keys() or build.keys() - (_REQUIRED | _OPTIONAL):
        raise ValueError(f"{game_id}: supportedBuild has missing or unknown fields")
    if build["architecture"] not in ("arm64", "x86_64") or not isinstance(build["uuid"], str) or not _UUID.fullmatch(build["uuid"]):
        raise ValueError(f"{game_id}: supportedBuild architecture/UUID is invalid")
    steam_build = build.get("steamBuildID")
    if raw.get("steamAppId") is not None and "steamBuildID" not in build:
        raise ValueError(f"{game_id}: supportedBuild requires steamBuildID when steamAppId is declared")
    if "steamBuildID" in build and (not isinstance(steam_build, str) or not _DECIMAL.fullmatch(steam_build)):
        raise ValueError(f"{game_id}: supportedBuild steamBuildID is invalid")
    if not isinstance(build["originalExecutableSHA256"], str) or not _SHA256.fullmatch(build["originalExecutableSHA256"]):
        raise ValueError(f"{game_id}: supportedBuild original executable hash is invalid")
    present_versions = [candidate for candidate in _VERSION_KEYS if candidate in build]
    if len(present_versions) != 1:
        raise ValueError(f"{game_id}: exactly one native build-version kind is required")
    key = present_versions[0]
    version_value = build[key]
    if key == "buildVersion":
        if (not isinstance(version_value, str) or not version_value or len(version_value) > 64
                or not version_value.isascii() or '"' in version_value or "\\" in version_value
                or any(ord(ch) < 32 for ch in version_value)):
            raise ValueError(f"{game_id}: supportedBuild native build version is invalid")
    elif not isinstance(version_value, str) or not _DECIMAL.fullmatch(version_value):
        raise ValueError(f"{game_id}: supportedBuild native build version is invalid")
    directory = _reference_directory(module.parent, game_id, build["referenceDirectory"]).resolve()
    if not directory.is_dir():
        raise ValueError(f"{game_id}: supportedBuild reference directory is unavailable")

    if symbols_path.is_file():
        symbols = json.loads(symbols_path.read_text(encoding="utf-8"))
        for duplicate in ("uuid", "architecture", "steamBuildID", "bundleVersion", "contentBuildInfo", "buildVersion"):
            if duplicate in symbols:
                raise ValueError(f"{game_id}: {duplicate} duplicated in symbols.json")

    # A source-backed, generated native catalog belongs to the same supported
    # build image as its module; ordinary static catalogs have no such claim.
    if catalog_path.is_file():
        catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
        if isinstance(catalog, dict) and ({"sourceEvidence", "steamBuildID", "buildVersion"} & catalog.keys()):
            identity_field = "steamBuildID" if steam_build is not None else "buildVersion"
            expected_identity = steam_build if steam_build is not None else _build_version(build)
            if catalog.get(identity_field) != expected_identity:
                raise ValueError(f"{game_id}: source-backed catalog build differs from supportedBuild")

    # Legacy Steam content builds identify installed-source evidence by Steam
    # build alone. A standalone snapshot always needs its own version.
    expected_version = None if steam_build is not None and key == "contentBuildInfo" else _build_version(build)
    references = [(_SOURCE_HASHES, "installed source hashes")]
    if expected_version is not None:
        references.append(("ui_terminology.json", "terminology reference"))
    for filename, label in references:
        snapshot = (directory / filename).resolve()
        if directory not in snapshot.parents:
            raise ValueError(f"{game_id}: {label} escapes supportedBuild reference directory")
        if not snapshot.is_file():
            continue
        data = json.loads(snapshot.read_text(encoding="utf-8"))
        target = data.get("target") if isinstance(data, dict) else None
        if not isinstance(target, dict) or (
                steam_build is not None and target.get("steamBuild") != steam_build) or (
                expected_version is not None and target.get("gameVersion") != expected_version):
            raise ValueError(f"{game_id}: {label} does not match supportedBuild")

    for item in raw.get("appResources", []):
        if not isinstance(item, dict) or not isinstance(item.get("source"), str):
            raise ValueError(f"{game_id}: invalid appResource declaration")
        source = resolved_resource_source(item["source"], build)
        if source != item["source"]:
            resource = (directory / Path(source).relative_to(build["referenceDirectory"])).resolve()
            if directory not in resource.parents or not resource.is_file():
                raise ValueError(f"{game_id}: supportedBuild app resource must exist inside the reference directory")

    header = build.get(_HEADER_KEY)
    if header is not None:
        if not isinstance(header, str) or not header.startswith("native/") or ".." in Path(header).parts or "\\" in header:
            raise ValueError(f"{game_id}: nativeUUIDHeader must be inside module/native")
        filename = (module.parent / header).resolve()
        if module.parent.resolve() not in filename.parents:
            raise ValueError(f"{game_id}: nativeUUIDHeader escapes its module")
        if verify_generated and (not filename.is_file() or filename.read_text(encoding="utf-8") != native_header(build, game_name=raw["displayName"])):
            raise ValueError(f"{game_id}: generated native UUID header differs from supportedBuild")
    return build


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-native-header", metavar="MODULE_ID")
    args = parser.parse_args()
    manifests = discover_module_manifests(ROOT)
    modules = list(manifests.values())
    if args.write_native_header:
        module = manifests.get(args.write_native_header)
        if module is None:
            parser.error("module manifest not found")
        build = validate_supported_build(module, verify_generated=False)
        if not build or _HEADER_KEY not in build:
            parser.error("module does not declare a generated native UUID header")
        filename = module.parent / build[_HEADER_KEY]
        filename.write_text(native_header(build, game_name=json.loads(module.read_text(encoding="utf-8"))["displayName"]), encoding="utf-8")
        print(filename.relative_to(ROOT).as_posix())
        return 0
    for module in modules:
        validate_supported_build(module)
    print("supported_builds_ok")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ModuleInventoryError, OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        raise SystemExit(2) from error
