#!/usr/bin/env python3
"""Build a foreground, game-free app from the normal SwiftUI fixture modules."""
import ast
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from manifest_contract import HOST_PROTOCOL_VERSION
from swiftpm_offline_fixture import build_offline_fixture

HOSTS = json.loads(Path(__file__).with_name("fixture_scenarios.json").read_text())


def embedded_worker(path):
    for node in ast.parse(path.read_text(encoding="utf-8")).body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "WORKER" for t in node.targets):
            return ast.literal_eval(node.value)
    raise ValueError(f"{path} has no reusable WORKER string")


def substitute_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Cannot set the initial fixture value: {old!r}")
    return text.replace(old, new)


def stage_peers(directory):
    directory.mkdir()
    for scenario in HOSTS:
        module = ROOT / "Modules" / scenario["module"]
        path = module / "tests" / scenario["worker"]
        protocol = json.loads((module / "module.json").read_text())["protocolVersion"]
        folder = directory / scenario["id"]
        folder.mkdir()
        text = embedded_worker(path) if scenario.get("embedded", True) else path.read_text()
        for original, replacement in scenario.get("seeds", []):
            text = substitute_once(text, original, replacement)
        host_token, module_token = scenario["protocolTokens"]
        if host_token not in text or module_token not in text:
            raise ValueError(f"{path}: reusable worker protocol placeholders disappeared")
        text = text.replace(host_token, str(HOST_PROTOCOL_VERSION)).replace(module_token, str(protocol))
        for name, value in scenario.get("files", {}).items():
            (folder / name).write_text(json.dumps(value), encoding="utf-8")
        (folder / "worker.py").write_text(text, encoding="utf-8")


def prepare(work):
    stage_peers(work / "peers")
    app = work / "WorkbenchPreview.app" / "Contents"
    resources = app / "Resources"
    resources.mkdir(parents=True)
    executable = app / "MacOS" / "WorkbenchPreview"
    executable.parent.mkdir()
    games = sorted({scenario["module"] for scenario in HOSTS})
    for locale in ("en", "zh-CN"):
        loc = f"{locale}.lproj"
        (resources / loc).mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / loc / "Host.strings", resources / loc)
    for game in games:
        target = resources / "Modules" / game
        target.mkdir(parents=True)
        for locale in (ROOT / "Modules" / game / "frontend/Presentation/Localization").glob("*.json"):
            shutil.copy2(locale, target)
    with (app / "Info.plist").open("wb") as info:
        plistlib.dump({"CFBundleExecutable": executable.name, "CFBundleIdentifier": "org.mgt.fixture.WorkbenchPreview",
                       "CFBundleName": "Workbench Speed Preview", "CFBundlePackageType": "APPL",
                       "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "LSMinimumSystemVersion": "27.0",
                       "NSPrincipalClass": "NSApplication"}, info)
    staging = work / "staged-workbench"
    staging.mkdir()
    # The shared compiler stages game data alongside its binary for ordinary
    # CLI fixtures. A signed .app may only keep executable code in MacOS/.
    test_binary = staging / executable.name
    build_offline_fixture("native_speed_preview", games=games, output=test_binary, harness_sources=[
        ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
        Path(__file__).with_name("HostedSpeedPreview.swift"),
        Path(__file__).with_name("WorkbenchPreviewHost.swift"),
    ])
    shutil.copy2(test_binary, executable)
    if (staging / "Modules").is_dir():
        shutil.copytree(staging / "Modules", resources / "Modules", dirs_exist_ok=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app.parent)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", str(app.parent)], check=True)


if __name__ == "__main__":
    prepare(Path(sys.argv[1]).resolve())
