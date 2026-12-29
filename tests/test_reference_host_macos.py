# mgt-test: macos
"""Drive the Reference Worker through real Host pipes, including Save restart."""

import json
import os
from pathlib import Path
import shutil
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from reference_worker_peer import prepare_peer
from swift_build import ROOT, build_probe

HOST = (ROOT / "tests/fixtures/reference_fixture/WorkerHostJourney.swift").read_text(encoding="utf-8")


def exercise_host(root, worker, manifest, env):
    host = root / "host"
    main = root / "main.swift"
    main.write_text(HOST)
    build_probe("reference_swift_worker", core=True, harness_sources=[main, ROOT / "tests/fixtures/reference_fixture/WorkerSaveJourney.swift"],
                       output=host, swiftc=shutil.which("swiftc"), cwd=ROOT)
    launch_fixture([str(host), FixtureWorker(str(worker)), str(manifest), str(root)], env=env, check=True,
                   journey="native.reference_swift_worker", budgets=JOURNEY_BUDGETS)

    from reference_save_data import ORIGINAL
    spec = json.loads(manifest.read_text())
    spec["saveManagement"]["roots"].append(
        {"id": "mirror", "path": "~/ReferenceFixture/Mirror", "include": ["Slot1.json"]}
    )
    manifest.write_text(json.dumps(spec))
    isolated = root / "save-restart"
    for name in ("Saves", "Mirror"):
        slot = isolated / "ReferenceFixture" / name / "Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
    launch_fixture([str(host), FixtureWorker(str(worker)), str(manifest), str(root), str(isolated)],
                   env=dict(env, HOME=str(isolated), CFFIXED_USER_HOME=str(isolated)), check=True,
                   journey="native.reference_worker_saves", budgets={"native.reference_worker_saves": 30.0})


with tempfile.TemporaryDirectory(prefix="mgt-reference-host-") as directory:
    root = Path(directory)
    worker, manifest, home = prepare_peer(root)
    exercise_host(root, worker, manifest, dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
