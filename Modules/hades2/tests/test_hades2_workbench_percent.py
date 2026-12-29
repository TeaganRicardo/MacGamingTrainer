#!/usr/bin/env python3
"""Hades II Worker and Workbench contracts, including preferences, receipts and exact numeric bounds."""
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
import os
from hades2_test_resources import localization_files
from hades2_worker_observations import fixtures
from hades2_worker_text_label_fixture import prepare_text_label_fixture
from offline_xctest import run_offline_xctest
from swift_build import worker_contract_sources, worker_headers


if __name__ == "__main__":
    module = ROOT / "Modules/hades2"
    bindings = json.loads((module / "data/feature_bindings.json").read_bytes())
    assert {"moneyMultiplierEnabled", "resourceMultiplierEnabled"} <= set(bindings["toggles"])
    factors = {
        field: {"default": default, "min": 1.0, "max": 100.0, "runtime": "resident"}
        for field, default in {"damageMultiplier": 1.0, "moneyMultiplier": 2.0, "resourceMultiplier": 2.0}.items()
    }
    factors["gameSpeed"] = {"default": 1.0, "min": 0.0, "max": 10.0, "runtime": "core"}
    assert bindings["multipliers"] == factors, (
        f"hades2: game settings inventory; expected {factors}, got {bindings['multipliers']}"
    )
    runtime = (ROOT / "Modules/hades2/runtime/hades.lua").read_text(encoding="utf-8")
    replay = runtime[runtime.index("runtimeConfig.preferenceReplayCommands = {"):runtime.index(
        "function M.dispatchBatch", runtime.index("runtimeConfig.preferenceReplayCommands = {")
    )]
    assert "set_next_room_reward" not in runtime
    assert 'command == "set_next_occurrence"' not in runtime
    assert "set_next_occurrence" not in replay
    assert "M.nextRoomReward" not in runtime
    assert "nextRoomRewardToken" not in runtime
    assert 'command == "apply_world_exit"' in runtime
    assert 'command == "cancel_world_exit"' in runtime

    with tempfile.TemporaryDirectory(prefix="mgt-hades2-contracts-") as temp:
        directory = Path(temp)
        cases = Path(__file__).parent / "fixtures"
        names, inputs, expected = zip(*fixtures())
        corpus = directory / "observation.json"
        corpus.write_text(json.dumps({"names": names, "inputs": inputs, "expected": expected}, ensure_ascii=False))
        os.environ["MGT_WORKER_LOCALIZATION_FILES"] = json.dumps([str(p) for p in localization_files()])
        run_offline_xctest("hades2_worker_contracts",
            test_sources=[
                *worker_contract_sources("hades2", directory, [
                    "Hades2CommandValidation", "Hades2DesiredReconciler", "Hades2Preferences",
                    "Hades2ResidentObservation", "Hades2PublishedState", "Hades2PackWorkbench",
                    "Hades2PackScenes", "Hades2PackMaterials", "Hades2PackAcquisition",
                    "Hades2TextIndex", "Hades2TextRendering", "Hades2RuntimeErrorPresentation.generated",
                ]),
                ROOT / "tests/fixtures/PercentPathExpectations.swift",
                *(cases / f"Hades2{suite}Tests.swift" for suite in (
                    "WorkerObservation", "PackProjection", "TextLabel", "Preference",
                    "WorldRoute", "CommandFlag", "WorkbenchPercent",
                )),
            ],
            inputs={
                "CORPUS": corpus, "LABEL_CORPUS": prepare_text_label_fixture(directory),
                "FIXTURES": cases / "profiles", "COMMANDS": module / "commands.json",
                "MATRIX": ROOT / "tests/fixtures/percent_migration_paths.tsv", "WORKBENCH": module / "workbench.json",
            },
            support_flags=worker_headers(),
        )
        print(f"Hades II Worker {len(inputs)} observation, catalog and pagination cases passed")
        print("hades2_workbench_percent_ok")
