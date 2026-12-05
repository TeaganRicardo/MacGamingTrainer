"""A standalone source module works through the shipped build tools."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_project, stage_project, tool


with TemporaryDirectory(prefix="mgt-single-folder-") as temporary:
    base = Path(temporary)
    checkout = base / "checkout"
    module = create_project(checkout)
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

    if sys.platform == "darwin":
        for original in (module / "backend", module / "backend/adapter.py"):
            subprocess.run(["/usr/bin/xattr", "-w", "org.mgt.fixture", "preserved", original], check=True)
    resources = base / "Fixture.app/Contents/Resources"
    backend = stage_project(checkout, resources)
    game = backend / "games" / MODULE_ID
    assert not (game / entitlement.name).exists()
    assert not (game / "native/CommandMailbox.c").exists()
    assert (game / "symbols.json").is_file()
    if sys.platform == "darwin":
        for staged in (game, game / "adapter.py"):
            value = subprocess.check_output(["/usr/bin/xattr", "-p", "org.mgt.fixture", staged])
            assert value.strip() == b"preserved"
    sample = resources / "Modules" / MODULE_ID / "sample.json"
    assert sample.read_text(encoding="utf-8") == '{"fixture":true}'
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

print("single_folder_staging_ok")
