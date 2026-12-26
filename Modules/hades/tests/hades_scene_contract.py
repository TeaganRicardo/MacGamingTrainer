"""Independent #1527 replay: python3 -I -S hades_scene_contract.py /path/to/ResidentScene.

Reuse the #1523 Swift probe, not the Python adapter, Lua generator or recovery
decoder. The outer test also compiles the probe and verifies the shipped Lua
script's own observations in a separate disposable fixture.
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def replay(binary, root):
    # Deliberately nonalphabetical. Use no shipped catalogs or game files.
    def item(key, kind, name):
        return dict(id=key, kind=kind, names={"en": key, "zh-CN": name}, descriptions={"en": "", "zh-CN": ""})

    entries = [item("Pet", "companion", "伙伴"), item("Badge", "keepsake", "信物"), item("Buff", "temporary", "临时")]
    (root / "catalog.json").write_text(json.dumps(dict(entries=entries, traitNames={}, traitDescriptions={})))
    (root / "world_catalog.json").write_text(json.dumps(dict(rewards={}, rewardOrder=[], terms={}, descriptions={})))
    (root / "resource_catalog.json").write_text(json.dumps({
        "groups": [{"id": "currencies", "names": {"en": "Currencies", "zh-CN": "基础资源"}}],
        "items": [{"id": "MetaPoints", "group": "currencies", "icon": "shard", "params": {"resource": "MetaPoints"},
                   "names": {"en": "MetaPoints", "zh-CN": "黑暗"}, "descriptions": {"en": "", "zh-CN": ""}}]
    }))
    rows = []

    def receipt(method, scene, hero, status, **fields):
        state = dict(scene=scene, heroId=hero, heroReady=bool(hero), status=status, **fields)
        rows.append({"__mgtReceipt": {"method": method, "id": "fixture"}, "result": state})

    receipt("configure", "house", "first", "ready", roomName="DeathArea", resources={"MetaPoints": 5})
    receipt("status", "courtyard", "court", "ready", roomName="RoomPreRun")
    receipt("status", "loading", "", "waiting", resources={"MetaPoints": 23})
    receipt("status", "run", "runner", "ready", roomName="RoomOpening", world={"room": "RoomOpening", "roomId": "fixture-room"},
            features={"moneyNoDecrease": True}, moneyLocked=True, moneyLock=71)
    receipt("status", "loading", "runner", "waiting", roomName="RoomOpening")
    receipt("status", "house", "returned", "ready")
    receipt("status", "main_menu", "", "waiting", roomName=None)
    receipt("status", "house", "next-slot", "ready", resources={"MetaPoints": 73},
            traits=[{"name": "Pet"}, {"name": "Badge"}, {"name": "Buff"}])
    # A structurally valid old configure response is not a status receipt.
    rows.append(rows[0])
    (root / "scenes.json").write_text(json.dumps(rows))
    argv = [str(binary), str(root), str(root)]
    env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root))
    if sys.platform == "darwin":
        sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
        from macos_fixture_policy import launch_fixture

        result = launch_fixture(argv, journey="hades.scene_contract", budgets={"hades.scene_contract": 15},
                                env=env, capture_output=True)
    else:
        result = subprocess.run(argv, timeout=30, env=env, capture_output=True)
    assert result.returncode == 0, result.stderr
    return [json.loads(line) for line in result.stdout.splitlines()]


def check(binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        en, zh, house, court, start, run, death, returned, menu, other, stale, summary = replay(binary, root)
        # The pending single-request envelope denotes unknown with no receipt.
        assert json.loads((root / "runtime-request.json").read_bytes()) == {
            "pid": 42, "identity": "scene-fixture", "method": "status",
        }
    assert en == {"language": "en", "ordered": {"catalog": [["Pet", "Pet"], ["Badge", "Badge"], ["Buff", "Buff"]],
                                                "resourceCatalog": [["MetaPoints", "MetaPoints"]]}}
    assert zh == {"language": "zh-CN", "ordered": {"catalog": [["Pet", "伙伴"], ["Badge", "信物"], ["Buff", "临时"]],
                                                  "resourceCatalog": [["MetaPoints", "黑暗"]]}}
    # #1473 ownership boundaries and #1523 waiting, unnamed hub and slot changes.
    temporary = "hades.warning.runOwnedReset"
    for index, (row, scene, owner, ready, reward, warning) in enumerate([
        (house, "house", "first", True, True, temporary), (court, "courtyard", "court", True, True, temporary),
        (start, "loading", "", False, False, None), (run, "run", "runner", True, True, None),
        (death, "loading", "runner", False, False, None), (returned, "house", "returned", True, True, temporary),
        (menu, "main_menu", "", False, False, None), (other, "house", "next-slot", True, True, temporary),
    ]):
        reply = row["reply"]
        assert reply["ok"] is True and reply["id"] == f"step-{index}"
        assert reply["targetScope"] == {"kind": "process", "pid": 42}
        state = reply["result"]
        assert state["scene"] == scene and state["status"] == ("ready" if ready else "waiting")
        assert state["target"] == {"heroId": owner} and state["heroReady"] is bool(owner)
        assert row["ready"] is ready and row["reward"] is reward, row
        assert row["temporaryWarning"] == warning
        assert row["rewardWarning"] == ("hades.warning.spawnedRewardReset" if warning else None)
    assert house["reply"]["result"]["resources"] == {"MetaPoints": 5}
    assert start["reply"]["result"]["resources"] == {"MetaPoints": 23}
    assert run["reply"]["result"]["features"] == {"infiniteMoney": True}
    assert run["reply"]["result"]["moneyLock"] == 71 and "world" in run["reply"]["result"]
    hub = returned["reply"]["result"]
    assert "world" not in hub and "roomName" not in hub and hub["moneyLock"] is None
    assert returned["checks"][0]["detail"] == "hades.scene.house"
    assert menu["reply"]["result"]["roomName"] is None
    assert other["reply"]["result"]["resources"] == {"MetaPoints": 73}
    assert other["traitWarnings"] == [None, None, temporary]
    # #1485: reject method mismatch after dispatch. The probe repeats each
    # request and checks byte-identical replies; exactly one read per ID.
    assert stale["ok"] is False and stale["error"]["code"] == "outcome_unknown" and "state" not in stale
    assert summary["trace"] == ["configure"] + ["status"] * 7 + ["configure"]
    assert summary["restart"]["error"]["code"] == "not_connected" and "state" not in summary["restart"]


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
    print("hades_scene_contract_ok")
