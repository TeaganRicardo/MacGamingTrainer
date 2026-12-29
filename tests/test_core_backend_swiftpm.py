# mgt-test: macos
"""Run the root package's complete Host and real reference Worker test product."""

import json
import os
import subprocess

from swift_build import BUILD, ROOT

# --build-tests would also build every unrelated executable in the package.
subprocess.run(["swift", "build", *BUILD, "--product", "MacGamingTrainerPackageTests"], cwd=ROOT, check=True)
resources = ROOT / "ContractFixtures/reference_module/resources/Localization"
subprocess.run(["swift", "test", *BUILD, "--skip-build", "--filter", "ReferenceTests"],
               env=dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in resources.glob("*.json")])),
               cwd=ROOT, check=True)
print("core_backend_swiftpm_ok")
