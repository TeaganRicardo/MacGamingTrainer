"""Consolidated macOS Save Editor native player journeys through real temporary Save transactions."""

from __future__ import annotations

MGT_PLATFORM = "macos"

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_save_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test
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
from hades2_save_fixture_build import compile_save_fixture
from hades2_save_adoption import exercise as check_offline_adoption
from hades2_save_command_contract import exercise as check_command_contract
from hades2_save_discovery import exercise as check_discovery
from hades2_save_entity_workspace import exercise as check_entity_workspace
from hades2_save_field_meanings import exercise as check_field_meanings
from hades2_save_history import exercise as check_history
from hades2_save_history import exercise_visits as check_history_visits
from hades2_save_history_scaling import exercise as check_history_scaling
from hades2_save_narrative_edits import exercise as check_narrative_edits
from hades2_save_quest_workflow import exercise as check_quest_workflow
from hades2_save_quest_rewards import exercise as check_quest_rewards
from hades2_save_gift_transactions import exercise as check_gift_transactions
from hades2_save_container_contract import exercise as check_container_contract
from hades2_save_native_source_refresh import exercise as check_source_refresh
from hades2_save_advanced_contract import exercise as check_advanced_contract
from hades2_save_permanent_progression import exercise as check_permanent_progression
from hades2_save_staged_actions import exercise as check_staged_actions
from hades2_save_resource_mutations import exercise as check_resource_mutations
from hades2_save_investigation import exercise as check_investigation
from hades2_save_edit_transactions import exercise as check_transactions
from hades2_save_workspace import exercise as check_workspace
from hades2_save_arcana_equipment import exercise as check_arcana_equipment
from hades2_save_history_mutations import exercise as check_history_mutations
from hades2_dialogue_reset_journey import exercise as check_dialogue_reset


