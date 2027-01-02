"""Portable Worker, numeric contract, and emitted pack manifest checks for Demonic Mahjong."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(MODULE / "tests"), str(ROOT / "tests"), str(ROOT / "Tools")]

from build_support_fixture import compile_build_tool  # noqa: E402
from check_launch_receipt import check as check_launch_receipt  # noqa: E402
from fixture_worker_build import build_fixture_worker  # noqa: E402
from portable_worker_fixture import unsupported_game, worker_exchange  # noqa: E402


PERCENT_CONTROLS = (
    ("gameSpeed", "set_game_speed", {}, "speedPoints", 25, 300),
    ("coinMultiplier", "gold_multiplier", {}, "coinMultiplierPoints", 50, 500),
    ("scoreMultiplier", "set_score_preference", {"effect": "ordinary"}, "ordinaryScorePoints", 0, 1000),
    ("independentMultiplier", "set_score_preference", {"effect": "independent"}, "independentScorePoints", 0, 1000),
    ("finalScoreMultiplier", "set_score_preference", {"effect": "final"}, "finalScorePoints", 0, 1000),
)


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
    binary = pack / "worker/demonic_mahjong-worker"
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
            "worker/demonic_mahjong-worker",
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
                    "minimum": 25,
                    "maximum": 300,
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
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(workbench)

    expected_percent = {row[0]: (row[4], row[5]) for row in PERCENT_CONTROLS}
    assert set(percent_specs) == set(expected_percent), (set(percent_specs), set(expected_percent))
    for control_id, (minimum, maximum) in expected_percent.items():
        spec = percent_specs[control_id]
        assert spec["minimum"] == minimum and spec["maximum"] == maximum, (control_id, spec)
        assert spec["factor"] is True and spec["reset"] == 1 and spec["meaning"] == "relativeScale", (control_id, spec)
        assert spec.get("step", 1) == 1, (control_id, spec)

    expected_counts = {
        "health",
        "soul",
        "coins",
        "merit",
        "essence",
        "playerScore",
        "opponentScore",
        "baseScore",
        "fanCount",
        "drawsPerTurn",
        "drawsRemaining",
        "winSlots",
        "spiritSlots",
        "spiritStorageSlots",
        "offeringSlots",
        "spiritGrowthInput",
        "spiritChargeInput",
        "characterLevel",
        "activeSkillLevel",
        "passiveSkillLevel",
        "talentLevel",
    }
    assert set(count_specs) == expected_counts, (set(count_specs) ^ expected_counts)
    for control_id, spec in count_specs.items():
        assert spec["minimum"] <= spec["maximum"], (control_id, spec)
    assert count_specs["coins"]["maximum"] == 16777216, count_specs["coins"]


def check_worker_numeric_roundtrip(root: Path, binary: Path, pack_manifest: Path) -> None:
    """Exercise 150%, stock 100% vs 0%, both bounds, invalid steps, and unchanged writes."""
    requests: list[dict] = []
    for control_id, command, extra, _setting_key, minimum, maximum in PERCENT_CONTROLS:
        # 150% -> stored unit 1.5 (150 points), then unchanged 1.5, then exact bounds, then reset to 1 (100%).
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
    # Owner-bound numeric edits without live ownership must refuse cleanly.
    requests.extend([
        {"id": "live:coins", "command": "set_map_economy", "params": {"field": "coins", "value": 500}},
        {"id": "live:health", "command": "set_match_vital", "params": {"vital": "health", "value": 50}},
        {"id": "live:merit", "command": "set_profile_currency", "params": {"currency": "merit", "value": 50}},
        {"id": "live:score", "command": "set_match_score", "params": {"side": "player", "value": 500}},
        {"id": "live:base", "command": "set_score_effect", "params": {"effect": "base", "value": 50}},
        {"id": "live:draws", "command": "set_draws_remaining", "params": {"value": 10}},
        {"id": "live:wins", "command": "set_match_win_slots", "params": {"value": 2}},
        {"id": "guard:draws:on", "command": "set_match_count_guard", "params": {"counter": "draws", "locked": True}},
        {"id": "guard:draws:off", "command": "set_match_count_guard", "params": {"counter": "draws", "locked": False}},
        {"id": "guard:wins:on", "command": "set_match_count_guard", "params": {"counter": "wins", "locked": True}},
        {"id": "guard:wins:off", "command": "set_match_count_guard", "params": {"counter": "wins", "locked": False}},
    ])

    home = root / "numeric-home"
    replies = {row["id"]: row for row in worker_exchange(binary, pack_manifest, home, requests)}

    for control_id, _command, _extra, setting_key, minimum, maximum in PERCENT_CONTROLS:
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

    for live_id in ("live:coins", "live:health", "live:merit", "live:score", "live:base", "live:draws", "live:wins"):
        reply = replies[live_id]
        assert not reply["ok"] and reply["error"]["code"] == "invalid_request", (live_id, reply)

    for counter, control_id, setting_key in (
        ("draws", "infiniteDraws", "infiniteDraws"),
        ("wins", "infiniteWinSlots", "infiniteWinSlots"),
    ):
        on_reply = replies[f"guard:{counter}:on"]
        off_reply = replies[f"guard:{counter}:off"]
        assert on_reply["ok"] and off_reply["ok"], (counter, on_reply, off_reply)
        wb_on = on_reply["result"]["workbench"]
        wb_off = off_reply["result"]["workbench"]
        assert wb_on["settings"][setting_key] is True and wb_on["controls"][control_id]["value"] is True
        assert wb_on["controls"][control_id]["dormant"] is True and wb_on["shortcutFeedback"] == "deferred"
        assert wb_off["settings"][setting_key] is False and wb_off["controls"][control_id]["value"] is False
        assert wb_off["shortcutFeedback"] == "disabled"


def main() -> None:
    check_workbench_numeric_declarations()
    with tempfile.TemporaryDirectory(prefix="mgt-mahjong-workbench-") as temp:
        root = Path(temp)
        worker = root / "worker"
        build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)
        binary, pack_manifest = stage_emitted_pack(root, worker)
        check_launch_receipt(binary, pack_manifest)
        check_worker_numeric_roundtrip(root, binary, pack_manifest)
        if sys.platform == "darwin":
            page = unsupported_game(binary, pack_manifest, root / "other-build-home",
                                    "DemonicMahjong/Demonic Mahjong.app/Contents/MacOS/Demonic Mahjong")
            assert all("issue" in page["controls"][id] for id in ("prepare", "restore")), page["controls"]
    print("demonic_mahjong_workbench_numeric_ok")


if __name__ == "__main__":
    main()
