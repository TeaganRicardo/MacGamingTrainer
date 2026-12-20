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
from swift_test_compiler import compile_swift_test

HOSTS = {
    "hades": ("hades", "test_hades_frontend.py"),
    "hades2": ("hades2", "test_hades2_workbench_percent_ui.py"),
    "hades2-positive": ("hades2", "test_hades2_workbench_percent_ui.py"),
    "hades2-wide": ("hades2", "test_hades2_workbench_percent_ui.py"),
    "hades2-limit": ("hades2", "test_hades2_workbench_percent_ui.py"),
    "deadcells": ("deadcells", "fixtures/OfflineWorkbenchPercentPeer.py"),
    "dave": ("dave_the_diver", "test_dave_the_diver_workbench.py"),
}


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
    for scenario, (game, fixture) in HOSTS.items():
        module = ROOT / "Modules" / game
        path = module / "tests" / fixture
        protocol = json.loads((module / "module.json").read_text())["protocolVersion"]
        folder = directory / scenario
        folder.mkdir()
        if game == "deadcells":
            text = path.read_text()
            text = substitute_once(text, 'initial = {"gameSpeed": 1.0', 'initial = {"gameSpeed": 0.25')
            text = text.replace("int(os.environ['MGT_FIXTURE_HOST_PROTOCOL'])", str(HOST_PROTOCOL_VERSION))
            text = text.replace("int(os.environ['MGT_FIXTURE_MODULE_PROTOCOL'])", str(protocol))
        else:
            text = embedded_worker(path)
            if game == "hades":
                text = text.replace("HOST_PROTOCOL_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(protocol))
                state = {
                    "connected": True, "scene": "run", "pid": 42, "target": {"heroId": "run:fixture"},
                    "heroReady": True, "resourcesReady": True, "status": "ready",
                    "features": {"gameSpeed": {"desired": 8.0, "actual": 8.0, "active": True}},
                }
                (folder / "state.json").write_text(json.dumps(state))
                (folder / "catalog.json").write_text('{"catalog":[],"resourceCatalog":[]}')
            elif game == "hades2":
                value = {"hades2": "3.75", "hades2-positive": "3.75",
                         "hades2-wide": "99.9999", "hades2-limit": "100.0"}[scenario]
                speed = "1.125" if scenario == "hades2-positive" else "0.0"
                text = substitute_once(text, '"gameSpeed": 1.0, "damageMultiplier": 3.75',
                                       f'"gameSpeed": {speed}, "damageMultiplier": {value}')
            text = (text.replace("__HOST__", str(HOST_PROTOCOL_VERSION))
                        .replace("__MODULE_PROTOCOL__", str(protocol)).replace("__MODULE__", str(protocol)))
        (folder / "worker.py").write_text(text, encoding="utf-8")


def prepare(work):
    stage_peers(work / "peers")
    app = work / "WorkbenchSpeech.app" / "Contents"
    resources = app / "Resources"
    resources.mkdir(parents=True)
    executable = app / "MacOS" / "WorkbenchSpeech"
    executable.parent.mkdir()
    games = sorted({game for game, _ in HOSTS.values()})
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
        plistlib.dump({"CFBundleExecutable": executable.name, "CFBundleIdentifier": "org.mgt.fixture.WorkbenchSpeech",
                       "CFBundleName": "Workbench Speech", "CFBundlePackageType": "APPL",
                       "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "LSMinimumSystemVersion": "27.0",
                       "NSPrincipalClass": "NSApplication"}, info)
    staging = work / "staged-workbench"
    staging.mkdir()
    # The shared compiler stages game data alongside its binary for ordinary
    # CLI fixtures. A signed .app may only keep executable code in MacOS/.
    test_binary = staging / executable.name
    compile_swift_test(games=games, output=test_binary, harness_sources=[
        ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        Path(__file__).with_name("WorkbenchSpeechHost.swift"),
    ])
    shutil.copy2(test_binary, executable)
    if (staging / "Modules").is_dir():
        shutil.copytree(staging / "Modules", resources / "Modules", dirs_exist_ok=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app.parent)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", str(app.parent)], check=True)


if __name__ == "__main__":
    prepare(Path(sys.argv[1]).resolve())
