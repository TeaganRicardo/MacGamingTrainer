# mgt-test: both
"""Run the static portable Core/Backend XCTest package, without a copied game frontend."""

import json
import os
import shutil
import subprocess
from pathlib import Path
import tempfile

from swift_fixture_layout import ROOT


with tempfile.TemporaryDirectory(prefix="mgt-core-backend-swiftpm-") as temporary:
    root = Path(temporary)
    checkout = root / "project"
    # Binding generation enumerates Sources/Backend; keep its real files in
    # the package. The package does not stage a bundled App or clone a module.
    for source in ("Sources/Core", "Sources/Backend", "Tools", "Native", "Resources"):
        shutil.copytree(ROOT / source, checkout / source, ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copy2(ROOT / "tests/fixtures/reference_package/Package.swift", checkout / "Package.swift")
    for name in ("Plugins", "tests", "ContractFixtures", "Modules"):
        (checkout / name).symlink_to(ROOT / name, target_is_directory=True)
    subprocess.run(["swift", "test", "--package-path", str(checkout), "--scratch-path", str(root / "swiftpm"),
                    "--manifest-cache", "none", "--filter", "ReferenceTests"], env=dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in (ROOT / "ContractFixtures/reference_module/frontend/Presentation/Localization").glob("*.json")])), check=True)
print("core_backend_swiftpm_ok")
