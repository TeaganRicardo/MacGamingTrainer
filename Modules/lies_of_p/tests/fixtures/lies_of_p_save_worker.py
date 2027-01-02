"""Actual pack Worker JSONL Save chain using only synthetic files.

The caller supplies a verified *fixture* pack built with deterministic native
transport. A separate fixture module declaration selects a unique absent
process and temporary save root; never run against the real game.
"""
import json
import shutil
from pathlib import Path
import uuid

from headless_worker import WorkerSession, stage_worker_localizations
from lies_of_p_save import prepare


def exercise(pack: Path, module: Path, base: Path):
    saves, members = prepare(base)
    (saves / "SaveData-5_Character_1.sav").unlink()  # separate sparse negative covered by direct suite
    root = base / "worker-fixture"
    root.mkdir()
    spec = json.loads((module / "module.json").read_text())
    name = "mgtlop" + uuid.uuid4().hex[:6]
    # The real Core Save target probe is used with a unique absent process;
    # the fixture transport is never asked to launch anything.
    spec["targetApplication"] = {"processName": name, "bundleIdentifier": "", "executablePathSuffix": name}
    spec["saveManagement"]["roots"][0]["path"] = "~/saves"
    # Actual Worker authority must come from its declaration, never a
    # fixture environment override. Preserve the declared flat resource paths.
    for name in ("save_rules.json", "item_names.json"):
        assert {"source": "data/" + name, "destination": name} in spec["appResources"], spec
        shutil.copy2(module / "data" / name, root / name)
    labels = json.loads((root / "item_names.json").read_text())["items"]["Consume_Throw_Gear"]
    manifest = root / "module.json"
    manifest.write_text(json.dumps(spec))
    stage_worker_localizations(module / "module.json", root)
    worker = pack / "worker/lies_of_p-worker"
    source = {"rootId": "local", "relativePath": "10001/SaveData-1_Character_1.sav"}
    sibling = {"rootId": "local", "relativePath": "10001/SaveData-1_Character_2.sav"}
    live = saves / "SaveData-1_Character_1.sav"

    with WorkerSession([worker, manifest, "--game", "lies_of_p"], home=base / "home", manifest=manifest) as session:
        def request(suffix, params, request_id=None):
            return {
                "id": request_id or f"save-{len(session.steps)}",
                "command": "save_editor_" + suffix,
                "params": params
            }

        def call(suffix, params=None, *, refused=False):
            reply = session.send(request(suffix, params or {}), timeout=40)
            assert reply["ok"] is not refused, (suffix, reply)
            return reply["error"] if refused else reply["result"]

        def open_source(snapshot=None):
            params = {"contract": 1, "source": source, "language": "en"}
            if snapshot is not None:
                params["snapshotId"] = snapshot
            opened = call("open", params)
            assert opened["target"] is None, opened
            own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
            call("target", own | {"target": sibling, "language": "en"}, refused=True)
            selected = call("target", own | {"target": source, "language": "en"})
            assert selected["target"] == source, selected
            return own

        def row(own):
            page = call("query", own | {"domain": "inventory", "language": "en", "limit": 200})
            row = next(r for r in page["rows"] if r["id"].startswith("item:0:"))
            assert page["baselineGeneration"] == own["baselineGeneration"], page
            return row

        inventory = call("inventory")
        assert inventory["defaultSource"] is None, inventory
        assert {item["relativePath"] for item in inventory["sources"]} == {source["relativePath"], sibling["relativePath"]}
        # A fresh publication at the same physical member invalidates the
        # draft's positional IDs, even if both save files parse successfully.
        stale = open_source()
        call("stage", stale | {"entryId": row(stale)["id"], "operation": "set", "value": 21})
        replacement = (base / "minimum.sav").read_bytes()
        live.write_bytes(replacement)
        assert call("apply", stale, refused=True)["code"] == "save_target_changed"
        assert call("target", stale | {"target": source}, refused=True)["code"] == "stale_baseline"
        assert call("review", stale)["count"] == 1
        assert live.read_bytes() == replacement
        call("close", {"workspaceId": stale["workspaceId"]})
        live.write_bytes(members[live.name])
        own = open_source()
        original = row(own)
        assert original["value"] == 12 and original["editable"] and original["name"] == labels["en"]
        page = call("query", own | {"domain": "inventory", "language": "zh-CN", "query": labels["en"], "limit": 200})
        assert len(page["rows"]) == 2 and all(item["name"] == labels["zh-CN"] for item in page["rows"])
        raw = call("query", own | {"domain": "inventory", "language": "en", "query": "Consume_Throw_Gear", "limit": 200})
        assert not raw["rows"], raw
        weapons = call("query", own | {"domain": "weapons", "language": "en", "limit": 200})["rows"]
        assert len(weapons) == 2 and sum(item["editable"] for item in weapons) == 1
        assert any(item["id"].endswith(":blade") and item["value"] == 2 for item in weapons)
        assert all(item["name"].startswith("Azure Dragon Crescent Glaive") for item in weapons)
        assert original["constraints"]["min"] == 1 and original["constraints"]["max"] == 30
        edit = {"entryId": original["id"], "operation": "set", "language": "en"}
        invalid = call("stage", own | edit | {"value": 31}, refused=True)
        assert invalid["presentation"] == "liesOfP.saveEditor.invalidCount", invalid
        assert live.read_bytes() == members[live.name]
        review = call("stage", own | edit | {"value": 1})
        assert review["count"] == 1 and live.read_bytes() == members[live.name], review
        apply_request = request("apply", own | {"language": "en", "allowRunning": True}, "minimum-apply")
        response = session.send(apply_request, timeout=40)
        assert response["ok"], response
        result = response["result"]
        assert result["verified"] and not result["runtimeReloaded"] and result["hot"] is False, result
        assert result["target"] == source, result
        assert live.read_bytes() == (base / "minimum.sav").read_bytes()
        # An identical request ID returns the actual cached receipt, not another write.
        assert session.send(apply_request, timeout=40) == response
        assert live.read_bytes() == (base / "minimum.sav").read_bytes()
        assert call("stage", own | edit | {"value": 2}, refused=True)["code"] == "stale_baseline"
        call("close", {"workspaceId": own["workspaceId"]})

        reopened = open_source()
        minimum = row(reopened)
        assert minimum["value"] == 1 and minimum["editable"], minimum
        assert minimum["constraints"]["min"] == 1, minimum
        raised = call("stage", reopened | edit | {"value": 2})
        assert raised["count"] == 1
        assert call("apply", reopened | {"language": "en"})["verified"]
        assert live.read_bytes() == (base / "raised.sav").read_bytes()
        reopened = open_source()
        raised = call("stage", reopened | edit | {"value": 21})
        assert raised["count"] == 1, raised
        receipt = call("apply", reopened | {"language": "en"})
        assert receipt["verified"] and receipt["target"] == source and not receipt["runtimeReloaded"], receipt
        assert live.read_bytes() == (base / "candidate.sav").read_bytes()
        for name, data in members.items():
            if name != live.name:
                assert (saves / name).read_bytes() == data, name

        # Use the original managed checkpoint as immutable source to build
        # a coupled edit to the same explicitly selected physical member.
        backup = open_source(result["previousSnapshotId"])
        assert row(backup)["value"] == 12
        stats = call("query", backup | {"domain": "progression", "language": "en", "limit": 200})["rows"]
        assert next(r for r in stats if r["id"] == "stat:E_VITALITY")["editable"]
        for entry, value in (("level", 15), ("humanityLevel", 3), ("stat:E_TENACITY", 1)):
            call("stage", backup | {"entryId": entry, "operation": "set", "language": "en", "value": value}, refused=True)
        weapon = next(item for item in weapons if item["id"].endswith(":blade"))["id"]
        for entry, value in (("stat:E_VITALITY", 3), ("stat:E_CAPACITY", 2), ("humanity", 243), (weapon, 4)):
            review = call("stage", backup | {"entryId": entry, "operation": "set", "value": value, "language": "en"})
        effect_values = {x["id"]: x["after"] for a in review["actions"] for x in a["effects"]}
        assert review["count"] == 4 and review["effectCount"] == 3 and effect_values == {
            "level": "15", "nextLevel": "902", "humanityLevel": "3"}, review
        assert call("apply", backup | {"language": "en"})["verified"]
        assert live.read_bytes() == (base / "progression.sav").read_bytes()
        reopened = open_source()
        assert row(reopened)["value"] == 12
        progression = call("query", reopened | {"domain": "progression", "language": "en", "limit": 200})["rows"]
        result_values = {r["id"]: r["value"] for r in progression}
        assert result_values["level"] == 15 and result_values["nextLevel"] == 902 and result_values["humanityLevel"] == 3
        call("close", {"workspaceId": reopened["workspaceId"]})
        # A backup row names each character's level, or both levels when its two copies differ.
        taken = session.send({"id": "backup", "command": "core.save.backup", "params": {}}, timeout=40)
        listed = session.send({"id": "list", "command": "core.save.list", "params": {}}, timeout=40)
        assert taken["ok"] and listed["ok"], (taken, listed)
        details = [row["nameDetails"] for row in listed["result"]["snapshots"]]
        assert ["SaveData-1: Level 10–15"] in details and ["SaveData-1: Level 10"] in details, details
        for name, data in members.items():
            if name != live.name:
                assert (saves / name).read_bytes() == data, name
    print("lies_of_p_save_worker_chain_ok")
