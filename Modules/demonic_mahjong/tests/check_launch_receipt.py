"""Check launch, local release and identity on an assembled Worker without opening Steam."""
import json
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

MODULE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(MODULE.parents[1] / "tests"))
from diagnostics_report_contract import assert_diagnostic_report
from portable_worker_fixture import worker_exchange


def check(worker: Path, manifest: Path):
    spec = json.loads(manifest.read_text())
    module = json.loads((MODULE / "module.json").read_text())
    assert spec["targetApplication"] == module["targetApplication"]
    for key in ("steamBuildID", "uuid", "architecture", "originalExecutableSHA256", "buildVersion"):
        assert spec["supportedBuild"][key] == module["supportedBuild"][key]
    source = json.loads((manifest.parent / "demonic_mahjong.installed_source_hashes.json").read_text())
    assert source["target"]["gameVersion"] == spec["supportedBuild"]["buildVersion"]
    assert source["target"]["steamBuild"] == spec["supportedBuild"]["steamBuildID"]
    # Never open Steam or attach during a fixture contract check.
    requests = [
        {"id": "before", "command": "status"},
        {"id": "diagnostics", "command": "diagnostics"},
        {"id": "rejected", "command": "launch", "params": {"url": "other"}},
    ]
    if sys.platform == "linux":
        requests.extend([
            {"id": "unidentified", "command": "launch"},
            {"id": "absent", "command": "connect"},
            {"id": "maintenance", "command": "prepare"},
        ])
    chord = {"keyCode": 7, "modifiers": 256, "keyLabel": "X"}
    shortcuts = {"_layoutVersion": 1, "increaseGameSpeed": chord}
    requests.extend([
        {"id": "local", "command": "local_disconnect"},
        {"id": "after", "command": "status"},
        {"id": "speedDeferred", "command": "set_game_speed", "params": {"value": 1.75}},
        {"id": "speedStatus", "command": "status"},
        {"id": "healthDeferred", "command": "set_match_guard", "params": {"vital": "health", "enabled": True}},
        {"id": "healthOff", "command": "set_match_guard", "params": {"vital": "health", "enabled": False}},
        {"id": "healthReon", "command": "set_match_guard", "params": {"vital": "health", "enabled": True}},
        {"id": "goldDeferred", "command": "gold_multiplier", "params": {"value": 2}},
        {"id": "offeringDeferred", "command": "keep_offerings", "params": {"enabled": True}},
        {"id": "scoreDeferred", "command": "set_score_preference", "params": {"effect": "ordinary", "value": 1.5}},
        {"id": "staleBound", "command": "set_match_guard", "params": {"vital": "soul", "enabled": True, "guardOwner": "a" * 32}},
        {"id": "ownerBound", "command": "set_score_effect", "params": {"effect": "base", "value": 100}},
        {"id": "profileSave", "command": "save_profile", "params": {"name": "Fixture Speed", "shortcuts": shortcuts}},
        {"id": "profileList", "command": "list_profiles"},
        {"id": "speedDetach", "command": "local_disconnect"},
        {"id": "speedRestored", "command": "restore_settings", "params": {"speedPoints": 125}},
        {"id": "invalidRestore", "command": "restore_settings", "params": {"speedPoints": 301}},
        {"id": "speedCleared", "command": "local_disable_all"},
        {"id": "disableAllOffline", "command": "disable_all"},
        {"id": "speedAfter", "command": "status"},
        {"id": "profileLoad", "command": "load_profile", "params": {"name": "Fixture Speed"}},
        {"id": "profileDelete", "command": "delete_profile", "params": {"name": "Fixture Speed"}},
        {"id": "profileMissing", "command": "load_profile", "params": {"name": "Fixture Speed"}},
        {"id": "profilePersist", "command": "save_profile", "params": {"name": "Persistent Fixture", "shortcuts": shortcuts}},
    ])
    with TemporaryDirectory() as temp:
        home = Path(temp)
        replies = worker_exchange(worker, manifest, home, requests)
        root = home / "Library/Application Support/MacGamingTrainer/demonic_mahjong/profiles"
        records = [json.loads(file.read_text()) for file in root.glob("*.json")]
        assert len(records) == 1, records
        saved = records[0]["settings"]
        assert saved == {"speedPoints": 175, "infiniteHealth": True, "infiniteSoul": False,
            "infiniteGold": False, "infiniteDraws": False, "infiniteWinSlots": False,
            "keepOfferings": True, "freeMetaPurchases": False,
            "infiniteAltarRerolls": False, "opponentNoScore": False, "coinMultiplierPoints": 200,
            "finalScorePoints": 100, "ordinaryScorePoints": 150, "independentScorePoints": 100}, saved
        assert records[0]["shortcuts"] == shortcuts, records
    assert [reply["id"] for reply in replies] == [req["id"] for req in requests]
    results = {reply["id"]: reply for reply in replies}
    assert results["rejected"]["error"]["code"] == "invalid_request", results["rejected"]
    diag = assert_diagnostic_report(results["diagnostics"])
    assert [row["id"] for row in diag["checks"]] == ["game", "profiles", "saves"], diag["checks"]
    before = results["before"]["result"]["workbench"]
    assert before["connected"] is False
    workbench = json.loads((manifest.parent / "workbench.json").read_text())
    assert all(rule["name"] != "planned" for rule in json.loads((MODULE / "commands.json").read_text()))
    expected_controls = {item["id"] for item in workbench["management"]["maintenance"]}
    def row_controls(row):
        expected_controls.add(row["id"])
        expected_controls.update(item["id"] for item in row.get("inputs", []))
        for option in row.get("options", []):
            row_controls(option)
    for section in workbench["sections"]:
        for group in section["groups"]:
            if group["kind"] == "metrics":
                for metric in group["metrics"]:
                    expected_controls.add(metric["id"])
                    expected_controls.update(metric[key]["id"] for key in ("maximumEdit", "lock") if key in metric)
            elif group["kind"] == "rows":
                for row in group["rows"]:
                    row_controls(row)
            elif group["kind"] == "acquisition":
                row_controls(group["row"])
            elif group["kind"] == "editor":
                editor = group["editor"]
                expected_controls.update(item["id"] for item in editor["inputs"] + editor["actions"])
    assert set(before["controls"]) == expected_controls, (expected_controls - set(before["controls"]), set(before["controls"]) - expected_controls)
    for control_id, reading in before["controls"].items():
        assert reading.get("issue", {}).get("key") != "demonicMahjong.issue.planned", control_id
        assert reading.get("binding") is None and reading.get("active") is not True, control_id
        # Read-only known static catalog inputs may browse real names, but
        # their action cannot acquire physical ownership when detached.
        if reading.get("choices"):
            assert control_id in {
                "gameSpeed", "addHandTileChoice", "addDeckTileChoice", "nextEventChoice",
                "acquireItemCategory", "characterLevelSubject", "talentSubject", "collectionCategory",
            }, control_id
            if control_id not in {"gameSpeed", "acquireItemCategory", "collectionCategory"}:
                assert all(c.get("browsable") is True and c.get("enabled") is False for c in reading["choices"]), control_id
        if reading.get("variants"):
            assert control_id in {"acquireItemChoice", "collectionEntry"}, control_id
            for variant in reading["variants"].values():
                assert all(c.get("browsable") is True and c.get("enabled") is False for c in variant.get("choices", [])), control_id
    if sys.platform == "linux":
        assert results["unidentified"]["error"]["code"] == "target_unidentified", results["unidentified"]
        assert results["absent"]["error"]["code"] == "not_ready", results["absent"]
        assert results["maintenance"]["error"]["code"] == "not_ready", results["maintenance"]
        assert before["status"]["key"] == "demonicMahjong.status.unknown"
        assert "gameVersion" not in before
    assert results["local"]["result"]["workbench"]["connected"] is False
    assert results["after"]["result"]["workbench"] == before
    # An offline intent and a restored Core setting are acknowledged but not
    # effective gameplay readback, including after detached status/release.
    for key, value in [("speedDeferred", 1.75), ("speedStatus", 1.75),
                       ("speedDetach", 1.75), ("speedRestored", 1.25),
                       ("speedCleared", 1), ("speedAfter", 1), ("profileLoad", 1.75)]:
        reply = results[key]["result"]["workbench"]
        assert reply["connected"] is False
        assert reply["settings"]["speedPoints"] == int(value * 100)
        speed = reply["controls"]["gameSpeed"]
        assert speed["value"] == value and speed["readback"]["kind"] == "setting", speed
        assert "value" not in speed["readback"] or speed["readback"]["value"] is None
    for step in ("speedDeferred", "healthDeferred", "healthReon", "goldDeferred", "offeringDeferred", "scoreDeferred"):
        assert results[step]["result"]["workbench"]["shortcutFeedback"] == "deferred", step
    assert results["healthOff"]["result"]["workbench"]["shortcutFeedback"] == "disabled"
    assert results["speedCleared"]["result"]["workbench"]["shortcutFeedback"] == "unconfirmed"
    assert results["disableAllOffline"]["result"]["workbench"]["shortcutFeedback"] == "deferred"
    assert results["invalidRestore"]["error"]["code"] == "invalid_request"
    assert results["staleBound"]["ok"] is False
    assert results["ownerBound"]["error"]["code"] == "invalid_request"
    for step in ("scoreDeferred", "speedDetach", "profileLoad"):
        reply = results[step]["result"]["workbench"]
        assert reply["settings"] == saved, (step, reply["settings"])
        for control in ("infiniteHealth", "keepOfferings"):
            assert reply["controls"][control]["value"] is True
            assert reply["controls"][control].get("active") is not True and not reply["controls"][control].get("binding")
        for control, actual in (("coinMultiplier", 2), ("scoreMultiplier", 1.5)):
            item = reply["controls"][control]
            assert item["value"] == actual and item["readback"]["kind"] == "setting" and item["readback"].get("value") is None
    for step in ("speedRestored", "speedCleared", "speedAfter"):
        reply = results[step]["result"]["workbench"]
        assert reply["settings"]["infiniteHealth"] is False and reply["settings"]["keepOfferings"] is False
        assert reply["settings"]["coinMultiplierPoints"] == 100 and reply["settings"]["ordinaryScorePoints"] == 100
    for id in ("profileSave", "profileList", "profileLoad"):
        assert [row["name"] for row in results[id]["result"]["profiles"]] == ["Fixture Speed"], results[id]
    assert results["profileLoad"]["result"]["shortcuts"] == shortcuts
    assert results["profileDelete"]["result"]["profiles"] == []
    assert results["profileMissing"]["error"]["code"] == "profile_not_found"


def check_source(worker: Path):
    # A source fixture intentionally omits the native helper. This tests the
    # portable Worker and real wire protocol, never a Mac package or attach.
    module = json.loads((MODULE / "module.json").read_text())
    with TemporaryDirectory() as temp:
        staged = Path(temp)
        shutil.copyfile(MODULE / "module.json", staged / "module.json")
        for resource in module["appResources"]:
            src = resource["source"]
            if src.startswith("@supportedBuild/"):
                src = module["supportedBuild"]["referenceDirectory"] + "/" + src.split("/", 1)[1]
            shutil.copyfile(MODULE / src, staged / resource["destination"])
        check(worker, staged / "module.json")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--source-worker"]:
        check_source(Path(sys.argv[2]).resolve())
    else:
        pack = Path(sys.argv[1]).resolve()
        manifest = pack / "pack.json"
        check(pack / json.loads(manifest.read_text())["worker"]["path"], manifest)
