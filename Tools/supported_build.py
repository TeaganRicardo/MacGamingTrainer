#!/usr/bin/env python3
"""Developer and fixture adapter for the compiled supported-build contract."""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from manifest_contract import native_query, resolved_resource_source as resolved_resource_source
from module_inventory import ModuleInventoryError, discover_module_manifests, find_module_manifest

ROOT = Path(__file__).resolve().parents[1]


def supported_reference_directory(game_id: str, *, root: Path = ROOT) -> Path:
    manifest = find_module_manifest(game_id, root=root)
    return Path(json.loads(native_query("supported-reference-directory", manifest))["path"]).resolve()


def native_header(build: dict, *, game_name: str) -> str:
    return native_query("supported-build-header", payload={"supportedBuild": build, "displayName": game_name})


def validate_supported_build(module: Path, *, verify_generated: bool = True) -> dict | None:
    options = [] if verify_generated else ["--allow-stale-header"]
    return json.loads(native_query("supported-build", module.resolve(), *options))["supportedBuild"]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-native-header", metavar="MODULE_ID")
    args = parser.parse_args()
    manifests = discover_module_manifests(ROOT)
    if args.write_native_header:
        module = manifests.get(args.write_native_header)
        if module is None:
            parser.error("module manifest not found")
        build = validate_supported_build(module, verify_generated=False)
        if not build or "nativeUUIDHeader" not in build:
            parser.error("module does not declare a generated native UUID header")
        filename = module.parent / build["nativeUUIDHeader"]
        filename.write_text(native_header(build, game_name=json.loads(module.read_text())["displayName"]), encoding="utf-8")
        print(filename.relative_to(ROOT).as_posix())
        return 0
    for module in manifests.values():
        validate_supported_build(module)
    print("supported_builds_ok")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ModuleInventoryError, OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        raise SystemExit(2) from error
