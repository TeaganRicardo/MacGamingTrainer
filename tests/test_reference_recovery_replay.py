"""Check the portable Swift Reference recovery replay in Core CI."""

from pathlib import Path
from tempfile import TemporaryDirectory

from reference_replay import run


if __name__ == "__main__":
    with TemporaryDirectory(prefix="mgt-reference-recovery-") as directory:
        report = run(Path(directory))
    assert len(report["steps"]) == 16 and report["steps"][-1]["id"] == "new-write"
    print("reference_recovery_replay_ok")
