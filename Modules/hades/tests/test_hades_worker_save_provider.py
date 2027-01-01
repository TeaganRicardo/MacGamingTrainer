"""Verify Hades Save membership, naming, hot backup and restore in Swift."""

import os
import sys
import tempfile
from pathlib import Path

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS), str(TESTS / "fixtures")]
from hades_save_provider_contract import CREATED, NAMES, provider_cases, seed_backup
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
            ROOT / "Modules/hades/worker/HadesSaveHeader.swift",
            ROOT / "Modules/hades/worker/HadesSaveProvider.swift",
            TESTS / "fixtures/offline_save/main.swift",
        ],
    )
    for index, (files, delta, _) in enumerate(provider_cases()):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        for name, data in files.items():
            (case / name).write_bytes(data)
            stamp = 1_725_000_000_000_000_000 + (delta if name == "Profile1.v.sav" else 0)
            os.utime(case / name, ns=(stamp, stamp))
    manifest = ROOT / "Modules/hades/module.json"
    seed_backup(root, manifest)
    result = launch_fixture([binary, slots, CREATED, manifest, *NAMES], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    verify_oracle("provider", root, result.stdout)
