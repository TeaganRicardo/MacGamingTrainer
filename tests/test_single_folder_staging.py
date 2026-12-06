"""A standalone source module works through the shipped build tools."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_project, stage_project, tool


def test_module_output_path_conflicts():
    with TemporaryDirectory(prefix="mgt-module-output-conflicts-") as temporary:
        checkout = Path(temporary) / "checkout"
        module = create_project(checkout)
        manifest_path = module / "module.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        backend = module / "runtime/python"
        backend.parent.mkdir()
        (module / "backend").rename(backend)
        manifest["backend"]["sourceDirectory"] = "runtime/python"
        (backend / "payload.json").write_text('{"backend":true}', encoding="utf-8")
        (backend / "caf\u00e9.json").write_text("{}", encoding="utf-8")
        (module / "frontend/resource-fixture.json").write_text('{"resource":true}', encoding="utf-8")
        manifest["nativeLibraries"] = [{
            "source": "native/CommandMailbox.c",
            "filename": "libFixture.dylib",
            "architectures": ["arm64"],
        }]
        original_resources = list(manifest["appResources"])
        for destination in (
            "runtime/python/payload.json",
            "RUNTIME/PYTHON/PAYLOAD.JSON",
            "runtime/python/cafe\u0301.json",
            "runtime",
            "runtime/python/payload.json/child",
            "module.json",
            "module.json/child",
            "native/libFixture.dylib",
            "native",
        ):
            manifest["appResources"] = [
                *original_resources,
                {"source": "frontend/resource-fixture.json", "destination": destination},
            ]
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            for script in ("validate_game_module.py", "product_support.py"):
                invalid = tool(checkout, script, MODULE_ID, check=False)
                assert invalid.returncode == 2 and "packaged module path conflict" in invalid.stderr, invalid
                assert repr(destination) in invalid.stderr, invalid.stderr

        # A directory alias must not be normalized away while leaving the
        # original (unshippable) declaration in module.json.
        (module / "backend_alias").symlink_to(backend, target_is_directory=True)
        for declaration in ("backend_alias", "RUNTIME/python"):
            manifest["backend"]["sourceDirectory"] = declaration
            manifest["appResources"] = original_resources
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert invalid.returncode == 2 and "backend.sourceDirectory" in invalid.stderr, invalid
        manifest["backend"]["sourceDirectory"] = "runtime/python"

        # Distinct filenames do not make differing directory spellings safe.
        for destination, message in (
            ("RUNTIME/python/unclaimed.json", "directory spelling conflict"),
            ("runtime/PYTHON/unclaimed.json", "directory spelling conflict"),
            ("__pycache__/fixture.json", "reserved packaged module path"),
            ("runtime/python/__PYCACHE__/fixture.json", "reserved packaged module path"),
            (".DS_Store", "reserved packaged module path"),
        ):
            manifest["appResources"] = [
                *original_resources,
                {"source": "frontend/resource-fixture.json", "destination": destination},
            ]
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert invalid.returncode == 2 and message in invalid.stderr, invalid

        # Sharing a directory is valid when no file destination overlaps.
        manifest["appResources"] = [
            *original_resources,
            {"source": "frontend/resource-fixture.json", "destination": "runtime/python/unclaimed.json"},
        ]
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        tool(checkout, "validate_game_module.py", MODULE_ID)
        resources = Path(temporary) / "Fixture.app/Contents/Resources"
        stage_project(checkout, resources)
        packaged = resources / "Modules" / MODULE_ID / "runtime/python"
        assert (packaged / "payload.json").read_text(encoding="utf-8") == '{"backend":true}'
        assert (packaged / "unclaimed.json").read_text(encoding="utf-8") == '{"resource":true}'


test_module_output_path_conflicts()

with TemporaryDirectory(prefix="mgt-single-folder-") as temporary:
    base = Path(temporary)
    checkout = base / "checkout"
    module = create_project(checkout)

    sys.path.insert(0, str(checkout / "Backend"))
    from core.module_manifest import GameModuleManifest

    source_manifest = GameModuleManifest.load(module / "module.json")
    for resource in source_manifest.app_resources:
        source_path = source_manifest.module_resource_path(resource.destination)
        assert source_path == (module / resource.source).resolve()
        assert source_path.is_file()

    def discover_ids():
        return subprocess.run(
            [
                sys.executable,
                "-B",
                "-c",
                "from module_inventory import discover_module_ids; print(','.join(discover_module_ids()))",
            ],
            cwd=checkout,
            env={**os.environ, "PYTHONPATH": str(checkout / "Tools")},
            text=True,
            capture_output=True,
        )

    old_manifest = checkout / "Backend/games/reference_fixture/module.json"
    old_manifest.parent.mkdir(parents=True)
    old_manifest.write_text("{}", encoding="utf-8")
    discovered = discover_ids()
    assert discovered.returncode == 0 and discovered.stdout.strip() == MODULE_ID, discovered
    old_manifest.unlink()

    misplaced = module / "extra/module.json"
    misplaced.parent.mkdir()
    misplaced.write_bytes((module / "module.json").read_bytes())
    invalid_layout = discover_ids()
    assert invalid_layout.returncode != 0 and "directly under" in invalid_layout.stderr, invalid_layout
    misplaced.unlink()

    tool(checkout, "generate_module_commands.py", "--check")

    manifest_path = module / "module.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest["frontend"]["swiftModule"] = "Trainercore"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
    assert invalid.returncode == 2 and "frontend.swiftModule" in invalid.stderr, invalid.stderr
    manifest["frontend"]["swiftModule"] = "ReferenceFixture"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")

    symbols = module / "backend/symbols.json"
    symbols.write_text("{}", encoding="utf-8")
    invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
    assert invalid.returncode == 2 and "native symbols require supportedBuild" in invalid.stderr, invalid.stderr
    manifest["supportedBuild"] = {
        "architecture": "arm64",
        "uuid": "00000000-0000-0000-0000-000000000001",
        "originalExecutableSHA256": "0" * 64,
        "buildVersion": "fixture",
        "referenceDirectory": "evidence/fixture",
    }
    evidence = module / "evidence/fixture"
    evidence.mkdir(parents=True)
    (evidence / "sample.json").write_text('{"fixture":true}', encoding="utf-8")
    manifest["appResources"].append({"source": "@supportedBuild/sample.json", "destination": "sample.json"})
    manifest["buildRequirements"]["entitlements"] = "backend/fixture-debug.plist"
    entitlement = module / "backend/fixture-debug.plist"
    entitlement.write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    tool(checkout, "supported_build.py")

    os.chmod(module / "backend", 0o750)
    os.chmod(module / "backend/adapter.py", 0o640)
    source_directory_mode = stat.S_IMODE((module / "backend").stat().st_mode)
    source_file_mode = stat.S_IMODE((module / "backend/adapter.py").stat().st_mode)
    if sys.platform == "darwin":
        for original in (
            module / "backend",
            module / "backend/adapter.py",
            module / "evidence/fixture/sample.json",
        ):
            subprocess.run(["/usr/bin/xattr", "-w", "org.mgt.fixture", "preserved", original], check=True)
    resources = base / "Fixture.app/Contents/Resources"
    stage_project(checkout, resources)
    # The App keeps the source module's shape: module.json beside its backend package.
    game = resources / "Modules" / MODULE_ID / "backend"
    assert (game.parent / "module.json").read_bytes() == manifest_path.read_bytes()
    assert not (game / entitlement.name).exists()
    assert (game / "symbols.json").is_file()
    assert stat.S_IMODE(game.stat().st_mode) == source_directory_mode
    assert stat.S_IMODE((game / "adapter.py").stat().st_mode) == source_file_mode
    if sys.platform == "darwin":
        for staged in (game, game / "adapter.py"):
            value = subprocess.check_output(["/usr/bin/xattr", "-p", "org.mgt.fixture", staged])
            assert value.strip() == b"preserved"
    sample = resources / "Modules" / MODULE_ID / "sample.json"
    assert sample.read_text(encoding="utf-8") == '{"fixture":true}'
    if sys.platform == "darwin":
        value = subprocess.check_output(["/usr/bin/xattr", "-p", "org.mgt.fixture", sample])
        assert value.strip() == b"preserved"
    tool(checkout, "generate_module_commands.py", "--check")

    outside_swift = checkout / "SourcePlaceholder.swift"
    outside_swift.write_text("// fixture", encoding="utf-8")
    (module / "frontend/LinkedPlaceholder.swift").symlink_to(outside_swift)
    generated = base / "generated"
    tool(checkout, "generate_game_binding.py", MODULE_ID, "--module-sources", generated)
    invalid = tool(
        checkout, "package_app.py", "prepare-swift-inputs",
        checkout / "reference-selection.json", checkout, generated, base / "lists", check=False,
    )
    assert invalid.returncode == 1 and "must be a file inside" in invalid.stderr, invalid.stderr

    outside = checkout / "test-placeholder.txt"
    outside.write_text("placeholder", encoding="utf-8")
    (module / "backend/linked-placeholder.txt").symlink_to(outside)
    invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
    assert invalid.returncode == 2 and "must not use a symlink" in invalid.stderr, invalid.stderr

def test_tracked_inputs_and_diagnostic_isolation():
    with TemporaryDirectory(prefix="mgt-tracked-inputs-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_project(checkout)
        malformed = checkout / "Modules/broken/module.json"
        malformed.parent.mkdir()
        malformed.write_text("{", encoding="utf-8")
        tool(checkout, "validate_game_module.py", MODULE_ID)
        assert tool(checkout, "validate_game_module.py", "--all", check=False).returncode == 2
        malformed.unlink()
        malformed.parent.rmdir()
        sibling = checkout / "Modules/other"
        shutil.copytree(module, sibling)
        sibling_path = sibling / "module.json"
        raw = json.loads(sibling_path.read_text())
        raw["id"] = "other"
        raw["displayName"] = "Other"
        raw["backend"]["adapter"] = "games.other.adapter:ReferenceFixtureAdapter"
        raw["app"] = {"displayName": "Other Diagnostic", "bundleIdentifier": "com.example.other"}
        raw["frontend"]["architectures"] = [[]]
        sibling_path.write_text(json.dumps(raw))
        tool(checkout, "validate_game_module.py", MODULE_ID)
        invalid = tool(checkout, "validate_game_module.py", "--all", check=False)
        assert invalid.returncode == 2 and "frontend.architectures" in invalid.stderr, invalid.stderr
        raw["app"]["bundleIdentifier"] = json.loads((module / "module.json").read_text())["app"]["bundleIdentifier"]
        sibling_path.write_text(json.dumps(raw))
        conflict = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert conflict.returncode == 2 and "app.bundleIdentifier" in conflict.stderr, conflict.stderr
        shutil.rmtree(sibling)
        subprocess.run(["git", "init", "-q", str(checkout)], check=True)
        subprocess.run(["git", "-C", str(checkout), "add", "-A"], check=True)
        initializer = module / "backend/__init__.py"
        subprocess.run(["git", "-C", str(checkout), "rm", "--cached", str(initializer)], check=True)
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "initializer must be a tracked build input" in invalid.stderr, invalid.stderr
        subprocess.run(["git", "-C", str(checkout), "add", str(initializer)], check=True)
        scratch = (
            module / "backend/Scratch.py",
            checkout / "Backend/core/Scratch.py",
            module / "frontend/Scratch.swift",
            checkout / "Resources/Assets.xcassets/Scratch.json",
        )
        for path in scratch:
            path.write_text("scratch", encoding="utf-8")
        resources = base / "Fixture.app/Contents/Resources"
        stage_project(checkout, resources)
        assert not (resources / "Modules" / MODULE_ID / "backend/Scratch.py").exists()
        assert not (resources / "Backend/core/Scratch.py").exists()
        assert (resources / "Backend/core/server.py").is_file()
        generated = base / "generated"
        generated.mkdir()
        lists = base / "lists"
        tool(checkout, "package_app.py", "prepare-swift-inputs",
             checkout / "reference-selection.json", checkout, generated, lists)
        assert all("Scratch.swift" not in path.read_text() for path in lists.glob("*.txt"))
        assets = base / "Assets.xcassets"
        tool(checkout, "package_app.py", "stage-source-tree", checkout,
             checkout / "Resources/Assets.xcassets", assets)
        assert (assets / "Contents.json").is_file()
        assert not (assets / "Scratch.json").exists()


test_tracked_inputs_and_diagnostic_isolation()
print("single_folder_staging_ok")
