"""Fixed developer scenarios, never a path to a capture or a live worker."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCENARIOS = {
    "reference-recovery": ROOT / "tests/reference_replay.py",
    "hades2-journey": ROOT / "Modules/hades2/tests/replay_journey.py",
}


def run_scenario(name: str) -> dict:
    if name not in SCENARIOS:
        raise ValueError(f"unknown offline scenario {name!r}; choose {', '.join(SCENARIOS)}")
    # No capture, input document, worker selection or live runtime environment.
    # A fresh interpreter also isolates module-level caches between cases.
    with tempfile.TemporaryDirectory(prefix="mgt-replay-") as directory:
        env = dict(HOME=directory, CFFIXED_USER_HOME=directory, TMPDIR=directory, PATH=os.environ["PATH"])
        if "DEVELOPER_DIR" in os.environ:
            env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
        if "MGT_LUA52" in os.environ:
            env["MGT_LUA52"] = str(Path(os.environ["MGT_LUA52"]).resolve())
        result = subprocess.run(
            [sys.executable, "-I", "-B", SCENARIOS[name]],
            cwd=directory,
            env=env,
            text=True,
            capture_output=True,
        )
        if result.returncode:
            raise RuntimeError(f"{name}: {result.stderr.strip() or result.returncode}")
        report = json.loads(result.stdout)
        if not report["ok"]:
            raise RuntimeError(report["failure"])
        return report
