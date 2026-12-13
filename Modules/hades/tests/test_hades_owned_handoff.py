"""Carry Hades' first observation across the shared, one-shot child boundary."""

import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from portable_worker_fixture import LINUX_FLAGS, launch_worker_fixture
from build_swift_worker import worker_inputs

MGT_PLATFORM = "both"

module = ROOT / "Modules/hades"
fixtures = module / "tests/fixtures"
runtime = ROOT / "Sources/Core/Runtime"
backend = ROOT / "Sources/Backend"
with tempfile.TemporaryDirectory(prefix="hades-owned-") as tmp:
    root = Path(tmp)
    target_flags = []
    if sys.platform == "darwin":
        minimum = json.loads((module / "module.json").read_text())["frontend"]["minimumMacOS"]
        target_flags = ["-target", f"x86_64-apple-macosx{minimum}"]
    subprocess.run(["swiftc", *target_flags, fixtures / "OwnedPeer.swift", "-o", root / "Peer"],
                   check=True, timeout=90)
    subprocess.run(["swiftc", ROOT / "tests/fixtures/swift/BootstrapChild.swift", "-o", root / "Child"],
                   check=True, timeout=90)
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", *sorted((backend / "State").glob("*.swift")), binding,
        module / "worker/HadesPreferences.swift", module / "worker/HadesColdConnect.swift",
        fixtures / "OwnedHandoff.swift", "-o", root / "Handoff",
    ], check=True, timeout=90)
    result = launch_worker_fixture(
        [str(root / "Handoff"), str(root)], journey="hades.owned_handoff", budgets={"hades.owned_handoff": 30},
        env=dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp, TMPDIR=tmp), capture_output=True, text=True,
    )
    assert result.returncode == 0, (result.stdout, result.stderr)
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    expected = {
        "cold": None, "reconnect": None,
        "wrongOwner": "not_connected", "missing": "not_connected", "cancel": "not_connected",
        "stale": "outcome_unknown", "replaced": "outcome_unknown",
        "early": "outcome_unknown", "held-output": "outcome_unknown",
        "newOwner": None,
    }
    assert [row["mode"] for row in rows] == list(expected), rows
    for row in rows:
        assert row["error"] == expected[row["mode"]], row
        assert row["ready"] == (row["error"] is None), row
        if sys.platform == "darwin" and platform.machine() == "arm64":
            assert row["translated"], row
        print(json.dumps(row, sort_keys=True))
