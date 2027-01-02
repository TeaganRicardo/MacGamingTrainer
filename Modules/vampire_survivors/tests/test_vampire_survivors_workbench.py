"""Portable Worker, numeric contract, profile, and emitted pack manifest checks for Vampire Survivors."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from build_support_fixture import compile_build_tool  # noqa: E402
from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from fixture_worker_build import build_fixture_worker  # noqa: E402
from portable_worker_fixture import unsupported_game, worker_exchange  # noqa: E402


REUSABLE_PERCENT_CONTROLS = (
    ("gameSpeed", "set_game_speed", {}, "speedPoints", 10, 500),
    ("damageMultiplier", "set_multiplier", {"multiplier": "damageMultiplier"}, "damageMultiplierPoints", 10, 10000),
    ("xpMultiplier", "set_multiplier", {"multiplier": "xpMultiplier"}, "xpMultiplierPoints", 10, 10000),
    ("coinMultiplier", "set_multiplier", {"multiplier": "coinMultiplier"}, "coinMultiplierPoints", 10, 10000),
    ("enemySpeedMultiplier", "set_multiplier", {"multiplier": "enemySpeedMultiplier"}, "enemySpeedMultiplierPoints", 0, 500),
    ("stageTimerSpeed", "set_multiplier", {"multiplier": "stageTimerSpeed"}, "stageTimerSpeedPoints", 0, 1000),
)

LIVE_STAT_PERCENT_BOUNDS = {
    "might": (10, 10000, "relativeScale", 1),
    "area": (10, 5000, "relativeScale", 1),
    "projectileSpeed": (10, 5000, "relativeScale", 1),
    "duration": (10, 5000, "relativeScale", 1),
    "cooldown": (1, 500, "relativeScale", 1),
    "moveSpeed": (10, 2000, "relativeScale", 1),
    "luck": (0, 10000, "relativeScale", 1),
    "growth": (10, 10000, "relativeScale", 1),
    "greed": (10, 10000, "relativeScale", 1),
    "curse": (0, 10000, "relativeScale", 1),
    "defang": (0, 100, "absoluteProbability", None),
}

NEUTRAL_SETTINGS = {row[3]: 100 for row in REUSABLE_PERCENT_CONTROLS} | dict.fromkeys((
    "invincibility", "keepHealth", "infiniteGold", "noWeaponCooldown", "oneHitKill", "freezeEnemies",
    "keepRevivals", "freezeStageTimer", "bestTreasure", "quickTreasureAnim", "keepRerolls", "keepSkips",
    "keepBanishes", "preventWhiteHand",
), False)

EXPECTED_COUNTS = {
    "acquireLevel", "adventureStars", "amount", "armor", "banishes", "charm",
    "coins", "eggAddCount", "equippedLevel", "health", "kills", "level", "magnet", "maxHealth",
    "maxPassiveSlots", "maxWeaponSlots", "powerUpRank", "recovery", "rerolls",
    "revivals", "runCoins", "skips", "stageTime", "xp",
}


def stage_emitted_pack(root: Path, worker: Path) -> tuple[Path, Path]:
    """Emit a portable pack manifest with an inert native placeholder for offline IPC."""
    declaration = json.loads((MODULE / "module.json").read_text(encoding="utf-8"))
    source = root / "pack-source"
    source.mkdir()
    manifest = source / "module.json"
    manifest.write_text(json.dumps(declaration), encoding="utf-8")
    shutil.copy2(MODULE / "commands.json", source / "commands.json")

    pack = root / "pack"
    pack.mkdir()
    binary = pack / "worker/vampire_survivors-worker"
    binary.parent.mkdir()
    shutil.copy2(worker, binary)

    for resource in declaration["appResources"]:
        relative = resource["source"]
        if relative.startswith("@supportedBuild/"):
            actual = MODULE / declaration["supportedBuild"]["referenceDirectory"] / relative.split("/", 1)[1]
        else:
            actual = MODULE / relative
        destination = pack / resource["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(actual, destination)

    for library in declaration["nativeLibraries"]:
        native = source / library["source"]
        native.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(MODULE / library["source"], native)
        inert = pack / "native" / library["filename"]
        inert.parent.mkdir(parents=True, exist_ok=True)
        inert.write_bytes(b"offline native placeholder")

    tool = compile_build_tool(root / "pack-tool")
    subprocess.run(
        [
            str(tool),
            "emit-pack-manifest",
            "--manifest",
            str(manifest),
            "--pack-dir",
            str(pack),
            "--worker",
            "worker/vampire_survivors-worker",
        ],
        cwd=ROOT,
        check=True,
    )
    return binary, pack / "pack.json"


def check_workbench_numeric_declarations() -> None:
    workbench = json.loads((MODULE / "workbench.json").read_text(encoding="utf-8"))
    percent_specs: dict[str, dict] = {}
    count_specs: dict[str, dict] = {}

    def walk(node: object) -> None:
        if isinstance(node, dict):
            if node.get("kind") == "speed":
                percent_specs[node["id"]] = {
                    "minimum": 10,
                    "maximum": 500,
                    "step": 1,
                    "factor": True,
                    "reset": 1,
                    "meaning": "relativeScale",
                }
            elif "edit" in node and isinstance(node["edit"], dict):
                edit = node["edit"]
                if "percent" in edit:
                    percent_specs[node["id"]] = edit["percent"]
                elif "count" in edit:
                    count_specs[node["id"]] = edit["count"]
            elif node.get("kind") == "number" and "count" in node:
                count_specs[node["id"]] = node["count"]
            if "maximumEdit" in node and isinstance(node["maximumEdit"], dict):
                count_specs[node["maximumEdit"]["id"]] = node["maximumEdit"]["count"]
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(workbench)

    expected_reusable = {row[0]: (row[4], row[5]) for row in REUSABLE_PERCENT_CONTROLS}
    expected_all_percent = set(expected_reusable) | set(LIVE_STAT_PERCENT_BOUNDS)
    assert set(percent_specs) == expected_all_percent, (set(percent_specs) ^ expected_all_percent)

    for control_id, (minimum, maximum) in expected_reusable.items():
        spec = percent_specs[control_id]
        assert spec["minimum"] == minimum and spec["maximum"] == maximum, (control_id, spec)
        assert spec["factor"] is True and spec["reset"] == 1 and spec["meaning"] == "relativeScale", (control_id, spec)
        assert spec.get("step", 1) == 1, (control_id, spec)

    for control_id, (minimum, maximum, meaning, reset_val) in LIVE_STAT_PERCENT_BOUNDS.items():
        spec = percent_specs[control_id]
        assert spec["minimum"] == minimum and spec["maximum"] == maximum, (control_id, spec)
        assert spec["factor"] is True and spec["meaning"] == meaning, (control_id, spec)
        assert spec.get("reset") == reset_val, (control_id, spec)
        assert spec.get("step", 1) == 1, (control_id, spec)

    assert set(count_specs) == EXPECTED_COUNTS, (set(count_specs) ^ EXPECTED_COUNTS)
    for control_id, spec in count_specs.items():
        assert spec["minimum"] <= spec["maximum"], (control_id, spec)


def check_launch_and_session_receipt(root: Path, binary: Path, pack_manifest: Path) -> None:
    spec = json.loads(pack_manifest.read_text(encoding="utf-8"))
    module = json.loads((MODULE / "module.json").read_text(encoding="utf-8"))
    assert spec["targetApplication"] == module["targetApplication"]
    for key in ("steamBuildID", "uuid", "architecture", "originalExecutableSHA256", "buildVersion"):
        assert spec["supportedBuild"][key] == module["supportedBuild"][key]
    source = json.loads((pack_manifest.parent / "vampire_survivors.installed_source_hashes.json").read_text(encoding="utf-8"))
    assert source["target"]["gameVersion"] == spec["supportedBuild"]["buildVersion"]
    assert source["target"]["steamBuild"] == spec["supportedBuild"]["steamBuildID"]

    chord = {"keyCode": 7, "modifiers": 256, "keyLabel": "X"}
    shortcuts = {"_layoutVersion": 1, "increaseGameSpeed": chord}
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
    requests.extend([
        {"id": "local", "command": "local_disconnect"},
        {"id": "after", "command": "status"},
        {"id": "speedDeferred", "command": "set_game_speed", "params": {"value": 1.75}},
        {"id": "speedStatus", "command": "status"},
        {"id": "invOn", "command": "set_toggle", "params": {"feature": "invincibility", "value": True}},
        {"id": "invOff", "command": "set_toggle", "params": {"feature": "invincibility", "value": False}},
        {"id": "invReon", "command": "set_toggle", "params": {"feature": "invincibility", "value": True}},
        {"id": "whiteHand", "command": "set_toggle", "params": {"feature": "preventWhiteHand", "value": True}},
        {"id": "dmgMul", "command": "set_multiplier", "params": {"multiplier": "damageMultiplier", "value": 2.5}},
        {"id": "profileSave", "command": "save_profile", "params": {"name": "Fixture Preset", "shortcuts": shortcuts}},
        {"id": "profileList", "command": "list_profiles"},
        {"id": "speedDetach", "command": "local_disconnect"},
        {"id": "speedRestored", "command": "restore_settings", "params": {**NEUTRAL_SETTINGS, "speedPoints": 125}},
        {"id": "invalidRestore", "command": "restore_settings", "params": {**NEUTRAL_SETTINGS, "speedPoints": 501}},
        {"id": "partialRestore", "command": "restore_settings", "params": {"speedPoints": 125}},
        {"id": "localDisable", "command": "local_disable_all"},
        {"id": "disableAllOffline", "command": "disable_all"},
        {"id": "speedAfter", "command": "status"},
        {"id": "profileLoad", "command": "load_profile", "params": {"name": "Fixture Preset"}},
        {"id": "profileDelete", "command": "delete_profile", "params": {"name": "Fixture Preset"}},
        {"id": "profileMissing", "command": "load_profile", "params": {"name": "Fixture Preset"}},
    ])

    home = root / "session-home"
    replies = worker_exchange(binary, pack_manifest, home, requests)
    assert [row["id"] for row in replies] == [req["id"] for req in requests]
    results = {row["id"]: row for row in replies}

    assert results["rejected"]["error"]["code"] == "invalid_request", results["rejected"]
    diag = assert_diagnostic_report(results["diagnostics"])
    assert [row["id"] for row in diag["checks"]] == ["game", "profiles", "saves"], diag["checks"]

    before = results["before"]["result"]["workbench"]
    assert before["connected"] is False
    workbench = json.loads((pack_manifest.parent / "workbench.json").read_text(encoding="utf-8"))
    expected_controls = {item["id"] for item in workbench["management"]["maintenance"]}

    def row_controls(row: dict) -> None:
        expected_controls.add(row["id"])
        expected_controls.update(item["id"] for item in row.get("inputs", []))
        for option in row.get("options", []):
            row_controls(option)

    for section in workbench["sections"]:
        for group in section["groups"]:
            if group["kind"] == "metrics":
                for metric in group["metrics"]:
                    expected_controls.add(metric["id"])
                    expected_controls.update(metric[k]["id"] for k in ("maximumEdit", "lock") if k in metric)
            elif group["kind"] == "rows":
                for row in group["rows"]:
                    row_controls(row)
            elif group["kind"] == "acquisition":
                row_controls(group["row"])
            elif group["kind"] == "editor":
                editor = group["editor"]
                expected_controls.update(item["id"] for item in editor["inputs"] + editor["actions"])

    assert set(before["controls"]) == expected_controls, (
        expected_controls - set(before["controls"]),
        set(before["controls"]) - expected_controls,
    )
    for control_id, reading in before["controls"].items():
        assert reading.get("binding") is None and reading.get("active") is not True, control_id

    if sys.platform == "linux":
        assert results["unidentified"]["error"]["code"] == "target_unidentified", results["unidentified"]
        assert results["absent"]["error"]["code"] == "not_ready", results["absent"]
        assert results["maintenance"]["error"]["code"] == "not_ready", results["maintenance"]
        assert before["status"]["key"] == "vampireSurvivors.status.unknown"
        assert "gameVersion" not in before

    assert results["local"]["result"]["workbench"]["connected"] is False
    assert results["after"]["result"]["workbench"] == before

    for key, value in [
        ("speedDeferred", 1.75), ("speedStatus", 1.75), ("speedDetach", 1.75),
        ("speedRestored", 1.25), ("localDisable", 1), ("speedAfter", 1), ("profileLoad", 1.75),
    ]:
        wb = results[key]["result"]["workbench"]
        assert wb["connected"] is False
        assert wb["settings"]["speedPoints"] == int(value * 100)
        speed = wb["controls"]["gameSpeed"]
        assert speed["value"] == value and speed["readback"]["kind"] == "setting", speed
        assert speed["readback"].get("value") is None

    for step in ("speedDeferred", "invOn", "invReon", "whiteHand", "dmgMul", "disableAllOffline"):
        assert results[step]["result"]["workbench"]["shortcutFeedback"] == "deferred", step
    assert results["invOff"]["result"]["workbench"]["shortcutFeedback"] == "disabled"
    assert results["localDisable"]["result"]["workbench"]["shortcutFeedback"] == "unconfirmed"
    for step in ("invalidRestore", "partialRestore"):
        assert results[step]["error"]["code"] == "invalid_request", step

    loaded = results["profileLoad"]["result"]
    assert loaded["shortcuts"] == shortcuts
    assert loaded["workbench"]["controls"]["invincibility"]["value"] is True
    assert loaded["workbench"]["controls"]["preventWhiteHand"]["value"] is True
    assert loaded["workbench"]["controls"]["damageMultiplier"]["value"] == 2.5
    assert [row["name"] for row in loaded["profiles"]] == ["Fixture Preset"]
    assert results["profileDelete"]["result"]["profiles"] == []
    assert results["profileMissing"]["error"]["code"] == "profile_not_found"


def check_worker_numeric_roundtrip(root: Path, binary: Path, pack_manifest: Path) -> None:
    """Exercise 150%, stock 100% vs 0%, exact bounds, invalid steps/types, and unchanged writes."""
    requests: list[dict] = []
    for control_id, command, extra, _setting_key, minimum, maximum in REUSABLE_PERCENT_CONTROLS:
        requests.extend([
            {"id": f"{control_id}:150", "command": command, "params": {**extra, "value": 1.5}},
            {"id": f"{control_id}:150_again", "command": command, "params": {**extra, "value": 1.5}},
            {"id": f"{control_id}:min", "command": command, "params": {**extra, "value": minimum / 100}},
            {"id": f"{control_id}:max", "command": command, "params": {**extra, "value": maximum / 100}},
            {"id": f"{control_id}:below_min", "command": command, "params": {**extra, "value": (minimum - 1) / 100}},
            {"id": f"{control_id}:above_max", "command": command, "params": {**extra, "value": (maximum + 1) / 100}},
            {"id": f"{control_id}:bad_step", "command": command, "params": {**extra, "value": 1.505}},
            {"id": f"{control_id}:bad_bool", "command": command, "params": {**extra, "value": True}},
            {"id": f"{control_id}:zero", "command": command, "params": {**extra, "value": 0}},
            {"id": f"{control_id}:reset", "command": command, "params": {**extra, "value": 1}},
            {"id": f"{control_id}:reset_again", "command": command, "params": {**extra, "value": 1}},
        ])

    # Owner-bound live mutations without live ownership must refuse cleanly.
    fake_owner = "a" * 32
    requests.extend([
        {"id": "live:coins", "command": "set_profile_value", "params": {"field": "coins", "value": 500}},
        {"id": "live:stars", "command": "set_profile_value", "params": {"field": "adventureStars", "value": 10}},
        {"id": "live:health", "command": "set_run_value", "params": {"field": "health", "value": 500}},
        {"id": "live:might", "command": "set_run_value", "params": {"field": "might", "value": 2}},
        {"id": "live:action", "command": "run_action", "params": {"action": "triggerLevelUp"}},
        {"id": "live:chest", "command": "spawn_treasure", "params": {"chest": "normal"}},
        {"id": "live:pickup", "command": "spawn_pickup", "params": {"pickup": "ROAST"}},
        {"id": "live:event", "command": "trigger_random_event", "params": {"event": "CANDYBOX"}},
        {"id": "live:acquire", "command": "acquire_equipment", "params": {"item": "WHIP", "level": 1}},
        {"id": "live:arcana", "command": "grant_arcana", "params": {"arcana": "4"}},
        {"id": "live:powerup", "command": "set_powerup_rank", "params": {"powerup": "POWER", "rank": 5}},
        {"id": "live:allpu", "command": "max_all_powerups"},
        {"id": "live:maxpu", "command": "max_powerup_rank", "params": {"powerup": "POWER"}},
        {"id": "live:eggs", "command": "add_golden_eggs", "params": {"character": "ANTONIO", "amount": 100}},
        {"id": "live:unlock", "command": "unlock_single", "params": {"category": "characters", "target": "ANTONIO"}},
        {"id": "live:bulk", "command": "bulk_progression", "params": {"category": "characters"}},
        {"id": "live:stale_owner", "command": "set_profile_value",
         "params": {"profileOwner": fake_owner, "field": "coins", "value": 500}},
    ])

    home = root / "numeric-home"
    replies = {row["id"]: row for row in worker_exchange(binary, pack_manifest, home, requests)}

    for control_id, _command, _extra, setting_key, minimum, maximum in REUSABLE_PERCENT_CONTROLS:
        r150 = replies[f"{control_id}:150"]
        r150_again = replies[f"{control_id}:150_again"]
        assert r150["ok"] and r150_again["ok"], (control_id, r150, r150_again)
        wb150 = r150["result"]["workbench"]
        assert wb150["settings"][setting_key] == 150
        assert wb150["controls"][control_id]["value"] == 1.5
        assert wb150["controls"][control_id]["readback"] == {"kind": "setting"}
        assert wb150["shortcutFeedback"] == "deferred"
        assert r150_again["result"]["workbench"] == wb150

        rmin = replies[f"{control_id}:min"]
        rmax = replies[f"{control_id}:max"]
        assert rmin["ok"] and rmin["result"]["workbench"]["settings"][setting_key] == minimum
        assert rmin["result"]["workbench"]["controls"][control_id]["value"] == minimum / 100
        assert rmax["ok"] and rmax["result"]["workbench"]["settings"][setting_key] == maximum
        assert rmax["result"]["workbench"]["controls"][control_id]["value"] == maximum / 100

        for bad in ("below_min", "above_max", "bad_step", "bad_bool"):
            reply = replies[f"{control_id}:{bad}"]
            assert not reply["ok"] and reply["error"]["code"] == "invalid_request", (control_id, bad, reply)

        rzero = replies[f"{control_id}:zero"]
        if minimum == 0:
            assert rzero["ok"] and rzero["result"]["workbench"]["settings"][setting_key] == 0
            assert rzero["result"]["workbench"]["controls"][control_id]["value"] == 0
        else:
            assert not rzero["ok"] and rzero["error"]["code"] == "invalid_request", (control_id, rzero)

        rreset = replies[f"{control_id}:reset"]
        rreset_again = replies[f"{control_id}:reset_again"]
        assert rreset["ok"] and rreset_again["ok"]
        assert rreset["result"]["workbench"]["settings"][setting_key] == 100
        assert rreset["result"]["workbench"]["controls"][control_id]["value"] == 1
        assert rreset_again["result"]["workbench"] == rreset["result"]["workbench"]

    for live_id in (
        "live:coins", "live:stars", "live:health", "live:might", "live:action",
        "live:chest", "live:pickup", "live:event", "live:allpu", "live:acquire",
        "live:arcana", "live:powerup", "live:maxpu", "live:eggs", "live:unlock", "live:bulk",
    ):
        reply = replies[live_id]
        assert not reply["ok"] and reply["error"]["code"] == "invalid_request", (live_id, reply)
    assert not replies["live:stale_owner"]["ok"]


def main() -> None:
    check_workbench_numeric_declarations()
    with tempfile.TemporaryDirectory(prefix="mgt-vs-workbench-") as temp:
        root = Path(temp)
        worker = root / "worker"
        build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)
        binary, pack_manifest = stage_emitted_pack(root, worker)
        check_launch_and_session_receipt(root, binary, pack_manifest)
        check_worker_numeric_roundtrip(root, binary, pack_manifest)
        if sys.platform == "darwin":
            page = unsupported_game(binary, pack_manifest, root / "other-build-home",
                                    "Vampire Survivors/Vampire_Survivors.app/Contents/MacOS/Vampire Survivors")
            assert all("issue" in page["controls"][id] for id in ("prepare", "restore")), page["controls"]
    print("vampire_survivors_workbench_numeric_ok")


if __name__ == "__main__":
    main()
