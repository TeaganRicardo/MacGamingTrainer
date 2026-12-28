"""Verify Hades Save membership, naming, hot backup and restore in Swift."""

import sys
import tempfile
from pathlib import Path

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS), str(TESTS / "fixtures")]
from hades_save_provider_contract import CREATED, MARKERS, NAMES, seed_backup
from macos_fixture_policy import launch_fixture
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_save_codec import verify_oracle
from offline_save_provider_build import build_offline_save_provider

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    slots = root / "cases"
    binary = build_offline_save_provider(
        "hades",
        "HadesOfflineSaveProvider",
        root / "swiftpm",
        sources=[
            ROOT / "Modules/hades/worker/HadesSaveProvider.swift",
            TESTS / "fixtures/offline_save/main.swift",
        ],
    )
    for index, marker in enumerate(MARKERS):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
    manifest = ROOT / "Modules/hades/module.json"
    seed_backup(root, manifest)
    result = launch_fixture([binary, slots, CREATED, manifest, *NAMES], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    verify_oracle("provider", root, result.stdout)
