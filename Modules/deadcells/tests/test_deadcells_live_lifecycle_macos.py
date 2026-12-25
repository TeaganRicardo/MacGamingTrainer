# mgt-test: macos
"""Exercise Dead Cells' launch-owned lifecycle and repeated player actions through the Host."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402


WORKER = r"""
import json
import os
from pathlib import Path
import sys
import time

DEFAULTS = {
    "infiniteHealth": False, "stopGameTime": False, "noMalaise": False, "unlimitedJumps": False,
    "invincible": False, "noSkillCooldowns": False, "noKnockback": False, "unlimitedFlasks": False,
    "oneHitKills": False, "invisible": False, "rapidFire": False, "infiniteGold": False,
    "infiniteCells": False, "infiniteAmmo": False, "freeMovement": False,
    "ignoreDoorConditions": False, "revealHidden": False,
    "gameSpeed": 1.0, "movementSpeed": 1.0, "damageMultiplier": 1.0, "cellsMultiplier": 1,
    "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
    "blueprintDropChance": -1,
}
BOOL_FIELDS = (
    "lifeLock", "stopGameTime", "noMalaise", "unlimitedJumps", "invincible",
    "noSkillCooldowns", "noKnockback", "unlimitedFlasks", "oneHitKills", "invisible",
    "rapidFire", "infiniteGold", "infiniteCells", "infiniteAmmo", "freeMovement",
    "ignoreDoorConditions", "revealHidden", "extraJumpsOverridden",
)
NUM_FIELDS = (
    "gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier",
    "equipmentDropChance", "extraFoodDropChance", "extraGemDropChance",
    "blueprintDropChance", "extraJumps", "money",
)
CLEARED = {
    "lifeLock": False, "stopGameTime": False, "gameSpeed": 1, "movementSpeed": 1,
    "damageMultiplier": 1, "blueprintDropChance": -1, "invincible": False,
    "unlimitedJumps": False, "noMalaise": False, "cellsMultiplier": 1,
    "extraJumps": 2, "extraJumpsOverridden": False,
    "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
}

home = Path.home()
pid = 1234
mode = os.environ["MGT_DEADCELLS_FIXTURE_MODE"]
desired = dict(DEFAULTS)
effects = {
    "lifeLock": True, "stopGameTime": True, "gameSpeed": 0.25, "movementSpeed": 1.75,
    "damageMultiplier": 2.5, "blueprintDropChance": 20, "cellsMultiplier": 4,
    "equipmentDropChance": 80, "extraFoodDropChance": 50, "extraGemDropChance": 0,
}
if mode.startswith("restore-"):
    effects["movementSpeed"] = 1.0
connected = False
scroll_count = 0
collector_purchased = False
delayed_recheck = False
added = []


def row_value(name):
    if name in effects:
        return effects[name]
    return False if name in BOOL_FIELDS else 7


