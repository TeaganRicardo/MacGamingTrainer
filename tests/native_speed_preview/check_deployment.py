"""Check the actual signed preview, its Xcode project and every sealed resource."""

import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

preview = Path(__file__).resolve().parent
REPO = preview.parents[1]
staged = Path(sys.argv[1])
scenarios = json.loads((preview / "fixture_scenarios.json").read_text())
assert len(scenarios) == 3 and len({row["module"] for row in scenarios}) == 3
paths = (staged / "FixturePaths.swift").read_text()
nonces = dict(re.findall(r'"([a-z0-9_-]+:(?:en|zh-CN))": "([A-F0-9-]{36})"', paths))
assert set(nonces) == {f"{scenario['id']}:{locale}" for scenario in scenarios for locale in ("en", "zh-CN")}
assert len(set(nonces.values())) == 6
for key, nonce in nonces.items():
    home = staged / "peers" / key.split(":")[0] / f"home-{nonce}"
    assert home.is_dir() and not any(home.iterdir()), home
floors = [json.loads((REPO / "app.json").read_text())["minimumMacOS"]]
for scenario in scenarios:
    module = REPO / "Modules" / scenario["module"]
    actual = json.loads((module / "module.json").read_bytes())
    floor = (actual.get("frontend") or actual.get("buildRequirements", {})).get("minimumMacOS", "26.0")
    floors.append(floor)
    folder = staged / "peers" / scenario["id"]
    source, pack = folder / "source", folder / "pack"
    declaration = json.loads((source / "module.json").read_bytes())
    assert "frontend" not in declaration and declaration["buildRequirements"]["minimumMacOS"] == floor
    assert declaration["hostCapabilities"]["workbench"] == actual["hostCapabilities"]["workbench"]
    assert (source / "commands.json").read_bytes() == (module / actual["commandContract"]["metadata"]).read_bytes()
    assert json.loads((pack / "preview-seed.json").read_bytes()) == scenario
    expected = {"preview-seed.json"}
    for resource in actual["appResources"]:
        relative = resource["source"]
        if relative.startswith("@supportedBuild/"):
            relative = actual["supportedBuild"]["referenceDirectory"] + "/" + relative.removeprefix("@supportedBuild/")
        src = module / relative
        dest = resource["destination"]
        expected.add(dest)
        if src.is_dir():
            for asset in src.rglob("*"):
                if asset.is_file():
                    assert (pack / dest / asset.relative_to(src)).read_bytes() == asset.read_bytes()
        else:
            assert (pack / dest).read_bytes() == src.read_bytes()
    assert {entry["destination"] for entry in declaration["appResources"]} == expected
    worker = pack / "worker/preview-worker"
    assert worker.is_file() and worker.stat().st_mode & 0o111
    subprocess.run(["codesign", "--verify", "--strict", worker], check=True)
    sealed = json.loads((pack / "pack.json").read_bytes())
    assert sealed["id"] == scenario["module"] and sealed["worker"]["path"] == "worker/preview-worker"
    assert sealed["capabilities"]["workbench"] == actual["hostCapabilities"]["workbench"]
    assert not sealed["capabilities"]["recoversLostOutcomes"]

minimum = max(floors, key=lambda value: tuple(map(int, value.split("."))))
plist = plistlib.loads((staged / "WorkbenchPreview.app/Contents/Info.plist").read_bytes())
project = (staged / "NativeSpeedPreview.xcodeproj/project.pbxproj").read_text()
assert plist["LSMinimumSystemVersion"] == minimum
assert re.findall(r'MACOSX_DEPLOYMENT_TARGET = "([^"]+)"', project) == [minimum] * 3
assert "__MGT_PREVIEW_MINIMUM_MACOS__" not in project
binary = staged / "WorkbenchPreview.app/Contents/MacOS/WorkbenchPreview"
commands = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
versions = re.findall(r"\bminos\s+([0-9.]+)", commands)
assert versions and all(v.split(".")[:2] == minimum.split(".")[:2] for v in versions), commands
assert not (staged / "WorkbenchPreview.app/Contents/Resources/Modules").exists()
print("native_preview_deployment_ok", minimum, "three sealed native peers and six private homes")
