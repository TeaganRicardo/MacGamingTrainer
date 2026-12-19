"""Compile the App catalog, optionally reusing its outputs within one CI job."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile


def compile_app_assets(
    actool: Path, catalog: Path, resources: Path, info: Path, sdk: Path,
    minimum: str, accent: str, cache: Path | None,
) -> None:
    settings = [
        "--platform", "macosx",
        "--minimum-deployment-target", minimum,
        "--accent-color", accent,
    ]

    def validate(compiled: Path, plist: Path) -> None:
        if not (compiled / "Assets.car").is_file():
            raise ValueError("Asset catalog compilation produced no Assets.car.")
        if plistlib.loads(plist.read_bytes()).get("NSAccentColorName") != accent:
            raise ValueError("Asset catalog compilation did not declare the application accent color.")

    def compile_to(compiled: Path, plist: Path) -> None:
        subprocess.run(
            [actool, catalog, "--compile", compiled, *settings, "--output-partial-info-plist", plist,
             "--errors", "--warnings", "--output-format", "human-readable-text"],
            env={**os.environ, "SDKROOT": str(sdk)}, check=True,
        )
        validate(compiled, plist)

    if cache is None:
        compile_to(resources, info)
        return

    # The cache is private to the serial App build step, not saved across jobs.
    # Only temporary input/output roots may differ between otherwise equal calls.
    inputs = [
        (path.relative_to(catalog).as_posix(), hashlib.sha256(path.read_bytes()).hexdigest())
        for path in sorted(catalog.rglob("*")) if path.is_file()
    ]
    key = hashlib.sha256(json.dumps([
        catalog.name, str(actool.resolve()), str(sdk.resolve()), settings, inputs,
    ]).encode()).hexdigest()
    cache.mkdir(parents=True, exist_ok=True)
    entry = cache / key
    hit = entry.is_dir()
    if not hit:
        with tempfile.TemporaryDirectory(prefix=".asset-", dir=cache) as staging:
            staged = Path(staging) / "entry"
            outputs = staged / "resources"
            outputs.mkdir(parents=True)
            compile_to(outputs, staged / "info.plist")
            staged.rename(entry)
    compiled, plist = entry / "resources", entry / "info.plist"
    validate(compiled, plist)
    shutil.copytree(compiled, resources, dirs_exist_ok=True)
    shutil.copy2(plist, info)
    print(f"MGT_APP_ASSET_CACHE {'hit' if hit else 'miss'}", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("actool", "catalog", "resources", "info", "sdk"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("minimum")
    parser.add_argument("accent")
    args = parser.parse_args()
    cache = os.environ.get("MGT_BUILD_APP_ASSET_CACHE_DIR")
    compile_app_assets(args.actool, args.catalog, args.resources, args.info, args.sdk,
                       args.minimum, args.accent, Path(cache) if cache else None)


if __name__ == "__main__":
    main()