def ready_payload():
    rows = [{"id": name, "value": row_value(name)} for name in (*BOOL_FIELDS, *NUM_FIELDS)]
    token_file = home / "equipment-token"
    token = int(token_file.read_text(encoding="ascii")) if token_file.exists() else 2
    current = list(added) if token == 2 else []
    compatible = ["FireDamage", "Pierce", None][len(added)] if token == 2 else "Pierce"
    affix_catalog = {
        key: {
            "id": key, "title": key,
            "names": {"en": "Fixture " + key, "zh-CN": "测试 " + key},
            "category": "common",
        }
        for key in ("FireDamage", "Pierce")
    }
    weapon = {
        "slot": "weapon1", "token": token, "itemId": "QuickSword", "title": "Quick Sword",
        "names": {}, "level": 2, "quality": 0, "legendary": False, "canMakeLegendary": True,
        "ranged": False,
        "affixes": [affix_catalog[key] for key in current],
        "inactiveAffixes": [],
        "compatibleAffixes": [compatible] if compatible else [],
    }
    amulet = {
        "slot": "amulet", "token": 3, "itemId": "Amulet", "title": "Amulet",
        "names": {}, "level": 5, "quality": 0, "legendary": False, "canMakeLegendary": False,
        "ranged": False, "affixes": [], "inactiveAffixes": [],
        "compatibleAffixes": ["Pierce"],
    }
    collector = None
    if (home / "collector-open").exists():
        collector = {
            "menuID": 66, "id": "QuickSword", "cost": 20,
            "investedCells": 0 if collector_purchased else 3,
            "unlocked": collector_purchased, "available": not collector_purchased,
            "choice": {"id": "QuickSword", "title": "Quick Sword", "names": {}},
        }
    live = {
        "phase": "ready", "pid": pid, "runId": 12, "rows": rows,
        "equipment": [weapon, amulet],
        "compatibleAffixChoices": affix_catalog,
        "permanentRunes": {"profileGeneration": 7, "grants": []},
    }
    if collector is not None:
        live["collectorSelection"] = collector
    if mode.startswith(("restore-", "held-")) or mode in ("title-screen-ready-races", "title-screen-discovery-race") or (mode.startswith("scroll-unknown") and pid == 4321):
        live["preferencesPending"] = not (home / "applied").exists()
    return {"connected": True, "live": live}


def reply(request_id, ok=True, result=None, error=None, scope=None):
    payload = {
        "type": "result", "id": request_id, "protocolVersion": 6, "gameID": "deadcells",
        "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": ok,
        "targetScope": scope or {"kind": "independent"},
    }
    if ok:
        payload["result"] = result if result is not None else {}
    else:
        payload["error"] = error
    return json.dumps(payload)


def log_live(command, params):
    with (home / "live-requests.log").open("a", encoding="ascii") as trace:
        suffix = ":readOnly" if params == {"readOnly": True} else ""
        trace.write(command + suffix + "\n")


