"""Compare an installed Steam copy with the module's offline reference. No game launch."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import sys

MODULE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(MODULE.parents[1] / "Tools"))

from macho_uuid import macho_slice_uuid
from supported_build import validate_supported_build


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def steam_fields(manifest: Path) -> dict[str, str]:
    # Steam also records a pending TargetBuildID and nested depot/DLC data.
    # Read only the AppState scalars before the first nested section.
    header = manifest.read_text(encoding="utf-8-sig").split("{", 2)
    if len(header) < 2 or header[0].strip() != '"AppState"':
        raise ValueError("Missing Steam AppState")
    rows = re.findall(r'^\s*"(appid|installdir|buildid|TargetBuildID)"\s+"([^"]+)"\s*$', header[1], re.M)
    fields = dict(rows)
    if len(rows) != len(fields) or not {"appid", "installdir", "buildid"} <= fields.keys():
        raise ValueError("Missing or ambiguous Steam installation fields")
    name = fields["installdir"]
    if name in (".", "..") or Path(name).name != name or "\\" in name:
        raise ValueError("Invalid Steam installation directory")
    return fields


def inspect(steamapps: Path, module: Path = MODULE) -> dict:
    manifest = module / "module.json"
    declaration = json.loads(manifest.read_text(encoding="utf-8"))
    build = validate_supported_build(manifest)
    target = declaration["targetApplication"]
    app_id = declaration["steamAppId"]
    fields = steam_fields(steamapps / f"appmanifest_{app_id}.acf")
    if fields["appid"] != app_id:
        raise ValueError("Wrong Steam application")
    contents = steamapps / "common" / fields["installdir"] / "DaveTheDiver.app/Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    executable = contents / "MacOS" / target["processName"]
    evidence = module / build["referenceDirectory"] / "installed_source_hashes.json"
    files = json.loads(evidence.read_text(encoding="utf-8"))["files"]
    expected = {
        "steamBuildID": build["steamBuildID"],
        "buildVersion": build["buildVersion"],
        "bundleIdentifier": target["bundleIdentifier"],
        "processName": target["processName"],
        "uuid": build["uuid"],
        "originalExecutableSHA256": build["originalExecutableSHA256"],
        **files,
    }
    actual = {
        "steamBuildID": fields["buildid"],
        "buildVersion": info["CFBundleShortVersionString"],
        "bundleIdentifier": info["CFBundleIdentifier"],
        "processName": info["CFBundleExecutable"],
        "uuid": macho_slice_uuid(executable, architecture=build["architecture"], require_filetype=2),
        "originalExecutableSHA256": sha256(executable),
        **{name: sha256(contents / name) for name in files},
    }
    pending = fields.get("TargetBuildID")
    return {
        "installed": actual,
        "pendingSteamBuildID": pending if pending not in (fields["buildid"], "0") else None,
        "differences": [key for key in expected if actual[key] != expected[key]],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--steamapps", type=Path, default=Path.home() / "Library/Application Support/Steam/steamapps")
    args = parser.parse_args()
    try:
        report = inspect(args.steamapps)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        print(f"Cannot compare installation: {error}", file=sys.stderr)
        return 2
    print(json.dumps(report, indent=2))
    return int(bool(report["differences"]))


if __name__ == "__main__":
    raise SystemExit(main())
