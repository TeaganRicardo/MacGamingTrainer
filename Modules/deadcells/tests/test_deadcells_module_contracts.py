"""Dead Cells module-owned manifest, contract, localization and isolation checks."""

from __future__ import annotations

import json
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from command_metadata import load_command_rows  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_localization,
    check_module_layout,
    check_module_test_isolation,
    check_single_module_production_isolation,
)
import module_support  # noqa: E402
import product_support  # noqa: E402
from fixture_worker_build import stage_worker_runtime  # noqa: E402
from build_support_fixture import compile_build_tool  # noqa: E402
from test_pack_manifest_contract import native_resource_paths  # noqa: E402

# 1. Preserve each actual delivery path while the bundled frontend still ships.
manifest = module_support.load_manifest("deadcells")
check_module_layout("deadcells", expected_swift_module="DeadCells", expected_lua=())
bundled_selections = ()
if manifest.frontend is not None:
    selection = product_support.load_selection("deadcells")
    assert selection.swift_ids == ("deadcells",) and selection.python_ids == (), selection
    unified = product_support.load_selection("all")
    assert "deadcells" in unified.swift_ids and unified.python_ids == (), unified
    bundled_selections = selection, unified
assert manifest.requirements.swift_worker is True
assert manifest.requirements.debugger_entitlement is True
assert manifest.requirements.entitlements == "Modules/deadcells/signing/trainer-entitlements.plist"
assert (ROOT / manifest.requirements.entitlements).is_file()
module_dir = ROOT / manifest.module_directory
overlay = Path("data/direct_overlay_patch.json")
assert overlay.as_posix() in manifest.runtime.host_capabilities.resident_resources
with tempfile.TemporaryDirectory(prefix="mgt-deadcells-runtime-inventory-") as work:
    # The retired default output is refused before any source asset can be read.
    base = Path(work)
    missing = base / "absent-source"
    result = subprocess.run([sys.executable, module_dir / "tools/build_live_boot.py", missing],
                            capture_output=True, text=True)
    assert result.returncode == 2 and "Specify --direct-hl or --direct-manifest." in result.stderr, result.stderr
    assert not missing.exists()

    for app in bundled_selections:
        resources = base / f"{app.selection_id}.app/Contents/Resources"
        stage_worker_runtime(ROOT, app.selection_id, resources)
        staged = resources / "Modules/deadcells"
        assert not tuple(staged.rglob("live_boot_patch.json"))
        assert (staged / overlay).read_bytes() == (module_dir / overlay).read_bytes()

    # Do not build or execute a game Worker in this portable inventory test.
    # Prove the actual native declaration seal over every exact staged resource.
    pack = base / "deadcells.pack"
    worker_rel = "worker/deadcells-worker"
    worker = pack / worker_rel
    worker.parent.mkdir(parents=True)
    worker.write_bytes(b"#!/bin/sh\nexit 0\n")
    worker.chmod(0o755)
    for resource in manifest.app_resources:
        destination = pack / resource.destination
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / resource.source, destination)
    for relative in native_resource_paths(manifest.raw):
        destination = pack / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text("inert native library")
    tool = compile_build_tool(base / "tool")
    subprocess.run([tool, "emit-pack-manifest", "--manifest", module_dir / "module.json",
                    "--pack-dir", pack, "--worker", worker_rel], cwd=ROOT, check=True)
    subprocess.run([tool, "verify-pack", pack], cwd=ROOT, check=True)
    assert not tuple(pack.rglob("live_boot_patch.json"))
    assert (pack / overlay).read_bytes() == (module_dir / overlay).read_bytes()

# A changed overlay must change the in-game library too, or a reconnect would keep the old one.
overlay_sha = json.loads((module_dir / overlay).read_text(encoding="utf-8"))["overlaySHA256"]
assert f'DC_DIRECT_OVERLAY_SHA256 "{overlay_sha}"' in (module_dir / "native/DirectOverlayABI.h").read_text(encoding="utf-8")

# 2. The same module-owned command rows drive native Worker codegen and pack admission.
check_command_contract_codegen("deadcells")
commands = {row["name"]: row for row in load_command_rows(module_dir / "module.json")}
assert {"item_description_catalog", "workshop_catalog", "export_workshop"} <= commands.keys()
save_editor = {"save_editor_" + verb for verb in (
    "inventory", "open", "target", "query", "detail", "stage", "unstage", "review", "cancel", "apply", "close",
)}
assert save_editor == {name for name in commands if name.startswith("save_editor_")}
for name in save_editor:
    row = commands[name]
    assert not row["requiresTrustedTarget"] and not row["requiresTargetOwnership"] and not row["supportsOfflineIntent"]
    assert row["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name

# Only a trusted command may reach the game: a lost reply to any other raises no restart lock.
# live_observe and live_launch never connect. Edits must never be offline intents.
for name, row in commands.items():
    if name.startswith("live_"):
        assert not row["supportsOfflineIntent"]
        assert row["requiresTrustedTarget"] == (name not in {"live_observe", "live_launch"}), name
        assert row["requiresTargetOwnership"] == (name == "live_launch"), name
        assert row["timeoutSeconds"] == {"live_launch": 35, "live_state": 120}.get(name, 15), name
assert not commands["status"]["requiresTrustedTarget"]
for name in ("set_desired", "restore_desired", "disable_all", "load_profile"):
    assert commands[name]["requiresTrustedTarget"] and commands[name]["supportsOfflineIntent"], name

# 3. Every key the module uses exists in English and Simplified Chinese.
check_module_localization("deadcells", expected_namespace="deadcells", check_swift_cjk=True)

# 4. Fixtures use in-memory preferences, and the module stays inside its own folder.
check_module_fixture_preference_isolation(
    "deadcells",
    model_file="test_deadcells_model_flow.py",
    harness_file="fixtures/ModelFlowJourney.swift",
    model_ctor="DeadCellsModel",
    defaults_label="defaults",
)
assert not check_module_test_isolation(ROOT, "deadcells"), check_module_test_isolation(ROOT, "deadcells")
assert not check_single_module_production_isolation(ROOT, "deadcells"), (
    check_single_module_production_isolation(ROOT, "deadcells")
)

print("deadcells_module_contracts_ok")