for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": "deadcells", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": "deadcells"}}}), flush=True)
        continue
    req_id = request["id"]
    command = request["command"]
    params = request.get("params") or {}
    if command.startswith("live_"):
        log_live(command, params)

    if command == "status":
        out = reply(req_id, result={"connected": connected, "desired": dict(desired)}, scope={"kind": "observation"})
    elif command == "core.save.apply_staged":
        out = reply(req_id, result={})
    elif command == "item_description_catalog":
        out = reply(req_id, result={"itemDescriptions": {}})
    elif command == "set_desired":
        field, value = params["feature"], params["value"]
        if field == "gameSpeed":
            with (home / "speed-desired-requests.log").open("a", encoding="ascii") as trace:
                trace.write(json.dumps(value) + "\n")
        desired[field] = value
        if value == 2.75:
            with (home / "lost.log").open("a", encoding="ascii") as trace:
                trace.write("lost\n")
            os._exit(17)
        out = reply(req_id, result={"desired": dict(desired)})
    elif command == "restore_desired":
        with (home / "restored.jsonl").open("a", encoding="ascii") as trace:
            trace.write(json.dumps(params) + "\n")
        for key, value in params.items():
            if key in desired:
                desired[key] = value
        out = reply(req_id, result={"connected": connected, "desired": dict(desired)}, scope={"kind": "observation"})
    elif command == "disable_all":
        desired = dict(DEFAULTS)
        out = reply(req_id, result={"desired": dict(desired)})
    elif command == "save_profile":
        profiles_file = home / "profiles.json"
        profiles = json.loads(profiles_file.read_text(encoding="utf-8")) if profiles_file.exists() else {}
        profiles[params["name"]] = {"desired": dict(desired), "shortcuts": params.get("shortcuts", {})}
        profiles_file.write_text(json.dumps(profiles), encoding="utf-8")
        out = reply(req_id, result={"profiles": sorted(profiles.keys()), "saved": params["name"]})
    elif command == "load_profile":
        profiles = json.loads((home / "profiles.json").read_text(encoding="utf-8"))
        entry = profiles[params["name"]]
        desired = dict(entry["desired"])
        out = reply(req_id, result={"desired": dict(desired), "shortcuts": entry.get("shortcuts", {})})
    elif command == "live_launch":
        connected = False
        awaiting_observation = mode.startswith("scroll-unknown") and (home / "process-exited").exists()
        pid = 4321 if awaiting_observation else 1234
        (home / ("candidate.pid" if awaiting_observation or mode == "title-screen-discovery-race" else "native.pid")).write_text(str(pid), encoding="ascii")
        out = reply(req_id, result={"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False})
    elif command == "live_apply_preferences":
        assert (mode.startswith(("restore-", "held-")) or mode in ("title-screen-ready-races", "title-screen-discovery-race") or pid == 4321)
        assert params == {"pid": pid, "runId": 12}, params
        (home / "applied").touch()
        if mode == "restore-lost":
            os._exit(17)
        if mode == "restore-mismatch":
            out = reply(req_id, ok=False, error={"code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"},
                        scope={"kind": "process", "pid": pid})
        else:
            effects.update(lifeLock=desired["infiniteHealth"], movementSpeed=desired["movementSpeed"],
                           gameSpeed=desired["gameSpeed"])
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_disable":
        if mode == "disconnect-refused":
            out = reply(
                req_id, ok=False,
                error={"code": "action_unavailable", "presentation": "deadcells.live.actionUnavailable"},
                scope={"kind": "process", "pid": pid},
            )
        elif mode in ("unknown", "disconnect-unknown"):
            out = reply(
                req_id, ok=False,
                error={"code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"},
                scope={"kind": "process", "pid": pid},
            )
        else:
            effects.update(CLEARED)
            connected = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
        if mode.startswith("disconnect-"):
            (home / "held-disable").touch()
            deadline = time.monotonic() + 8
            while not (home / "release-disable").exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert (home / "release-disable").exists(), "disable"
            if mode == "disconnect-eof":
                os._exit(17)
    elif command == "core.runtime.recover_outcome":
        out = reply(req_id, result={"requestId": params["requestId"], "settled": False})
    elif command == "live_add_scroll":
        scroll_count += 1
        with (home / "scroll-requests.jsonl").open("a", encoding="ascii") as stream:
            stream.write(json.dumps({"id": req_id, "params": params}) + "\n")
        if scroll_count == 1:
            release = home / "release-scroll"
            deadline = time.monotonic() + 8
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert release.exists(), "Host fixture did not release the first scroll receipt"
        connected = True
        if mode.startswith("scroll-unknown"):
            out = reply(req_id, ok=False, error={"code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"},
                        scope={"kind": "process", "pid": pid})
        else:
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_complete_collector":
        assert not collector_purchased and (home / "collector-open").exists()
        assert params == {"runId": 12, "profileGeneration": 7, "menuID": 66, "id": "QuickSword"}
        collector_purchased = True
        out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_set":
        with (home / "set-requests.jsonl").open("a", encoding="ascii") as stream:
            stream.write(json.dumps(params) + "\n")
        if mode == "multiplier-feedback":
            marker = home / "hold-multiplier-reply"
            deadline = time.monotonic() + 5
            while marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not marker.exists(), "held live receipt timed out"
            scope = {"kind": "process", "pid": pid}
            if (home / "reject-multiplier").exists():
                out = reply(req_id, ok=False,
                            error={"code": "action_unavailable", "presentation": "deadcells.live.actionUnavailable"},
                            scope=scope)
            elif (home / "unknown-multiplier").exists():
                out = reply(req_id, ok=False, error={
                    "code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown", "outcomeUnknown": True,
                }, scope=scope)
            else:
                if not (home / "mismatch-multiplier").exists():
                    effects[params["field"]] = params["value"]
                out = reply(req_id, result=ready_payload(), scope=scope)
        else:
            effects[params["field"]] = params["value"]
            if params["field"] == "extraJumps":
                effects["extraJumpsOverridden"] = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_affix":
        expected = ["FireDamage", "Pierce"][len(added)]
        assert params == {"runId": 12, "action": "add", "slot": "weapon1", "token": 2, "id": expected}
        added.append(expected)
        out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command in ("live_state", "live_observe"):
        if mode == "restore-read-lost" and not (home / "lost-read").exists():
            (home / "lost-read").touch()
            os._exit(17)
        if command == "live_observe" or params == {"readOnly": True}:
            if mode in ("scroll-reused", "scroll-reused-overlap"):
                if not delayed_recheck:
                    delayed_recheck = True
                    out = reply(
                        req_id,
                        result={"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                        scope={"kind": "process", "pid": pid},
                    )
                else:
                    connected = False
                    out = reply(
                        req_id,
                        result={"live": {"phase": "stopped", "rows": []}, "connected": False},
                        scope={"kind": "observation"},
                    )
            else:
                if mode.startswith("disconnect-"):
                    effects["extraJumps"] = 9
                else:
                    effects["gameSpeed"] = 0.5
                connected = True
                out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
        elif (home / "refusal").exists():
            out = reply(req_id, ok=False, error=json.loads((home / "refusal").read_text()),
                        scope={"kind": "process", "pid": pid})
        elif (home / "title-screen").exists():
            connected = False
            out = reply(
                req_id,
                result={"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                scope={"kind": "process", "pid": pid},
            )
        elif (home / "miss-one-status").exists():
            (home / "miss-one-status").unlink()
            out = reply(
                req_id,
                result={"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                scope={"kind": "process", "pid": pid},
            )
        else:
            connected = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    else:
        raise AssertionError(f"unexpected command: {command}")

    if mode.startswith("held-") and command in ("disable_all", "load_profile"):
        assert not connected
        (home / "committed.jsonl").write_text(json.dumps(desired), encoding="ascii")
        release = home / "release-settings"
        deadline = time.monotonic() + 8
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert release.exists(), "settings receipt not released by Host"

    if mode in ("title-screen-ready-races", "title-screen-discovery-race") and (home / "hold-ready-reply").exists() and command in ("live_state", "set_desired"):
        (home / "ready-held").touch()
        deadline = time.monotonic() + 8
        while not (home / "ready-release").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert (home / "ready-release").exists(), "readiness race receipt was not released"

    print(out, flush=True)
"""


HOST_OBSERVATION_WORKER = r"""
# Handwritten Host replies for transitions and occupied admission; no game fixture.
import json
import os
from pathlib import Path
import sys
import time


def gear(slot, token, item):
    return {
        "slot": slot, "token": token, "itemId": item, "title": item, "names": {}, "level": 7,
        "quality": 1, "legendary": False, "canMakeLegendary": True, "ranged": False,
        "affixes": [], "inactiveAffixes": [],
    }


assert sys.flags.isolated and sys.flags.no_site
occupied = os.environ["MGT_DEADCELLS_FIXTURE_MODE"] == "occupied"
home = Path.home()
advance = home / "advance"
run, profile, gold = 12, 41, 7
both = ["IceShield", "Whip"]
choices = both
equipment = [gear("weapon1", 2, "QuickSword"), gear("backpack", 3, "BeginnerBow")]
running = False
for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": "deadcells", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": "deadcells"}}}), flush=True)
        continue
    command = request["command"]
    step = None
    scope = {"kind": "independent"}
    if command.startswith("live_"):
        assert not occupied, f"Occupied ownership unexpectedly reached the worker: {command}"
        with (home / "live-requests.log").open("a") as trace:
            trace.write(command + "\n")
    if command in ("status", "core.save.apply_staged"):
        result = {}
    elif command == "item_description_catalog":
        result = {"itemDescriptions": {}}
    elif command == "live_launch":
        running = True
        (home / "native.pid").write_text("1234")
        result = {"connected": False, "live": {"phase": "waiting", "pid": 1234, "rows": []}}
    elif command in ("live_state", "live_set"):
        if command == "live_set":
            with (home / "set-requests.jsonl").open("a") as trace:
                trace.write(json.dumps(request["params"]) + "\n")
            gold = request["params"]["value"]
        elif advance.exists():
            step = advance.read_text()
            advance.unlink()
            if step == "discovery":
                choices = ["IceShield"]
            elif step == "slot":
                equipment[0] = gear("weapon1", 8, "IceShield")
            elif step == "profile":
                profile, choices = 42, ["Whip"]
            elif step == "run":
                run, gold, choices = 13, 11, both
                equipment = equipment[:1]
            elif step == "exit":
                running = False
        if running:
            scope = {"kind": "process", "pid": 1234}
            result = {"connected": True, "live": {
                "phase": "ready", "pid": 1234, "runId": run, "rows": [{"id": "money", "value": gold}],
                "permanentRunes": {"profileGeneration": profile, "grants": []},
                "blueprintDiscovery": {"choices": [{"id": key, "title": key} for key in choices]},
                "equipment": equipment,
            }}
        else:
            scope = {"kind": "observation"}
            result = {"connected": False, "live": {"phase": "stopped", "rows": []}}
    else:
        raise AssertionError(command)
    encoded = json.dumps({
        "type": "result", "id": request["id"], "protocolVersion": 6, "gameID": "deadcells",
        "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True, "result": result, "targetScope": scope,
    })
    if step:
        # Freeze the reply before the Host queues an edit or changes selection.
        (home / f"held-{step}").touch()
        release = home / f"release-{step}"
        deadline = time.monotonic() + 8
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert release.exists(), step
    print(encoded, flush=True)
