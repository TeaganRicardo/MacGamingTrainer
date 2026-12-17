"""Static module fixture isolation and explicit source paths."""

import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
from unittest import TestCase
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]

with tempfile.TemporaryDirectory(prefix="mgt-passive-module-helpers-") as directory:
    checkout = Path(directory)
    for relative in ("tests/module_contract_helpers.py", "Tools/module_inventory.py"):
        target = checkout / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / relative, target)

    frontend = checkout / "Modules/fixture/frontend"
    frontend.mkdir(parents=True)
    (frontend.parent / "module.json").write_text('{"id":"fixture"}', encoding="utf-8")
    (frontend / "Example.swift").write_text('let title = "fixture.title"\n', encoding="utf-8")
    probe = """
from pathlib import Path
import sys

root = Path.cwd()
sys.path.insert(0, str(root / "tests"))
from module_contract_helpers import check_single_module_production_isolation, verify_source_keys

assert not (root / "Backend").exists()
assert not check_single_module_production_isolation(root, "fixture")
source = root / "Modules/fixture/frontend/Example.swift"
verify_source_keys([source], {"fixture": {"en": {"fixture.title": "Example"}}})
source.write_text('@AppStorage("sharedName") var name = ""\\n', encoding="utf-8")
[error] = check_single_module_production_isolation(root, "fixture")
assert "must not use @AppStorage directly" in error, error
assert not any(name.split(".")[0] in {"core", "debugger", "games"} for name in sys.modules)
"""
    subprocess.run([sys.executable, "-I", "-S", "-B", "-c", probe], cwd=checkout, check=True)

def test_layout_uses_resources_from_the_requested_root() -> None:
    from module_contract_helpers import check_module_layout
    import module_support

    with tempfile.TemporaryDirectory(prefix="mgt-module-layout-") as directory:
        default = Path(directory).resolve() / "default"
        selected = default.with_name("selected")
        for root, resource in ((default, "default.json"), (selected, "selected.json")):
            module = root / "Modules/fixture"
            for folder in ("backend", "frontend", "native", "evidence"):
                (module / folder).mkdir(parents=True)
            for file in ("backend/__init__.py", "backend/trainer-entitlements.plist",
                         "native/SupportedBuildIdentity.h", "native/CommandMailbox.c"):
                (module / file).touch()
            (module / resource).write_text("{}", encoding="utf-8")
            (root / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "FixtureApp"}))
            (module / "module.json").write_text(json.dumps({
                "schemaVersion": 1,
                "id": "fixture",
                "displayName": "Fixture",
                "protocolVersion": 1,
                "backend": {"adapter": "games.fixture.adapter:Adapter", "sourceDirectory": "backend"},
                "targetApplication": {"processName": "Fixture", "bundleIdentifier": "example.fixture"},
                "frontend": {"sourceDirectory": "frontend", "swiftModule": "Fixture",
                             "moduleType": "FixtureModule", "minimumMacOS": "26.0"},
                "buildRequirements": {"entitlements": "backend/trainer-entitlements.plist"},
                "supportedBuild": {"architecture": "arm64", "uuid": "00000000-0000-0000-0000-000000000001",
                                   "originalExecutableSHA256": "a" * 64, "referenceDirectory": "evidence",
                                   "buildVersion": "1"},
                "appResources": [{"source": resource, "destination": "catalog.json"}],
            }), encoding="utf-8")

        with patch.object(module_support, "ROOT", default):
            check_module_layout("fixture", expected_swift_module="Fixture", expected_lua=(), root=selected)
            (selected / "Modules/fixture/selected.json").unlink()
            with TestCase().assertRaisesRegex(AssertionError, "selected.json"):
                check_module_layout("fixture", expected_swift_module="Fixture", expected_lua=(), root=selected)


test_layout_uses_resources_from_the_requested_root()
print("passive_module_contract_helpers_ok")
