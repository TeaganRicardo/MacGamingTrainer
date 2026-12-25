# mgt-test: both
"""Build and stage a Swift Reference copy without any Python runtime source."""

import json
import os
import shutil
import subprocess
from pathlib import Path
import tempfile

from reference_module_project import MODULE_ID, ROOT, create_swift_project, stage_project, tool


with tempfile.TemporaryDirectory(prefix="mgt-swift-template-") as temporary:
    root = Path(temporary)
    checkout = root / "project"
    module = create_swift_project(checkout)
    assert not (checkout / "Backend").exists() and not (module / "backend").exists()
    raw = json.loads((module / "module.json").read_text())
    assert raw["buildRequirements"] == {"swiftWorker": True} and "backend" not in raw
    plan = json.loads(tool(checkout, "product_support.py", MODULE_ID).stdout)
    assert plan["swiftWorkerIDs"] == [MODULE_ID] and plan["pythonModuleIDs"] == []
    assert "backend" not in plan["modules"][0]
    resources = root / "App/Contents/Resources"
    assert not stage_project(checkout, resources).exists()
    packaged = resources / "Modules" / MODULE_ID
    actual = {p.relative_to(packaged).as_posix() for p in packaged.rglob("*") if p.is_file()}
    assert actual == {"module.json", *(item["destination"] for item in raw["appResources"])}
    tool(checkout, "generate_module_commands.py", "--all", "--check")

    raw["buildRequirements"].pop("swiftWorker")
    (module / "module.json").write_text(json.dumps(raw))
    rejected = tool(checkout, "product_support.py", MODULE_ID, check=False)
    assert rejected.returncode == 2 and "swiftWorker" in rejected.stderr
    # Reuse this isolated source checkout for the portable tests. Production
    # binding generation requires Sources/Backend to be real files, not symlinks.
    shutil.copy2(ROOT / "tests/fixtures/reference_package/Package.swift", checkout / "Package.swift")
    for name in ("Plugins", "tests", "ContractFixtures"):
        (checkout / name).symlink_to(ROOT / name, target_is_directory=True)
    for game in (ROOT / "Modules").iterdir():
        (checkout / "Modules" / game.name).symlink_to(game, target_is_directory=True)
    subprocess.run(["swift", "test", "--package-path", str(checkout), "--scratch-path", str(root / "swiftpm"),
                    "--manifest-cache", "none", "--filter", "ReferenceTests"], env=dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in (ROOT / "ContractFixtures/reference_module/frontend/Presentation/Localization").glob("*.json")])), check=True)
print("swift_reference_template_ok")
