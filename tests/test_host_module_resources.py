"""Packaging contract for per-module resource namespacing."""
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))

import product_support
from module_support import ManifestError


def test_per_module_app_resource_namespacing() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-module-resources-ns-") as tmp:
        root = Path(tmp)
        for mod_id, dest in (("alpha", "Shared.json"), ("beta", "shared.json")):
            mod_dir = root / "Modules" / mod_id
            frontend_dir = mod_dir / "frontend"
            frontend_dir.mkdir(parents=True)
            (frontend_dir / "Module.swift").write_text("// stub\n", encoding="utf-8")
            res = mod_dir / "resource.json"
            res.write_text("{}\n", encoding="utf-8")
            (mod_dir / "commands.json").write_text(json.dumps([{"name": mod_id}]), encoding="utf-8")
            (mod_dir / "module.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "id": mod_id,
                        "displayName": mod_id.capitalize(),
                        "packVersion": "1.0.0",
                        "protocolVersion": 1,
                        "buildRequirements": {"swiftWorker": True},
                        "frontend": {
                            "sourceDirectory": "frontend",
                            "swiftModule": mod_id.capitalize(),
                            "moduleType": f"{mod_id.capitalize()}Module",
                            "architectures": ["arm64"],
                            "minimumMacOS": "26.0",
                        },
                        "targetApplication": {
                            "processName": mod_id.capitalize(),
                            "bundleIdentifier": f"com.example.{mod_id}",
                        },
                        "appResources": [
                            {"source": "resource.json", "destination": dest},
                            {"source": "commands.json", "destination": "commands.json"},
                        ],
                    }
                ),
                encoding="utf-8",
            )
        (root / "app.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "app": {"bundleIdentifier": "com.example.test", "displayName": "TestApp"},
                    "architectures": ["arm64"],
                    "minimumMacOS": "26.0",
                    "modules": ["alpha", "beta"],
                }
            ),
            encoding="utf-8",
        )
        (root / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "TestApp"}))
        shutil.copytree(ROOT / "Tools", root / "Tools")
        shutil.copytree(ROOT / "Resources/Localization", root / "Resources/Localization")
        result = subprocess.run(
            [sys.executable, str(root / "Tools/product_support.py"), "all"],
            cwd=root,
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0, result.stdout + result.stderr
        normalized = json.loads(result.stdout)
        assert normalized["swiftWorkerIDs"] == ["alpha", "beta"] and normalized["pythonModuleIDs"] == []
        destinations = [item["destination"] for item in normalized["appResources"]]
        assert destinations == [
            "Modules/alpha/Shared.json", "Modules/alpha/commands.json",
            "Modules/beta/shared.json", "Modules/beta/commands.json",
        ], destinations

        selected = subprocess.run(
            [sys.executable, str(root / "Tools/product_support.py"), "alpha"],
            cwd=root, capture_output=True, text=True, check=True,
        )
        from package_app import stage_runtime

        resources = root / "Alpha.app/Contents/Resources"
        stage_runtime(json.loads(selected.stdout), root, resources)
        assert (resources / "Modules/alpha/commands.json").read_bytes() == (root / "Modules/alpha/commands.json").read_bytes()
        assert not (resources / "Modules/beta/commands.json").exists()
        assert not (resources / "Backend").exists()

        # Intra-module case-insensitive collision must still fail.
        dup_manifest = root / "Modules/alpha/module.json"
        dup_data = json.loads(dup_manifest.read_text(encoding="utf-8"))
        dup_data["appResources"].append(
            {"source": "resource.json", "destination": "shared.json"}
        )
        dup_manifest.write_text(json.dumps(dup_data), encoding="utf-8")
        dup_result = subprocess.run(
            [sys.executable, str(root / "Tools/product_support.py"), "all"],
            cwd=root,
            capture_output=True,
            text=True,
        )
        assert dup_result.returncode != 0, dup_result.stdout + dup_result.stderr
        assert "appResources has duplicate destination" in dup_result.stderr, dup_result.stderr


if __name__ == "__main__":
    test_per_module_app_resource_namespacing()
    print("host_module_resources_ok")
