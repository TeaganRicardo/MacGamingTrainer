"""Two independent disposable sessions must project the same ordered transitions."""

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from portable_worker_fixture import launch_worker_fixture  # noqa: E402

MGT_PLATFORM = "both"


def run():
    result = launch_worker_fixture(
        [sys.executable, "-B", str(ROOT / "Tools/run_backend.py"), "--scenario", "hades2-journey"],
        journey="offline.hades2_replay",
        budgets={"offline.hades2_replay": 20.0},
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, (result.stdout, result.stderr)
    report = json.loads(result.stdout)
    assert report["ok"] and len(report["steps"]) == 7
    print("hades2_offline_replay_ok", f"warm_ms={report.pop('warmMs'):.3f}")
    return report


assert run() == run()
