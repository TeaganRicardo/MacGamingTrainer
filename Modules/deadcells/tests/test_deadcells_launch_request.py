# mgt-test: both
"""Exercise the Dead Cells launch button gate without an App or backend."""


from pathlib import Path
import sys

MODULE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(MODULE.parents[1] / "tests"))
from offline_xctest import run_offline_xctest


if __name__ == "__main__":
    run_offline_xctest("deadcells_launch_request", methods=["testLaunchGate"],
                       test_sources=[MODULE / "frontend/DeadCellsLaunchRequest.swift",
                                     MODULE / "tests/fixtures/LaunchRequestTests.swift"])
    print("Dead Cells: one launch across the acknowledgement gap; retries remain available")