"""


def main() -> None:
    module = json.loads((ROOT / "Modules/deadcells/module.json").read_text(encoding="utf-8"))
    protocol = str(module["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-lifecycle-") as directory:
        temp = Path(directory).resolve()
        harness = temp / "Harness.swift"
        worker = temp / "worker.py"
        binary = temp / "deadcells-lifecycle"
        harness.write_text((Path(__file__).with_name("fixtures") / "LiveLifecycleJourney.swift").read_text(), encoding="utf-8")
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol), encoding="utf-8")
        feedback_assets = temp / "multiplier-assets"
        tables = feedback_assets / "Modules/deadcells"
        tables.mkdir(parents=True)
        for table in (ROOT / "Modules/deadcells/frontend/Presentation/Localization").glob("deadcells.*.json"):
            shutil.copyfile(table, tables / table.name)
        for language in ("en", "zh-CN"):
            shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", temp / f"{language}.lproj")
        build_offline_fixture(
            "deadcells_host_lifecycle",
            games=("deadcells",),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                ROOT / "tests/fixtures/swift/SpeedFeedbackFixture.swift",
                harness,
            ],
            output=binary,
            cwd=temp,
        )
        for mode in (
            "multiplier-feedback",
            "restore-success",
            "restore-mismatch",
            "restore-lost",
            "restore-read-lost",
            "scroll-unknown",
            "scroll-unknown-card",
            "held-profile",
            "held-newer",
            "held-reset",
            "host-transitions",
            "occupied",
            "disconnect-eof",
            "disconnect-refused",
            "disconnect-late",
            "disconnect-unknown",
            "scroll-reused",
            "scroll-reused-overlap",
            "scroll-late-launch",
            "scroll-replaced",
            "clean",
            "unknown",
            "title-screen",
            "title-screen-unknown",
            "title-screen-ready-races",
            "title-screen-discovery-race",
        ):
            home = temp / mode
            home.mkdir()
            passive = mode in ("host-transitions", "occupied")
            script = worker
            if passive:
                script = home / "host-observation.py"
                script.write_text(HOST_OBSERVATION_WORKER.replace("__MODULE_PROTOCOL__", protocol), encoding="utf-8")
            result = launch_fixture(
                [str(binary), FixtureWorker(sys.executable), str(script)],
                journey=f"deadcells.live_lifecycle.{mode}",
                provisional=True,
                diagnostics=[
                    home / "host.log",
                    home / "live-requests.log",
                    home / "scroll-requests.jsonl",
                    home / "set-requests.jsonl",
                ],
                cwd=temp,
                env={
                    **os.environ,
                    "HOME": str(home),
                    "CFFIXED_USER_HOME": str(home),
                    "TMPDIR": str(home),
                    "MGT_DEADCELLS_FIXTURE_MODE": mode,
                    **({"MGT_MODULE_RESOURCES_ROOT": str(feedback_assets)} if mode == "multiplier-feedback" else {}),
                    "PYTHONDONTWRITEBYTECODE": "1",
                },
                text=True,
                capture_output=True,
            )
            log = home / "host.log"
            assert result.returncode == 0 and "deadcells_live_lifecycle_fixture_ok" in result.stdout, (
                mode,
                result.stdout,
                result.stderr,
                log.read_text(encoding="utf-8") if log.exists() else "",
                (home / "live-requests.log").read_text(encoding="ascii") if (home / "live-requests.log").exists() else "",
            )
            if mode == "multiplier-feedback":
                marker = "deadcells_live_multiplier_receipts_bilingual_ok"
                assert marker in result.stdout.splitlines(), result.stdout
                writes = [json.loads(line) for line in (home / "set-requests.jsonl").read_text().splitlines()]
                assert writes == [
                    {"field": "movementSpeed", "value": 1.25}, {"field": "damageMultiplier", "value": 1.5},
                    {"field": "cellsMultiplier", "value": 2},
                    {"field": "money", "value": 4321}, {"field": "movementSpeed", "value": 2.0},
                    {"field": "damageMultiplier", "value": 2.0}, {"field": "cellsMultiplier", "value": 3},
                ], writes
                assert [type(row["value"]) for row in writes] == [float, float, int, int, float, float, int], writes
                print(marker)
                continue
            if mode == "scroll-reused-overlap":
                marker = "deadcells_scroll_reused_overlap_read_only_ok"
                assert marker in result.stdout.splitlines(), result.stdout
                print(marker)
            if mode.startswith("restore-"):
                assert (home / "applied").exists() == (mode != "restore-read-lost")
                continue
            if mode.startswith("held-"):
                snapshot = json.loads((home / "committed.jsonl").read_text())
                replay = [json.loads(row) for row in (home / "restored.jsonl").read_text().splitlines()]
                assert snapshot["infiniteHealth"] is False and snapshot["gameSpeed"] == 1
                assert snapshot["movementSpeed"] == (1.25 if mode == "held-profile" else 1)
                assert replay == [{**snapshot, "gameSpeed": 1.5 if mode == "held-newer" else 1}]
                assert (home / "applied").exists()
                continue
            if mode == "host-transitions":
                sets = [json.loads(line) for line in (home / "set-requests.jsonl").read_text().splitlines()]
                assert sets == [{"field": "money", "value": 73}], sets
                continue
            if mode == "occupied":
                assert not (home / "live-requests.log").exists()
                continue
            if mode.startswith("title-screen"):
                continue
            if mode == "clean":
                assert (home / "lost.log").read_text().splitlines() == ["lost"]
                restored = [json.loads(line) for line in (home / "restored.jsonl").read_text().splitlines()]
                assert [(s["infiniteHealth"], s["movementSpeed"], s["gameSpeed"]) for s in restored] == [
                    (True, 1.75, 1),
                    (False, 1, 1),
                    (True, 1.75, 1),
                ], restored
                sets = [
                    json.loads(row) for row in (home / "set-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert sets == [
                    {"field": field, "value": True}
                    for field in ("invincible", "unlimitedJumps", "noMalaise", "lifeLock")
                ] + [{"field": "lifeLock", "value": False}, {"field": "extraJumps", "value": 5}], sets
            if mode == "unknown":
                marker = "deadcells_speed_disabled_stale_drag_no_write_ok"
                assert marker in result.stdout, result.stdout
                print(marker)
            if mode != "unknown" and not mode.startswith("disconnect-"):
                records = [
                    json.loads(row) for row in (home / "scroll-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert len(records) == 1 and records[0]["params"] == {"runId": 12}, records
    print("deadcells_live_lifecycle_test_ok")


if __name__ == "__main__":
    main()
