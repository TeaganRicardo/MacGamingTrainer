"""Resolve synthetic Steam libraries through Python and Swift without an installed game."""

MGT_PLATFORM = "macos"

import json
from pathlib import Path
import plistlib
import sys
import tempfile

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
from core.steam_install import read_acf, resolve_steam_bundle_install

HARNESS = r'''
import Foundation
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let cases = try JSONSerialization.jsonObject(with: data) as! [[String: String]]
let output = cases.map { row -> [String: Any] in
    let result = SteamBundleInstall.resolve(
        home: URL(fileURLWithPath: row["home"]!), appID: row["steam_app_id"]!,
        directory: row["app_dirname"]!, appName: row["app_name"]!, executableName: row["executable_name"]!,
        bundleID: row["bundle_identifier"], selectedBundle: row["located_bundle"].map { URL(fileURLWithPath: $0) },
        selectedExecutable: row["located_executable"].map { URL(fileURLWithPath: $0) })
    return ["paths": [result.bundle.path, result.executable.path, result.manifest.path],
            "metadata": SteamBundleInstall.metadata(at: result.manifest)]
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
'''


def app(parent, dirname="Default", *, identity="example.game"):
    bundle = parent / "common" / dirname / "Example.app"
    binary = bundle / "Contents/MacOS/Example"
    binary.parent.mkdir(parents=True)
    binary.write_bytes(b"synthetic")
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": identity, "CFBundleExecutable": "Example",
    }))
    return bundle


def manifest(parent, folder="Default"):
    parent.mkdir(parents=True, exist_ok=True)
    (parent / "appmanifest_42.acf").write_text(
        '// synthetic data\n"AppState" { "InstallDir" "' + folder +
        '" buildId "12" nested { key "a\\tb\\nc\\r\\"d" } }'
    )


with tempfile.TemporaryDirectory(prefix="mgt-bundle-install-") as folder:
    root = Path(folder)
    requests, expected = [], []

    def compare(home, **changes):
        params = dict(home=home, steam_app_id="42", app_dirname="Default", app_name="Example.app",
                      executable_name="Example", bundle_identifier="example.game")
        params.update(changes)
        paths = resolve_steam_bundle_install(**params)
        requests.append({key: str(value) for key, value in params.items() if value is not None})
        expected.append({"paths": list(map(str, paths)), "metadata": read_acf(paths[2])})

    compare(root / "absent")
    for mode in ("normal", "missing", "symlink-bundle", "symlink-info", "symlink-exe", "wrong",
                 "corrupt", "exe-only", "fallback", "legacy", "casing", "stale", "first-acf"):
        home = root / mode
        steam = home / "Library/Application Support/Steam"
        other = home / "other"
        library = home / '收藏 "games"'
        index = steam / ("config" if mode == "legacy" else "steamapps") / "libraryfolders.vdf"
        index.parent.mkdir(parents=True)
        old = f'0 "{other}" 1 {json.dumps(str(library), ensure_ascii=False)}'
        modern = f'0 {{ path "{other}" }} 1 {{ PATH {json.dumps(str(library), ensure_ascii=False)} APPs {{ 42 1 }} }}'
        index.write_text('"LibraryFolders" {\n // ignored\n' + (old if mode == "legacy" else modern) + '\n}')
        other_apps = other / "steamapps"
        if mode not in ("first-acf", "legacy"):
            app(other_apps)
        manifest(other_apps)
        apps = library / ("SteamApps" if mode == "casing" else "steamapps")
        manifest(apps, "Custom Game")
        if mode not in ("missing", "first-acf"):
            target = app(apps, "Default" if mode == "stale" else "Custom Game",
                         identity="other" if mode in ("wrong", "exe-only") else "example.game")
            if mode.startswith("symlink-"):
                item = {"symlink-bundle": target, "symlink-info": target / "Contents/Info.plist",
                        "symlink-exe": target / "Contents/MacOS/Example"}[mode]
                item.symlink_to(item.rename(item.with_name("original")))
            if mode == "corrupt":
                (target / "Contents/Info.plist").write_bytes(b"not a plist")
        compare(home, bundle_identifier=None if mode == "exe-only" else "example.game")
        if mode == "normal":
            selected = other_apps / "common/Default/Example.app"
            compare(home, located_bundle=selected)
            compare(home, located_executable=selected / "Contents/MacOS/Alternate")
            compare(home, located_executable=home / "unrelated")
            compare(home, located_bundle=home / "moved/Example.app")
            compare(home, located_bundle=home / "file/common/Example.app")
            compare(home, located_bundle=home / "file/common/Elsewhere/Example.app")
            compare(home, located_bundle=selected, located_executable=target / "Contents/MacOS/Example")
        elif mode == "fallback":
            alias = home / "alias.app"
            alias.symlink_to(target)
            compare(home, located_bundle=alias)

    source, binary, inputs = root / "main.swift", root / "resolver", root / "cases.json"
    inputs.write_text(json.dumps(requests))
    source.write_text(HARNESS)
    compile_swift_test(modules=[], flags=("-swift-version", "6"), output=binary, harness_sources=[
        ROOT / "Sources/Backend/State/SteamBundleInstall.swift", source,
    ])
    result = launch_fixture([binary, inputs], journey="native.swift_steam_install",
                            budgets={"native.swift_steam_install": 15.0}, capture_output=True, check=True)
    for case, actual, wanted in zip(requests, json.loads(result.stdout), expected, strict=True):
        assert actual == wanted, (case, actual, wanted)
    print(f"Swift Steam library/selection cases matched: {len(requests)}")
