# mgt-test: macos
"""Consolidated macOS Save Editor native player journeys through real temporary Save transactions."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import time


import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_save_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule
import hashlib
import json
import os
import struct
import tempfile

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades II Save Editor player journey suites")

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path[:0] = [str(FIXTURES.parent), str(ROOT / "Tools")]
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_journey_reader import read_save
from hades2_save_fixture_build import compile_journey_worker
from test_hades2_offline_save_contracts import CASES as OFFLINE_CASES
from hades2_save_adoption import exercise as check_offline_adoption
from hades2_dialogue_reset_journey import exercise as check_dialogue_reset
from hades2_save_command_contract import exercise as check_command_contract
from hades2_save_container_contract import exercise as check_container_contract
from hades2_save_discovery import exercise as check_discovery
from hades2_save_entity_workspace import exercise as check_entity_workspace
from hades2_save_field_meanings import exercise as check_field_meanings
from hades2_save_gift_transactions import exercise as check_gift_transactions
from hades2_save_history import exercise as check_history
from hades2_save_history_mutations import exercise as check_history_mutations
from hades2_save_native_source_refresh import exercise as check_source_refresh
from hades2_save_arcana_equipment import exercise as check_arcana_equipment
from hades2_save_narrative_edits import exercise as check_narrative_edits
from hades2_save_permanent_progression import exercise as check_permanent_progression
from hades2_save_quest_rewards import exercise as check_quest_rewards
from hades2_save_quest_workflow import exercise as check_quest_workflow
from hades2_save_resource_mutations import exercise as check_resource_mutations


def _launch_save_journey(
    binary: Path,
    *,
    prefix: str,
    kind: str,
    journey: str,
):
    temp = tempfile.TemporaryDirectory(prefix=prefix)
    contents = Path(temp.name) / "Contents"
    base = contents / "Resources/Modules/hades2"
    base.mkdir(parents=True)
    helpers = contents / "Helpers"
    helpers.mkdir()
    (base / ".fixture-owned").touch()
    home = base / "home"
    home.mkdir()
    env = dict(
        os.environ,
        HOME=str(home),
        CFFIXED_USER_HOME=str(home),
        MGT_SAVE_JOURNEY_FIXTURE=str(base),
        MGT_SAVE_JOURNEY_CONTENTS=str(contents),
        MGT_SAVE_JOURNEY_KIND=kind,
    )
    stage(base, kind, FIXTURES.parents[1])
    result = launch_fixture(
        [str(binary), FixtureWorker(str(binary.with_name("hades2-save-worker"))), str(base / "module.json")],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        journey=journey,
        budgets=JOURNEY_BUDGETS,
    )
    if result.returncode:
        if result.stdout:
            print(result.stdout)
        if result.stderr:
            print(result.stderr)
        temp.cleanup()
        raise RuntimeError(f"{journey} exited with status {result.returncode}")
    return temp, base, result


def _run_core_journey(binary: Path) -> None:
    temp, base, result = _launch_save_journey(
        binary,
        prefix="mgt-core-save-journey-",
        kind="core",
        journey="native.hades2_core_save_editor",
    )
    try:
        # The journey compares Core's receipts with the disk. This reads the same bytes independently.
        original = read_save(base / "source-original.sav").roots[0]["GameState"]
        applied = read_save(base / "after-core.sav").roots[0]["GameState"]
        assert applied["GiftRecord"]["Hecate"]["GiftPoints"] == 10 and applied["GiftResourceRecord"]["GiftPoints"] == 14
        assert struct.pack("<d", applied["AdvancedFixture"]["Number"]) == struct.pack("<d", -0.0)
        assert applied["Resources"]["MetaCurrency"] == original["Resources"]["MetaCurrency"]
        assert applied["UnknownFutureField"]["Marker"] == "fixed-source"
        exact = read_save(base / "after-exact.sav")
        assert exact.timestamp == 18446744073709551614 and exact.completed_runs == 4294967295
        assert exact.roots[1] == -5.25 and exact.roots[2]["Child"] == "original" and exact.roots[3] == -float("inf")
        assert exact.roots[4][float("inf")]["Nested"] == "infinite edited" and exact.roots[4]["UniqueSibling"] == "original"
        values = exact.roots[0]["GameState"]["AdvancedFixture"]
        assert values["LargeScalar"] == 2**101
        assert values["Binary"].encode("utf-8", errors="surrogateescape") == b"\x00\xfe"
        assert values["Members"]["\udcff"] == "binary changed" and values["Members"]["1"] == "string key"
        # One text of the table changed. Every number next to it keeps its exact bits.
        precision = values["Precision"]
        assert precision["Sibling"] == "changed" and precision[float(2**100)] == "large numeric key"
        assert precision["Large"] == 2**100 and precision["Huge"] == 2**1023
        bits = {"QuietNaN": "010000000000f8ff", "SignalingNaN": "020000000000f07f",
                "PositiveInfinity": "000000000000f07f", "NegativeInfinity": "000000000000f0ff"}
        assert struct.pack("<d", precision["Zero"]) == struct.pack("<d", -0.0)
        assert {key: struct.pack("<d", value).hex() for key, value in precision["FloatBits"].pairs} == bits
        restored = read_save(base / "after-backup.sav").roots[0]["GameState"]
        assert struct.pack("<d", restored["AdvancedFixture"]["LargeScalar"]).hex() == "020000000000f07f"
        assert restored["UnknownFutureField"]["Marker"] == "initial-target"  # From the backup, not the newer target.
        def log(name):
            return [json.loads(line) for line in (base / name).read_text().splitlines()]
        requests = log("commands-before-loss.jsonl")
        opens = [request["params"] for request in requests if request["command"] == "save_editor_open"]
        assert opens and all(params["contract"] == 1 for params in opens)
        # Three applies that installed and one refused for its missing target.
        assert sum(request["command"] == "save_editor_apply" for request in requests) == 4
        # Core sent the table as the text it was shown, with only the edited word changed.
        (table,) = [request["params"]["value"] for request in requests
                    if request["command"] == "save_editor_stage" and "FloatBits" in str(request["params"].get("value"))]
        for literal in (str(2**100), str(2**1023), '"encoding":"ieee754","value":"0000000000000080"', bits["QuietNaN"], bits["SignalingNaN"]):
            assert literal in table, literal
        assert sum(request["command"] == "save_editor_confirm_recovery" for request in requests) == 1
        unknown = [request["command"] for request in log("commands-unknown-apply.jsonl")]
        assert unknown.count("save_editor_apply") == 1 and unknown[-1] == "save_editor_apply"
        print(result.stdout.strip())
        print("core_save_editor_bytes_and_requests_ok")
    finally:
        temp.cleanup()


def _run_group(label, cases, executable, *, parallel=False):
    started = time.monotonic()

    def run(case):
        name, check = case
        try:
            check(executable)
        except (Exception, SystemExit) as exc:
            print(f"FAILED hades2 save journey {name}: {exc}", file=sys.stderr, flush=True)
            return f"{name}: {exc}"
        return None

    if parallel:
        with ThreadPoolExecutor(max_workers=2) as executor:
            results = list(executor.map(run, cases))
    else:
        results = [run(case) for case in cases]
    print(f"Hades II Save group {label}: {time.monotonic() - started:.2f}s, {len(cases)} cases", flush=True)
    return [failure for failure in results if failure is not None]


with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-journeys-") as build_dir:
    binary = Path(build_dir) / "hades2-save-journeys"
    worker = binary.with_name("hades2-save-worker")
    compile_journey_worker(worker)
    build_offline_fixture("hades2_save_journeys_macos",
        modules=[SwiftModule(SWIFT_CORE_MODULE,tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))),private=True)],
        support_flags=("-parse-as-library","-swift-version","5"),
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            FIXTURES / "SaveCoreEditorJourney.swift",
            FIXTURES / "SaveJourneysMain.swift",
        ],
        output=binary,
        cwd=ROOT,
    )
    offline_cases = (
        *OFFLINE_CASES,
        ("adoption", check_offline_adoption),
        ("dialogue_reset", check_dialogue_reset),
        ("command_contract", check_command_contract),
        ("container_contract", check_container_contract),
        ("discovery", check_discovery),
        ("entity_workspace", check_entity_workspace),
        ("field_meanings", check_field_meanings),
        ("gift_transactions", check_gift_transactions),
        ("history", check_history),
        ("history_mutations", check_history_mutations),
        ("arcana_equipment", check_arcana_equipment),
        ("narrative_edits", check_narrative_edits),
        ("native_source_refresh", check_source_refresh),
        ("permanent_progression", check_permanent_progression),
        ("quest_rewards", check_quest_rewards),
        ("quest_workflow", check_quest_workflow),
        ("resource_mutations", check_resource_mutations),
    )
    native_cases = (
        ("core", _run_core_journey),
    )
    started = time.monotonic()
    # The offline cases only share a read-only binary. Wait for both slots
    # to finish before opening any native window.
    failures = _run_group("offline", offline_cases, worker, parallel=True)
    failures += _run_group("native", native_cases, binary)
    print(f"Hades II Save groups total: {time.monotonic() - started:.2f}s", flush=True)
    if failures:
        raise SystemExit(
            f"{len(failures)} hades2 save journey(s) failed: " + "; ".join(failures)
        )