def _launch_save_journey(
    binary: Path,
    *,
    prefix: str,
    kind: str,
    journey: str,
    dump_commands_on_failure: bool = False,
):
    temp = tempfile.TemporaryDirectory(prefix=prefix)
    base = Path(temp.name)
    (base / ".fixture-owned").touch()
    home = base / "home"
    home.mkdir()
    env = dict(
        os.environ,
        HOME=str(home),
        CFFIXED_USER_HOME=str(home),
        MGT_SAVE_JOURNEY_FIXTURE=str(base),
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
        if dump_commands_on_failure and (base / "commands.jsonl").exists():
            print((base / "commands.jsonl").read_text())
        temp.cleanup()
        raise RuntimeError(f"{journey} exited with status {result.returncode}")
    return temp, base, result


def _run_editor_journey(binary: Path) -> None:
    temp, base, result = _launch_save_journey(
        binary,
        prefix="mgt-save-player-journey-",
        kind="editor",
        journey="native.hades2_save_editor_player_journey",
    )
    try:
        def state(path: Path):
            return read_save(path).roots[0]["GameState"]

        # Independently decode the bytes installed by the production transaction,
        # and verify both recoverable pre-write snapshots through the Core store.
        source = base / "saves/Profile1.sav"
        assert source.read_bytes() == (base / "source-original.sav").read_bytes()
        assert state(base / "after-simple.sav")["Resources"]["MetaCurrency"] == 20
        installed = state(base / "saves/Profile2.sav")
        assert installed["Resources"]["MetaCurrency"] == 75
        assert installed["Resources"]["GiftPoints"] == 2
        assert installed["NPCInteractions"]["NPC_Hecate_01"] == 1
        assert installed["EquippedFamiliar"] == "HoundFamiliar"
        assert installed["UnknownFutureField"]["Marker"] == "fixed-source"
        card = installed["MetaUpgradeState"]["ChanneledCast"]
        assert card.get("Unlocked") is None and card.get("Equipped") is None and card["Level"] == 1
        report = json.loads((base / "journey.json").read_text())
        assert report["sourceSHA256"] == hashlib.sha256(source.read_bytes()).hexdigest()
        assert report["source"] == "main/Profile1.sav" and report["target"] == "main/Profile2.sav"
        assert report["runtimeReloaded"] is False and report["swiftUIPopupSelectionTested"] is True
        assert report["firstSnapshot"] != report["lastSnapshot"]
        snapshots = base / "data/saves/snapshots"
        for key, amount, marker in (
            ("firstSnapshot", 900, "initial-target"),
            ("lastSnapshot", 999, "external-newer-target"),
        ):
            snapshot = snapshots / report[key]
            metadata = json.loads((snapshot / "manifest.json").read_bytes())
            assert (metadata["gameId"], metadata["snapshotId"]) == ("hades2", report[key])
            files = snapshot / "files"
            expected = {files / row["rootId"] / row["relativePath"]: row for row in metadata["files"]}
            assert {p for p in files.rglob("*") if p.is_file()} == expected.keys()
            for path, row in expected.items():
                contents = path.read_bytes()
                assert (len(contents), hashlib.sha256(contents).hexdigest()) == (row["size"], row["sha256"])
            backup = files / "main/Profile2.sav"
            previous = state(backup)
            assert previous["Resources"]["MetaCurrency"] == amount
            assert previous["UnknownFutureField"]["Marker"] == marker
            if key == "lastSnapshot":
                assert backup.read_bytes() == (base / "target-newer.sav").read_bytes()
        requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
        commands = [request["command"] for request in requests]
        assert all(command == "hello" or command.startswith("save_editor_") for command in commands)
        applies = [index for index, command in enumerate(commands) if command == "save_editor_apply"]
        assert len(applies) == 2, applies
        assert "save_editor_target" not in commands[applies[0] + 1 : applies[1]]
        assert {p.name for p in snapshots.iterdir() if p.is_dir()} == {report["firstSnapshot"], report["lastSnapshot"]}  # Only the two committed writes back up the target.
        assert commands.count("save_editor_open") == 2 and commands.count("save_editor_close") == 2
        print(result.stdout.strip())
        print("hades2_save_editor_player_journey_bytes_and_snapshots_ok")
    finally:
        temp.cleanup()


def _run_advanced_journey(binary: Path) -> None:
    temp, base, result = _launch_save_journey(
        binary,
        prefix="mgt-advanced-save-journey-",
        kind="advanced",
        journey="native.hades2_advanced_save_frontend",
    )
    try:
        def state(path: Path):
            return read_save(path).roots[0]["GameState"]["AdvancedFixture"]

        assert (base / "saves/Profile1.sav").read_bytes() == (base / "source-original.sav").read_bytes()
        first = state(base / "after-advanced-first.sav")
        assert first["Number"] == 8.25 and first["Boolean"] is False
        assert first["Text"] == "  exact  " and first["Empty"] == ""
        assert first["Binary"].encode("utf-8", errors="surrogateescape") == b"\x00\xfe"
        assert first["Nil"] == 3 and "Removed" not in first
        assert first["Members"][True] == "boolean changed"
        assert first["Members"][1] == "number changed"
        assert first["Members"]["1"] == "string changed"
        assert first["Members"]["\udcff"] == "binary changed"
        nan_bits = {"QuietNaN": "010000000000f8ff", "SignalingNaN": "020000000000f07f"}
        float_bits = {**nan_bits, "PositiveInfinity": "000000000000f07f", "NegativeInfinity": "000000000000f0ff"}
        for document in (first, state(base / "saves/Profile2.sav")):
            assert document["NumericZero"] == 0 and type(document["NumericZero"]) is float
            assert document["NumericOne"] == 1 and type(document["NumericOne"]) is float
            assert document["LargeScalar"] == 2**101
            precision = document["Precision"]
            assert precision["Sibling"] == "changed"
            assert precision["Large"] == 2**100 and precision["Huge"] == 2**1023
            assert precision[float(2**100)] == "large numeric key"
            assert struct.pack("<d", precision["Zero"]) == struct.pack("<d", -0.0)
            for key, bits in float_bits.items():
                assert struct.pack("<d", precision["FloatBits"][key]).hex() == bits
        installed = state(base / "saves/Profile2.sav")
        assert "Nil" in installed and installed["Nil"] is None
        assert installed["Members"]["Added"] is False
        assert "1" not in installed["Members"]
        assert installed["Members"][True] == "boolean changed" and installed["Members"][1] == "number changed"
        assert installed["Members"]["\udcff"] == "binary changed"
        requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
        commands = [request["command"] for request in requests]
        assert commands.count("save_editor_apply") == 2
        assert any(request["command"] == "save_editor_stage" and request["params"].get("value") == "" for request in requests)
        assert any(request["command"] == "save_editor_stage" and request["params"].get("operation") == "addMembership" for request in requests)
        assert any(request["command"] == "save_editor_stage" and request["params"].get("operation") == "removeMembership" for request in requests)
        assert all(command == "hello" or command.startswith("save_editor_") for command in commands)
        precision_stage = next(
            request
            for request in requests
            if request["command"] == "save_editor_stage"
            and request["params"]["operation"] == "set"
            and isinstance(request["params"].get("value"), dict)
            and any(entry["key"].get("value") == "Sibling" for entry in request["params"]["value"].get("entries", []))
        )
        entries = precision_stage["params"]["value"]["entries"]
        values = {entry["key"]["value"]: entry["value"] for entry in entries}
        assert values["Sibling"]["value"] == "changed"
        assert values["Large"]["value"] == 2**100 and values["Huge"]["value"] == 2**1023
        assert "encoding" in values["Large"] and values["Large"]["encoding"] is None
        assert values[float(2**100)]["value"] == "large numeric key"
        assert values["Zero"] == {"luaType": "number", "encoding": "ieee754", "value": "0000000000000080"}
        nested = {entry["key"]["value"]: entry["value"] for entry in values["FloatBits"]["entries"]}
        for key, bits in nan_bits.items():
            assert nested[key] == {"luaType": "number", "encoding": "ieee754", "value": bits}
        scalar_stages = [
            request["params"]["value"]
            for request in requests
            if request["command"] == "save_editor_stage"
            and request["params"]["entryId"].startswith('advanced:["GameState","AdvancedFixture","LargeScalar"]:')
        ]
        assert scalar_stages == [2**101] and type(scalar_stages[0]) in (int, float)
        print(result.stdout.strip())
        print("advanced_save_native_bytes_and_reopen_ok")
    finally:
        temp.cleanup()


def check_record_bytes(path):
    installed = read_save(path).roots[0]
    state = installed["GameState"]
    run = state["RunHistory"][1]
    assert run["RunResult"] == 3 and type(run["RunResult"]) in (int, float)
    assert run["EndingRoomName"] == "" and run["ActiveBounty"] == "  revised  "
    assert state["FishingFails"] == 7 and state["FishingSuccesses"] == 9
    assert state["QuestStatus"]["QuestHelpDora"] == "Complete"
    assert state["QuestsCompleted"]["QuestHelpDora"] is True
    assert state["QuestsViewed"]["QuestHelpDora"] is True
    assert state["TextLinesRecord"]["UnverifiedScene"] is True
    assert state["TextLinesChoiceRecord"]["UnverifiedScene"] == " Choice B "
    assert state["SpeechRecord"]["/VO/Unknown_0001"] == 12
    assert state["SpeechRecord"]["/VO/Legacy_0001"] is False
    assert state["Resources"]["GiftPoints"] == 5
    assert state["LifetimeResourcesGained"]["GiftPoints"] == 103
    assert installed["CurrentRun"]["ResourcesGained"]["GiftPoints"] == 7
    assert state["UnviewedLastResourceGained"] == "GiftPoints"
    assert state["QuestStatus"]["QuestUnlockMoros"] == "CashedOut"
    assert state["QuestsCompleted"]["QuestUnlockMoros"] is True
    assert state["GiftRecord"]["Hecate"]["GiftPoints"] == 10
    assert state["GiftResourceRecord"]["GiftPoints"] == 14
    assert state["GiftRecord"]["Hecate"][1] == "GiftPoints"
    assert state["GiftTextLinesOrderRecord"]["Hecate"][1] == "OriginalGiftLine"
    assert installed["CurrentRun"]["GiftRecord"]["Hecate"]["GiftPoints"] == 1
    assert installed["CurrentRun"]["GiftResourceRecord"]["GiftPoints"] == 1
    assert installed["CurrentRun"]["RunResult"] == 2 and installed["CurrentRun"]["GameplayTime"] == 999


def _run_record_journey(binary: Path) -> None:
    temp, base, result = _launch_save_journey(
        binary,
        prefix="mgt-record-save-journey-",
        kind="record",
        journey="native.hades2_save_record_frontend",
    )
    try:
        check_record_bytes(base / "saves/Profile2.sav")
        assert (base / "saves/Profile1.sav").read_bytes() == (base / "source-original.sav").read_bytes()
        requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
        commands = [request["command"] for request in requests]
        assert commands.count("save_editor_apply") == 2 and commands.count("save_editor_close") == 3
        assert any(request["command"] == "save_editor_stage" and request["params"].get("value") == "" for request in requests)
        assert any(
            request["command"] == "save_editor_stage"
            and request["params"].get("entryId") == "history:run:1:RunResult"
            and request["params"].get("operation") == "setEnum"
            and request["params"].get("value") == "3"
            for request in requests
        )
        assert all(command == "hello" or command.startswith("save_editor_") for command in commands)
        print(result.stdout.strip())
        print("save_record_native_bytes_and_reopen_ok")
    finally:
        temp.cleanup()


def _run_container_journey(binary: Path) -> None:
    temp, base, result = _launch_save_journey(
        binary,
        prefix="mgt-container-save-journey-",
        kind="container",
        journey="native.hades2_save_container_frontend",
        dump_commands_on_failure=True,
    )
    try:
        assert (base / "saves/Profile1.sav").read_bytes() == (base / "source-original.sav").read_bytes()
        installed = read_save(base / "saves/Profile2.sav")
        assert installed.timestamp == 18446744073709551614
        assert installed.completed_runs == 4294967295
        assert installed.roots[1] == -5.25
        assert installed.roots[2]["Child"] == "container table"
        assert installed.roots[3] == -float("inf")
        assert installed.roots[0]["NewRoot"] == "created"
        assert installed.roots[4][float("inf")]["Nested"] == "infinite edited"
        assert installed.roots[4]["UniqueSibling"] == "sibling edited"
        requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
        assert any(
            request["command"] == "save_editor_query" and request["params"].get("path") == [{"saveContainer": "header"}]
            for request in requests
        )
        assert any(
            request["command"] == "save_editor_query" and request["params"].get("path") == [{"saveContainer": "payload"}]
            for request in requests
        )
        assert sum(request["command"] == "save_editor_apply" for request in requests) == 1
        assert all(command == "hello" or command.startswith("save_editor_") for command in [r["command"] for r in requests])
        print(result.stdout.strip())
        print("container_save_native_bytes_and_reopen_ok")
    finally:
        temp.cleanup()


with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-journeys-") as build_dir:
    binary = Path(build_dir) / "hades2-save-journeys"
    compile_save_fixture(binary.with_name("hades2-save-worker"),
                         [FIXTURES / "Hades2JourneyWorker.swift", FIXTURES / "Hades2InvestigationProbe.swift",
                          FIXTURES / "Hades2HistoryVisitProbe.swift"], jsonl=True, history_visits=True)
    compile_swift_test(
        games=("hades2",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            FIXTURES / "SaveEditorPlayerJourney.swift",
            FIXTURES / "SaveAdvancedPlayerJourney.swift",
            FIXTURES / "SaveRecordPlayerJourney.swift",
            FIXTURES / "SaveContainerPlayerJourney.swift",
            FIXTURES / "SaveJourneysMain.swift",
        ],
        output=binary,
        cwd=ROOT,
    )
    failures: list[str] = []
    for name, fn in (
        ("adoption", lambda ui: check_offline_adoption(ui.with_name("hades2-save-worker"))),
        ("command_contract", lambda ui: check_command_contract(ui.with_name("hades2-save-worker"))),
        ("discovery", lambda ui: check_discovery(ui.with_name("hades2-save-worker"))),
        ("entity_workspace", lambda ui: check_entity_workspace(ui.with_name("hades2-save-worker"))),
        ("field_meanings", lambda ui: check_field_meanings(ui.with_name("hades2-save-worker"))),
        ("history", lambda ui: check_history(ui.with_name("hades2-save-worker"))),
        ("history_visits", lambda ui: check_history_visits(ui.with_name("hades2-save-worker"))),
        ("history_scaling", lambda ui: check_history_scaling(ui.with_name("hades2-save-worker"))),
        ("narrative_edits", lambda ui: check_narrative_edits(ui.with_name("hades2-save-worker"))),
        ("quest_rewards", lambda ui: check_quest_rewards(ui.with_name("hades2-save-worker"))),
        ("gift_transactions", lambda ui: check_gift_transactions(ui.with_name("hades2-save-worker"))),
        ("quest_workflow", lambda ui: check_quest_workflow(ui.with_name("hades2-save-worker"))),
        ("container_contract", lambda ui: check_container_contract(ui.with_name("hades2-save-worker"))),
        ("investigation", lambda ui: check_investigation(ui.with_name("hades2-save-worker"))),
        ("source_refresh", lambda ui: check_source_refresh(ui.with_name("hades2-save-worker"))),
        ("advanced_contract", lambda ui: check_advanced_contract(ui.with_name("hades2-save-worker"))),
        ("permanent_progression", lambda ui: check_permanent_progression(ui.with_name("hades2-save-worker"))),
        ("staged_actions", lambda ui: check_staged_actions(ui.with_name("hades2-save-worker"))),
        ("resource_mutations", lambda ui: check_resource_mutations(ui.with_name("hades2-save-worker"))),
        ("edit_transactions", lambda ui: check_transactions(ui.with_name("hades2-save-worker"))),
        ("workspace", lambda ui: check_workspace(ui.with_name("hades2-save-worker"))),
        ("arcana_equipment", lambda ui: check_arcana_equipment(ui.with_name("hades2-save-worker"))),
        ("history_mutations", lambda ui: check_history_mutations(ui.with_name("hades2-save-worker"))),
        ("dialogue_reset", lambda ui: check_dialogue_reset(ui.with_name("hades2-save-worker"))),
        ("editor", _run_editor_journey),
        ("advanced", _run_advanced_journey),
        ("record", _run_record_journey),
        ("container", _run_container_journey),
    ):
        try:
            fn(binary)
        except (Exception, SystemExit) as exc:
            print(f"FAILED hades2 save journey {name}: {exc}", file=sys.stderr, flush=True)
            failures.append(f"{name}: {exc}")
    if failures:
        raise SystemExit(
            f"{len(failures)} hades2 save journey(s) failed: " + "; ".join(failures)
        )
