#!/usr/bin/env python3
"""Single supported-game-build contract for module.json, symbols and native headers."""
from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
_HEADER_KEY = "nativeUUIDHeader"
_REFERENCE_TOKEN = "@supportedBuild/"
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


def resolved_resource_source(value: str, build: dict | None) -> str:
    if not isinstance(value, str):
        raise ValueError("appResources source must be a string")
    if not value.startswith(_REFERENCE_TOKEN):
        return value
    if build is None:
        raise ValueError("appResources references supportedBuild without a declaration")
    relative = value[len(_REFERENCE_TOKEN):]
    if not relative or relative.startswith("/") or ".." in Path(relative).parts or "\\" in relative:
        raise ValueError("appResources supportedBuild reference is not contained")
    return build["referenceDirectory"].rstrip("/") + "/" + relative


def supported_reference_directory(game_id: str, *, root: Path = ROOT) -> Path:
    """Directory of the reference snapshot for the game's declared supported build."""
    declaration = json.loads((root / "Backend/games" / game_id / "module.json").read_text(encoding="utf-8"))
    return root / declaration["supportedBuild"]["referenceDirectory"]


def native_header(build: dict, *, game_name: str) -> str:
    if not isinstance(game_name, str) or not game_name or '"' in game_name or chr(92) in game_name:
        raise ValueError("native header game display name is invalid")
    raw = bytes.fromhex(build["uuid"].replace("-", ""))
    if "bundleVersion" in build:
        version = "1." + build["bundleVersion"]
    elif "contentBuildInfo" in build:
        version = build["contentBuildInfo"]
    else:
        version = build["buildVersion"]
    identity = f"{game_name} {version} {build['architecture']}"
    return (
        "/* GENERATED FROM module.json supportedBuild; regenerate with Tools/supported_build.py. */\n"
        "#ifndef MGT_SUPPORTED_BUILD_IDENTITY_H\n"
        "#define MGT_SUPPORTED_BUILD_IDENTITY_H\n"
        "#define MGT_SUPPORTED_GAME_UUID_BYTES "
        + ", ".join(f"0x{byte:02x}" for byte in raw) + "\n"
        + '#define MGT_SUPPORTED_GAME_DESCRIPTION "' + identity + '"\n'
        + "#endif\n"
    )


def validate_supported_build(module: Path, *, root: Path = ROOT, verify_generated: bool = True) -> dict | None:
    """Validate game-owned build identity without adding fields to Core's runtime manifest."""
    raw = json.loads(module.read_text(encoding="utf-8"))
    game_id = raw["id"]
    build = raw.get("supportedBuild")
    symbols_path = module.parent / "symbols.json"
    if build is None:
        if symbols_path.exists():
            raise ValueError(f"{game_id}: native symbols require supportedBuild")
        return None
    if not isinstance(build, dict) or not _REQUIRED <= build.keys() or build.keys() - (_REQUIRED | _OPTIONAL):
        raise ValueError(f"{game_id}: supportedBuild has missing or unknown fields")
    if build["architecture"] not in ("arm64", "x86_64") or not isinstance(build["uuid"], str) or not _UUID.fullmatch(build["uuid"]):
        raise ValueError(f"{game_id}: supportedBuild architecture/UUID is invalid")
    steam_app_id = raw.get("steamAppId")
    if steam_app_id is not None and "steamBuildID" not in build:
        raise ValueError(f"{game_id}: supportedBuild requires steamBuildID when steamAppId is declared")
    if "steamBuildID" in build:
        if not isinstance(build["steamBuildID"], str) or not _DECIMAL.fullmatch(build["steamBuildID"]):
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
    reference = build["referenceDirectory"]
    prefix = f"docs/reference/{game_id}"
    if not isinstance(reference, str) or not (reference == prefix or reference.startswith(prefix + "/")):
        raise ValueError(f"{game_id}: supportedBuild reference directory must be game-owned")
    parts = Path(reference)
    if parts.is_absolute() or ".." in parts.parts or "\\" in reference:
        raise ValueError(f"{game_id}: supportedBuild reference directory escapes the repository")
    resolved_root = root.resolve()
    directory = (root / parts).resolve()
    if not directory.is_dir() or resolved_root not in directory.parents:
        raise ValueError(f"{game_id}: supportedBuild reference directory is unavailable")

    if symbols_path.is_file():
        symbols = json.loads(symbols_path.read_text(encoding="utf-8"))
        for duplicate in ("uuid", "architecture", "steamBuildID", "bundleVersion", "contentBuildInfo", "buildVersion"):
            if duplicate in symbols:
                raise ValueError(f"{game_id}: {duplicate} duplicated in symbols.json")

    # A source-backed, generated native catalog belongs to the same supported
    # build image as its module; ordinary static catalogs have no such claim.
    catalog_path = module.parent / "catalog.json"
    if catalog_path.is_file():
        catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
        if isinstance(catalog, dict) and ("sourceEvidence" in catalog or "steamBuildID" in catalog):
            if "steamBuildID" not in build or catalog.get("steamBuildID") != build["steamBuildID"]:
                raise ValueError(f"{game_id}: source-backed catalog build differs from supportedBuild")

    terms = directory / "ui_terminology.json"
    if terms.is_file() and "bundleVersion" in build:
        target = json.loads(terms.read_text(encoding="utf-8")).get("target", {})
        if target.get("gameVersion") != "1." + build["bundleVersion"] or (
                "steamBuildID" in build and target.get("steamBuild") != build["steamBuildID"]):
            raise ValueError(f"{game_id}: terminology reference does not match supportedBuild")

    # Installed-source digests trusted by game code must be re-verified for
    # every supported image: a carried-forward file still names its old build.
    hashes = directory / _SOURCE_HASHES
    if hashes.is_file():
        data = json.loads(hashes.read_text(encoding="utf-8"))
        target = data.get("target") if isinstance(data, dict) else None
        expected_version = ("1." + build["bundleVersion"]) if "bundleVersion" in build else None
        if not isinstance(target, dict) or (
                "steamBuildID" in build and target.get("steamBuild") != build["steamBuildID"]) or (
                expected_version is not None and target.get("gameVersion") != expected_version):
            raise ValueError(f"{game_id}: installed source hashes do not match supportedBuild")
        # Owner/file/digest shape is validated by its runtime consumer
        # (`games.hades2.save_investigation`), whose test reads this snapshot.

    for item in raw.get("appResources", []):
        if not isinstance(item, dict) or not isinstance(item.get("source"), str):
            raise ValueError(f"{game_id}: invalid appResource declaration")
        source = resolved_resource_source(item["source"], build)
        if item["source"].startswith(_REFERENCE_TOKEN) and not (root / source).is_file():
            raise ValueError(f"{game_id}: supportedBuild app resource is missing from the reference directory")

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
    module_dir = ROOT / "Backend/games"
    modules = sorted(module_dir.glob("*/module.json"))
    if args.write_native_header:
        module = module_dir / args.write_native_header / "module.json"
        if module not in modules:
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
    raise SystemExit(main())
