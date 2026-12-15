"""Recreate the same Hades I scene journey in two independent disposable homes."""

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from portable_worker_fixture import launch_worker_fixture  # noqa: E402

MGT_PLATFORM = "both"


def replay():
    result = launch_worker_fixture(
        [sys.executable, "-I", "-B", str(Path(__file__).with_name("hades_scene_replay.py"))],
        journey="offline.hades_replay", budgets={"offline.hades_replay": 20.0},
        capture_output=True, text=True,
    )
    assert result.returncode == 0, (result.stdout, result.stderr)
    report = json.loads(result.stdout)
    assert report["ok"] and len(report["steps"]) == 11, report
    print("hades_offline_replay_ok", f"warm_ms={report.pop('warmMs'):.3f}")
    return report


assert replay() == replay()
