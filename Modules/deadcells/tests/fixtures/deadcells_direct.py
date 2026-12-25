"""Connect a Swift worker with the Direct live route to an owned Intel process, then read and set values.

The process stands in for Dead Cells at the points Direct touches (its main
executable UUID, libSDL2's SDL_GL_SwapWindow on the first thread) and the
packaged library stands in for CommandMailbox.c on Core's real rendezvous."""

import base64
import hashlib
import json
from pathlib import Path
import plistlib
import select
import shutil
import struct
import subprocess
import sys
import time
from uuid import UUID, uuid4
import zlib

MODULE = Path(__file__).resolve().parents[2]
ROOT = MODULE.parents[1]
FIXTURES = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(FIXTURES)]
from macho_uuid import CPU_TYPE_X86_64, macho_slice_uuid  # noqa: E402
from direct_peer_session import OwnedDirectSession, send_direct_request, read_direct_reply, read_direct_frame  # noqa: E402
from offline_contract import translations_mo  # noqa: E402

RESOURCES = ("workshop/rules.json", "editor/labels.json", "editor/settings_fields.json",
             "editor/binary/enum_layouts.json")


def catalog_pak():
    """The installed res.pak the worker's live catalog reads."""
    rows = {
        "level": [
            {"id": "PrisonStart", "name": "PrisonStart", "nextLevels": [{"level": "Giant"}, {"level": "Locked"}]},
            {"id": "Giant", "name": "Giant", "dlc": "RiseOfTheGiant"},
            {"id": "Locked", "name": "Locked", "dlc": "TheBadSeed"},
        ],
        "item": [
            {"id": "QuickSword", "group": 4, "name": "QuickSword", "droppable": True},
            {"id": "PaidWhip", "group": 5, "name": "PaidWhip", "droppable": True, "dlc": "RiseOfTheGiant"},
            {"id": "LockedAxe", "group": 5, "name": "LockedAxe", "droppable": True, "dlc": "TheBadSeed"},
            {"id": "Poison", "group": 12, "name": "Poison", "tier1": "Tactical"},
            {"id": "Frenzy", "group": 12, "name": "Frenzy"},
        ],
        "affix": [
            {"id": "Fire", "group": 2, "desc": "Fire"},
            {"id": "Freeze", "group": 3, "desc": "Freeze"},
            {"id": "Inactive1", "group": 0, "desc": "Inactive1"},
        ],
    }
    names = {
        "en": {"QuickSword": "Quick Sword", "Fire": "Fire", "Freeze": "Freeze", "Inactive1": "Inactive",
               "Poison": "Poison", "Frenzy": "Frenzy"},
        "zh-CN": {"QuickSword": "快剑"},
    }
    payload = bytearray()

    def entry(name, data):
        raw = name.encode()
        payload.extend(data)
        return bytes((len(raw),)) + raw + b"\0" + struct.pack("<III", len(payload) - len(data), len(data),
                                                              zlib.adler32(data))

    database = json.dumps({"sheets": [{"name": sheet, "lines": values} for sheet, values in rows.items()]}).encode()
    directory = b"\0\1" + struct.pack("<I", 2) + entry("data.cdb", database)
    directory += b"\x04lang\1" + struct.pack("<I", 2)
    directory += entry("main.en.mo", translations_mo(names["en"], "<"))
    directory += entry("main.zh.mo", translations_mo(names["zh-CN"], ">")) + b"DATA"
    return struct.pack("<3sBII", b"PAK", 0, 12 + len(directory), len(payload)) + directory + payload


def prepare(root):
    """Build the owned game, its libSDL2 and the packaged library under a disposable module."""
    compiler = shutil.which("cc")
    assert compiler, "A C compiler is required to build the Dead Cells Direct fixture"
    metadata = json.loads((MODULE / "module.json").read_bytes())
    process = "mgt" + root.name[-8:]
    suffix = f"Dead Cells/{process}"
    metadata["targetApplication"].update(processName=process, executablePathSuffix=suffix)
    binary = root / suffix
    binary.parent.mkdir(parents=True)
    sdl = binary.parent / "libSDL2-2.0.0.dylib"
    subprocess.run([compiler, "-arch", "x86_64", "-dynamiclib", "-install_name", "@executable_path/" + sdl.name,
                    FIXTURES / "direct_session_sdl.c", "-o", sdl], check=True)
    subprocess.run([compiler, "-arch", "x86_64", FIXTURES / "direct_session_target.c", sdl, "-o", binary], check=True)
    # Without this entitlement macOS asks the person at the Mac to approve each attach.
    entitlements = root / "entitlements.plist"
    entitlements.write_bytes(plistlib.dumps({"com.apple.security.get-task-allow": True}))
    subprocess.run(["codesign", "--sign", "-", "--entitlements", entitlements, binary], check=True, capture_output=True)
    uuid = macho_slice_uuid(binary, target_cputype=CPU_TYPE_X86_64)
    metadata["supportedBuild"]["uuid"] = uuid
    (root / "module.json").write_text(json.dumps(metadata))
    for name in RESOURCES:
        resource = Path("data") / name
        (root / resource.parent).mkdir(parents=True, exist_ok=True)
        shutil.copyfile(MODULE / resource, root / resource)
    # Supply a synthetic hlboot.dat beside the target and its matching direct
    # overlay patch recipe so DeadCellsDirect.materializeOverlay() exercises
    # real SHA-256 verification, patching, temp-file handoff, and cleanup.
    stock_hlboot = b"HLB\x04SYNTHETIC_DIRECT_SESSION_HLBOOT"
    slim_overlay = b"HLB\x04SYNTHETIC_DIRECT_SESSION_OVERLAY"
    (binary.parent / "hlboot.dat").write_bytes(stock_hlboot)
    patch_recipe = {
        "abiVersion": 1,
        "sourceSHA256": hashlib.sha256(stock_hlboot).hexdigest(),
        "overlaySHA256": hashlib.sha256(slim_overlay).hexdigest(),
        "patches": [[len(b"HLB\x04SYNTHETIC_DIRECT_SESSION_"), len(stock_hlboot),
                     base64.b64encode(b"OVERLAY").decode("ascii")]],
    }
    (root / "data/direct_overlay_patch.json").write_text(json.dumps(patch_recipe))
    archive = root / "Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak"
    archive.parent.mkdir(parents=True, exist_ok=True)
    archive.write_bytes(catalog_pak())
    helper = root / "native/libMGTDeadCellsCommandMailbox.dylib"
    helper.parent.mkdir()
    build = ",".join(str(n) for n in UUID(uuid).bytes)
    subprocess.run([compiler, "-arch", "x86_64", "-dynamiclib", "-Wall", "-I", ROOT / "Native/CommandMailbox",
                    f"-DMGT_SUPPORTED_GAME_UUID_BYTES={build}", FIXTURES / "direct_session_consumer.c",
                    "-o", helper], check=True)
    return binary


class Session(OwnedDirectSession):
    def __init__(self, root, target):
        super().__init__(root, target, "deadcells", "direct-request.json", peer_description="Dead Cells Intel peer")
        self.requests = 0

    def request(self, worker, command, **params):
        self.requests += 1
        name = f"{command}-{self.requests}"
        send_direct_request(worker, dict(command=command, id=name, params=params))
        return read_direct_reply(worker, name)

    def read(self, worker, *, money=None, run=12, **values):
        """A status read that reached the game; only observed values are shown."""
        row = self.request(worker, "live_state")
        assert row["ok"] and row["targetScope"] == {"kind": "process", "pid": self.peer.pid}, row
        state = row["result"]
        assert state["connected"] and not self.marker.exists(), state
        return check_worker_live(state["live"], self.peer.pid, money=money, run=run, **values)

    def failure(self, worker, command, code, **params):
        row = self.request(worker, command, **params)
        assert not row["ok"] and row["error"]["code"] == code, row
        return row

    def earlier_unknown(self, worker, command, **params):
        """Refused without sending anything, because an earlier command is unresolved. Only this code makes the Host
        lock the game, also when the record is from before the App restarted."""
        before = self.marker.read_bytes()
        refused = self.failure(worker, command, "outcome_unknown", **params)["error"]
        assert refused["presentation"] == "host.backend.error.targetOutcomeUnknown" and refused["earlierAction"] is True, refused
        assert self.marker.read_bytes() == before

    def pending(self, method):
        record = json.loads(self.marker.read_bytes())
        assert record["pid"] == self.peer.pid and record["method"] == method, record
        assert record.get("outcome", "unknown") == "unknown", record
        return self.marker.read_bytes()

    def touch(self, *names):
        for name in names:
            (self.root / name).touch()

    def remove(self, *names):
        for name in names:
            (self.root / name).unlink()


def check_live(live, pid, *, money=None, run=12, gameTimeS=321.25, stopGameTime=False):
    assert live["phase"] == "ready" and live["pid"] == pid and live["runId"] == run, live
    values = {row["id"]: row["value"] for row in live["rows"]}
    assert [row["id"] for row in live["rows"]] == [
        "money", "cells", "debt", "life", "maxLife", "curseCounter", "gameTimeS", "stopGameTime"], live
    assert {row["id"] for row in live["rows"] if row["editable"]} == {"money", "gameTimeS", "stopGameTime"}, live
    assert values["cells"] == 1 and values["life"] == 90 and values["maxLife"] == 100, live
    assert values["debt"] == 40 and values["curseCounter"] == 3, live
    assert values["gameTimeS"] == gameTimeS and values["stopGameTime"] is stopGameTime, live
    assert money is None or values["money"] == money, live
    assert live["encounter"] == {"sceneId": 35, "levelId": "PrisonStart", "mapRevealed": False}, live
    return values["money"]


def check_worker_live(live, pid, *, money=None, run=12, gameTimeS=321.25, stopGameTime=False, cells=1,
                      curse=3, heroInfection=12.5, mutations=(), healings=2, gameSpeed=1.0, ammo=7):
    assert live["phase"] == "ready" and live["pid"] == pid and live["runId"] == run, live
    rows = live["rows"]
    values = {row["id"]: row["value"] for row in rows}
    assert len(rows) == 47 and rows[-1]["id"] == "extraJumpsOverridden", rows
    assert {row["id"] for row in rows if row["editable"]} == {
        "money", "cells", "debt", "life", "healings", "tacticTier", "brutalityTier", "survivalTier",
        "curseCounter", "heroInfection", "gameTimeS", "stopGameTime", "lifeLock", "gameSpeed",
        "unlimitedJumps", "invincible", "noSkillCooldowns", "noKnockback", "unlimitedFlasks",
        "oneHitKills", "invisible", "rapidFire", "infiniteGold", "infiniteCells", "infiniteAmmo",
        "blueprintDropChance", "scrollFragments", "freeMovement", "movementSpeed", "damageMultiplier",
        "cellsMultiplier", "equipmentDropChance", "extraFoodDropChance", "extraGemDropChance",
        "ignoreDoorConditions", "extraJumps", "revealHidden",
    }, rows
    assert values["cells"] == cells and values["life"] == 90 and values["maxLife"] == 100, values
    assert values["debt"] == 40 and values["curseCounter"] == curse and values["healings"] == healings
    assert values["heroInfection"] == heroInfection and values["gameSpeed"] == gameSpeed, values
    assert values["gameTimeS"] == gameTimeS and values["stopGameTime"] is stopGameTime, values
    assert money is None or values["money"] == money, values
    assert live["encounter"] == {"sceneId": 35, "levelId": "PrisonStart", "remainingEnemies": None,
                                  "totalEnemies": None, "mapRevealed": False, "shopRerollAvailable": True}, live
    assert live["ownedDlc"] == ["RiseOfTheGiant"] and live["mutations"] == list(mutations), live
    assert live["loadout"] == [{
        "slot": "weapon1", "token": 2, "itemId": "QuickSword", "level": 2, "affixes": ["QualityUp", "Fire"],
        "inactiveAffixes": ["Inactive1"], "compatibleAffixes": ["Fire", "Freeze"],
    }], live["loadout"]
    assert live["ammunition"] == {"weapon1": {"current": ammo, "capacity": 12, "token": 2}}, live["ammunition"]
    equipment = live["equipment"]
    assert len(equipment) == 1 and equipment[0]["title"] == "Quick Sword", equipment
    assert equipment[0]["quality"] == 1 and equipment[0]["legendary"] is False, equipment
    assert equipment[0]["canMakeLegendary"] is True and equipment[0]["ranged"] is False, equipment
    assert [affix["id"] for affix in equipment[0]["affixes"]] == ["Fire"], equipment
    assert [affix["id"] for affix in equipment[0]["inactiveAffixes"]] == ["Inactive1"], equipment
    assert [choice["id"] for choice in live["exitChoices"]] == ["Giant"], live["exitChoices"]
    assert [choice["id"] for choice in live["mutationChoices"]] == ["Poison", "Frenzy"], live
    assert [choice["id"] for choice in live["activeMutations"]] == list(mutations), live
    assert [choice["id"] for choice in live["spawnChoices"]] == ["QuickSword", "PaidWhip"], live
    assert live["blueprintDiscovery"] == {"choices": []}, live.get("blueprintDiscovery")
    assert live["collectorSelection"] is None and live["wardrobeWitness"] is None, live
    assert "outfitSelection" not in live and "headSelection" not in live, live
    assert live["spawnedItem"] is None and live["spawnedLevel"] is None, live
    grants = live["permanentRunes"]["grants"]
    assert [grant["id"] for grant in grants] == ["LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey"]
    assert all(grant["available"] and not grant["owned"] and not grant["active"] for grant in grants)
    assert all(grant["choice"] is None for grant in grants)
    assert live["permanentRunes"]["profileGeneration"] == 1, live["permanentRunes"]
    return values["money"]


def refusals(session, worker):
    """Only a trusted read connects. A definite refusal releases the game without a mailbox; only a missed frame is
    tried again."""
    with session.start(worker) as first:
        # Losing a launch or observe reply raises no restart lock, so neither may touch the game.
        # The game runs, so a launch opens nothing.
        running = session.failure(first, "live_launch", "game_running")
        assert running["error"]["presentation"] == "host.backend.error.gameRunning", running
        for command, params in (("live_observe", {}), ("live_state", {"readOnly": True})):
            apart = session.request(first, command, **params)
            assert apart["ok"] and apart["result"]["live"] == {"phase": "stopped", "rows": []}, apart
            assert not session.traced() and not session.marker.exists()
        session.touch("refuse")
        refused = session.failure(first, "live_state", "incompatible")
        assert refused["error"]["presentation"] == "deadcells.live.unsupportedBuild", refused
        assert not session.marker.exists()
        session.assert_running()
        session.remove("refuse")
        # The same game is not stopped again for the same answer.
        session.failure(first, "live_state", "incompatible")
        assert not session.traced()
    with session.start(worker) as second:
        session.touch("loading")
        waiting = session.failure(second, "live_state", "runtime_not_ready")
        assert waiting["error"]["presentation"] == "deadcells.live.waitingForRun", waiting
        assert not session.marker.exists()
        session.remove("loading")
        session.assert_running()
        # The first worker's refusal did not reach this one, and a missed frame is tried again.
        session.read(second, money=606)
        assert session.line() == "bootstrapped"
        assert session.line().split()[0] == "connected"
        assert session.line() == "delivered 1"
        session.assert_running()


def journey(session, worker, report):
    """Reads, scalar writes, preferences, run actions, a run change, the menu, layout drift, a warm worker and a
    lost receipt."""
    line = session.line
    with session.start(worker) as first:
        # Activate the real Worker lifecycle sideband on the existing Direct
        # journey; observe command completion and byte-2 hints on one socket.
        target_file = session.root / "lifecycle-v1.json"
        module_version = json.loads((session.root / "module.json").read_bytes())["protocolVersion"]

        def target(pid):
            token = str(uuid4()).upper()
            staged = target_file.with_suffix(".tmp")
            staged.write_text(json.dumps(dict(subscription=token, running=True, pid=pid)))
            staged.chmod(0o600)
            staged.replace(target_file)
            return token

        def event(token, sequence, signal):
            received = json.loads(read_direct_frame(first, timeout=5, description=f"Dead Cells lifecycle {signal}"))
            assert received == dict(type="lifecycle", gameID="deadcells", protocolVersion=6,
                                    moduleProtocolVersion=module_version, subscription=token,
                                    sequence=sequence, signal=signal), received

        def quiet():
            assert not select.select([first.stdout], [], [], 0.4)[0], "Unexpected lifecycle hint"

        def wake():
            session.touch("runtime-ready-wake")
            assert line() == "runtime ready wake"

        active = target(None)  # owned launch may connect before PID discovery
        greeting = session.request(first, "hello")
        assert greeting["ok"] and greeting["result"]["lifecycleEventsVersion"] == 1, greeting
        event(active, 1, "observationAvailable")
        stamp = time.monotonic()
        session.read(first, money=606)
        report["cold_ms"] = round((time.monotonic() - stamp) * 1000, 3)
        assert line() == "bootstrapped"
        state, nanoseconds = line().split()
        assert state == "connected" and line() == "delivered 1"
        report["paused_ms"] = round(int(nanoseconds) / 1e6, 3)
        session.assert_running()
        quiet()  # byte 1 finishes a command; it is never a lifecycle event.
        stamp = time.monotonic()
        session.read(first, money=606)
        report["read_ms"] = round((time.monotonic() - stamp) * 1000, 3)
        assert line() == "delivered 2"
        written = session.request(first, "live_set", field="money", value=173)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173)
        assert line() == "delivered 3" and not session.marker.exists()
        # Game time and the timer freeze, each read back in its own receipt.
        written = session.request(first, "live_set", field="gameTimeS", value=123.45)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, gameTimeS=123.45)
        assert line() == "delivered 4" and not session.marker.exists()
        written = session.request(first, "live_set", field="stopGameTime", value=True)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, gameTimeS=123.45, stopGameTime=True)
        assert line() == "delivered 5" and not session.marker.exists()
        values = {"gameTimeS": 123.45, "stopGameTime": True}
        # Checked before anything is sent.
        session.failure(first, "live_set", "invalid_value", field="money", value=100_000_000)
        session.failure(first, "live_set", "invalid_value", field="gameTimeS", value=604800.01)
        session.failure(first, "live_set", "invalid_value", field="gameTimeS", value=True)
        session.failure(first, "live_set", "invalid_value", field="stopGameTime", value=1)
        # Method-backed scalar fields round-trip through the overlay receipt.
        written = session.request(first, "live_set", field="cells", value=5)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, cells=5, **values)
        assert line() == "delivered 6"
        written = session.request(first, "live_set", field="curseCounter", value=0)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, cells=5, curse=0, **values)
        assert line() == "delivered 7"
        written = session.request(first, "live_set", field="heroInfection", value=0)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, cells=5, curse=0,
                          heroInfection=0.0, **values)
        assert line() == "delivered 8"
        # Ammunition is bound to the displayed magazine token.
        written = session.request(first, "live_set", field="ammo", value=5, runId=12, slot="weapon1", token=2)
        assert written["ok"] and written["result"]["live"]["ammunition"]["weapon1"]["current"] == 5, written
        assert line() == "delivered 9"
        session.failure(first, "live_set", "stale_item", field="ammo", value=5, runId=12, slot="weapon1", token=9)
        values["ammo"] = 5
        # One-shot run actions and mutation edits.
        written = session.request(first, "live_refill_flasks", runId=12)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=173, cells=5, curse=0,
                          heroInfection=0.0, healings=3, **values)
        assert line() == "delivered 10"
        written = session.request(first, "live_add_scroll", runId=12)
        assert written["ok"], written
        assert line() == "delivered 11"
        written = session.request(first, "live_mutation", action="add", runId=12, id="Frenzy")
        assert written["ok"] and written["result"]["live"]["mutations"] == ["Frenzy"], written
        assert line() == "delivered 12"
        written = session.request(first, "live_mutation", action="remove", runId=12, id="Frenzy")
        assert written["ok"] and written["result"]["live"]["mutations"] == [], written
        assert line() == "delivered 13"
        # Desired settings wait for an explicit apply and read back observed values.
        session.request(first, "set_desired", feature="gameSpeed", value=1.5)
        pending = session.request(first, "live_state")
        assert pending["ok"] and pending["result"]["live"].get("preferencesPending") is True, pending
        assert line() == "delivered 14"
        applied = session.request(first, "live_apply_preferences", pid=session.peer.pid, runId=12)
        assert applied["ok"], applied
        check_worker_live(applied["result"]["live"], session.peer.pid, money=173, cells=5, curse=0,
                          heroInfection=0.0, healings=3, gameSpeed=1.5, **values)
        assert "preferencesPending" not in applied["result"]["live"]
        assert line() == "delivered 15"
        # The run ended: the consumer reads the new run instead of writing.
        session.touch("newrun")
        stale = session.failure(first, "live_set", "stale_run", field="money", value=50)
        check_worker_live(stale["state"]["live"], session.peer.pid, money=173, run=13, cells=5, curse=0,
                          heroInfection=0.0, healings=3, gameSpeed=1.5, **values)
        assert line() == "delivered 16" and not session.marker.exists()
        written = session.request(first, "live_set", field="money", value=50)
        assert written["ok"], written
        check_worker_live(written["result"]["live"], session.peer.pid, money=50, run=13, cells=5, curse=0,
                          heroInfection=0.0, healings=3, gameSpeed=1.5, **values)
        assert line() == "delivered 17"
        # A write that a loading screen held up is refused, and the lease stays usable.
        session.touch("stalled")
        session.failure(first, "live_set", "runtime_not_ready", field="money", value=60)
        assert line() == "declined -1106" and not session.marker.exists()
        session.remove("stalled")
        # Outside a run or while it loads: waiting, and nothing may be written to the last run.
        for delivered, (marker, declined) in enumerate((("menu", -1100), ("stalled", -1106)), 18):
            session.touch(marker)
            waiting = session.request(first, "live_state")
            assert waiting["ok"] and not waiting["result"]["connected"], waiting
            assert waiting["result"]["live"] == {"phase": "waiting", "pid": session.peer.pid, "rows": []}, waiting
            assert line() == f"declined {declined}" and not session.marker.exists()
            session.failure(first, "live_set", "runtime_not_ready", field="money", value=60)
            session.failure(first, "live_set", "runtime_not_ready", field="stopGameTime", value=False)
            session.remove(marker)
            if marker == "menu":
                # Simulate the one-shot native wake before the lifecycle
                # watcher sees Core's exact PID update. The installed lease
                # must latch it without emitting any event on the nil token.
                wake()
                quiet()
                active = target(session.peer.pid)
                event(active, 1, "observationAvailable")
                event(active, 2, "runtimeReady")
                # A different (or unidentified) subscription can't borrow
                # the old lease's event. A subsequent explicit PID can bind
                # fresh hints from that same, still-current lease.
                replaced = target(None)
                event(replaced, 1, "observationAvailable")
                wake()
                quiet()
                active = target(session.peer.pid)
                event(active, 1, "observationAvailable")
                quiet()  # never carry a hint from a retired known subscription
                wake()
                event(active, 2, "runtimeReady")
            session.read(first, money=50, run=13, cells=5, curse=0, heroInfection=0.0, healings=3, gameSpeed=1.5,
                         **values)
            assert line() == f"delivered {delivered}"
        # A layout the consumer does not recognize refuses, and keeps the lease.
        session.touch("layout")
        session.failure(first, "live_state", "incompatible")
        assert line() == "declined -1104" and not session.marker.exists()
        session.remove("layout")
        session.read(first, money=50, run=13, cells=5, curse=0, heroInfection=0.0, healings=3, gameSpeed=1.5,
                     **values)
        assert line() == "delivered 20"
        # Normal byte-1 receptions after byte-2 still completed exact receipts.
        quiet()
        target_file.unlink()
        # A second bootstrap would fail: the next worker must not attach again.
        session.touch("refuse")
    with session.start(worker) as warm:
        stamp = time.monotonic()
        session.read(warm, money=50, run=13, cells=5, curse=0, heroInfection=0.0, healings=3, gameSpeed=1.5,
                     **values)
        report["warm_ms"] = round((time.monotonic() - stamp) * 1000, 3)
        assert line() == "delivered 21"
        session.assert_running()
        session.touch("garble")
        lost = session.failure(warm, "live_state", "outcome_unknown")
        assert lost["error"]["presentation"] == "host.backend.error.targetOutcomeUnknown", lost
        assert line() == "delivered 22"
        pending = session.pending("status")
        session.remove("garble")
        # Never replayed, and nothing else is sent to this process.
        session.earlier_unknown(warm, "live_state")
    with session.start(worker) as later:
        for command, params in (("live_state", {}), ("live_state", {"readOnly": True}), ("live_observe", {})):
            session.earlier_unknown(later, command, **params)
        session.failure(later, "live_launch", "game_running")
        # A fresh worker has observed no run yet; the write refuses before any packet.
        session.failure(later, "live_set", "runtime_not_ready", field="money", value=1)
        assert session.marker.read_bytes() == pending
        # A record whose result is known still refuses this process, but is not reported as unknown.
        known = dict(json.loads(pending), schemaVersion=2, outcome="confirmed",
                     receipt=dict(method="status", ackSequence=22, runId=13))
        session.marker.write_text(json.dumps(known))
        session.failure(later, "live_state", "restart_required")
    session.touch("done")
    assert line() == "done 22 50" and session.peer.wait(5) == 0
    session.remove("refuse", "newrun", "done")


def live_test(session, worker, report):
    """The owner's hand-run test path (evidence/direct-live-test.md) on the same stand-in.

    Status attaches, gold is written, read back and undone, a game outside a run
    is not written, and an unknown outcome is never replayed."""
    line = session.line

    def test(argument):
        done = subprocess.run([worker, session.root / "module.json", argument], capture_output=True,
                              cwd=session.root, env=session.env, timeout=150, check=False)
        rows = [json.loads(row) for row in done.stdout.decode().splitlines()]
        return done.returncode, rows

    code, rows = test("--direct-live-test=status")
    assert code == 0 and [row["step"] for row in rows] == ["status"], (code, rows)
    status = rows[0]
    assert status["ok"] and status["gold"] == 606 and status["elapsedMs"] >= 0, status
    check_live(status, session.peer.pid, money=606)
    # Evidence for the thread choice: the first listed thread stopped at the
    # boundary, and no other thread did. The queue name depends on what
    # debugserver reports, so it is recorded rather than required.
    boundary = status["boundaryThread"]
    assert boundary["choice"] == "first" and boundary["otherStops"] == 0, boundary
    assert int(boundary["chosen"]["thread"], 16) == int(boundary["firstListed"], 16), boundary
    assert boundary["listedCount"] >= 2 and status["mainThread"] in (True, None), status
    report["live_test_boundary"] = boundary
    report["live_test_main_thread"] = status["mainThread"]
    assert line() == "bootstrapped"
    assert line().split()[0] == "connected" and line() == "delivered 1"
    session.assert_running()

    code, rows = test("--direct-live-test=gold:173")
    assert code == 0 and [row["step"] for row in rows] == ["status", "set_gold", "verify", "result"], (code, rows)
    status, written, verify, result = rows
    # The mailbox already in the game is reused: nothing attaches again.
    assert status["boundaryThread"] is None and status["mainThread"] is None and status["gold"] == 606, status
    assert written["ok"] and written["gold"] == 173 and written["goldBefore"] == 606, written
    assert verify["ok"] and verify["gold"] == 173, verify
    assert result == {"step": "result", "ok": True, "requested": 173, "reported": 173, "goldBefore": 606,
                      "undo": "--direct-live-test=gold:606"}, result
    assert [line(), line(), line()] == ["delivered 2", "delivered 3", "delivered 4"]
    code, rows = test(result["undo"])
    assert code == 0 and rows[-1]["reported"] == 606, (code, rows)
    assert [line(), line(), line()] == ["delivered 5", "delivered 6", "delivered 7"]
    assert not session.marker.exists()

    for invalid in ("gold:-1", "gold:100000000", "gold:", "gold", "status:1", "toggle:money:1", "toggle:invincible:2"):
        code, rows = test("--direct-live-test=" + invalid)
        assert code == 64 and rows == [], (invalid, code, rows)

    # Reversible R-toggle round-trip and clean 12-byte revert over rendezvous control.
    code, rows = test("--direct-live-test=toggle:invincible:1")
    assert code == 0 and [row["step"] for row in rows] == ["status", "toggle", "verify", "result"], (code, rows)
    assert rows[-1] == {"step": "result", "ok": True, "field": "invincible", "requested": True,
                        "before": False, "reported": True, "undo": "--direct-live-test=toggle:invincible:0"}, rows[-1]
    assert [line(), line(), line()] == ["delivered 8", "delivered 9", "delivered 10"]
    code, rows = test("--direct-live-test=toggle:invincible:0")
    assert code == 0 and rows[-1]["reported"] is False, (code, rows)
    assert [line(), line(), line()] == ["delivered 11", "delivered 12", "delivered 13"]
    code, rows = test("--direct-live-test=revert")
    assert code == 0 and [row["step"] for row in rows] == ["status", "revert"], (code, rows)
    assert rows[1]["ok"] and rows[1]["revertedCount"] == 60, rows[1]
    assert [line(), line()] == ["delivered 14", "reverted 60"]

    # Outside a run: status reports waiting and nothing is written.
    session.touch("menu")
    code, rows = test("--direct-live-test=gold:5")
    assert code == 1 and [row["step"] for row in rows] == ["status", "set_gold"], (code, rows)
    assert rows[0]["ok"] and rows[0]["phase"] == "waiting", rows
    assert not rows[1]["ok"] and rows[1]["skipped"], rows
    assert line() == "declined -1100"
    session.remove("menu")

    # A lost receipt is unknown, and the next run is refused rather than replayed.
    session.touch("garble")
    code, rows = test("--direct-live-test=status")
    assert code == 2 and rows[0]["error"]["code"] == "outcome_unknown", (code, rows)
    assert rows[0]["pid"] == session.peer.pid, rows
    assert line() == "delivered 15"
    pending = session.pending("status")
    session.remove("garble")
    code, rows = test("--direct-live-test=gold:1")
    assert code == 2 and [row["step"] for row in rows] == ["status"], (code, rows)
    assert rows[0]["error"]["code"] == "outcome_unknown", rows
    assert session.marker.read_bytes() == pending
    session.assert_running()


def unknown(session, worker):
    """An install or a write that may have happened fences the process until the game restarts.

    Each case starts a new process behind the previous one's unresolved record,
    as restarting the game does. That record must not block the new process."""
    for mode, method, write in (
        ("restart", "connect", None), ("nochannel", "connect", None), ("ignore", "live_set", ("money", 7)),
        ("ignore", "live_set", ("gameTimeS", 1.5)), ("ignore", "live_set", ("stopGameTime", True)),
    ):
        with session, session.start(worker) as worker_process:
            if mode == "ignore":
                session.read(worker_process, money=606)
                assert session.line() == "bootstrapped"
                assert session.line().split()[0] == "connected" and session.line() == "delivered 1"
            session.touch(mode)
            if method == "connect":
                session.failure(worker_process, "live_state", "outcome_unknown")
                if mode == "nochannel":
                    assert session.line() == "bootstrapped"
            else:
                field, value = write
                session.failure(worker_process, "live_set", "outcome_unknown", field=field, value=value)
                assert session.line() == "delivered 2"
            session.assert_running()
            session.pending(method)
            session.remove(mode)
            session.earlier_unknown(worker_process, "live_state")
    with session, session.start(worker) as restarted:
        session.read(restarted, money=606)
        assert session.line() == "bootstrapped"


def lost_worker(session, worker):
    """A new worker settles a killed worker's refill from the receipt the game kept, and sends nothing again."""
    line, marker = session.line, session.marker
    with session:
        with session.start(worker) as lost:
            session.read(lost, money=606)
            assert line() == "bootstrapped" and line().split()[0] == "connected" and line() == "delivered 1"
            session.touch("hold")
            lost.stdin.write(json.dumps(dict(command="live_refill_flasks", id="refill", params=dict(runId=12))).encode()
                             + b"\n")
            assert line() == "delivered 2" and line() == "holding"
            lost.kill()
        session.remove("hold")
        pending = session.pending("live_refill_flasks")
        assert json.loads(pending)["requestId"] == "refill", pending

        def recover(worker_process, name):
            row = session.request(worker_process, "core.runtime.recover_outcome", requestId=name)
            assert row["ok"] and row["result"]["requestId"] == name, row
            return row["result"]["settled"]

        with session.start(worker) as later:
            assert not recover(later, "other") and marker.read_bytes() == pending
            assert recover(later, "refill") and not marker.exists()
            assert not recover(later, "refill")
            session.read(later, money=606, healings=3)
            assert line() == "delivered 3"
        session.assert_running()


def bundled(root, target, worker):
    """A player can wrap the bare game in an app bundle. Its libraries are linked there; hlboot.dat stays in the
    game's folder."""
    program = target.parent / "Dead Cells.app/Contents/MacOS" / target.name
    program.parent.mkdir(parents=True)
    shutil.copy2(target, program)
    (program.parent / "libSDL2-2.0.0.dylib").symlink_to("../../../libSDL2-2.0.0.dylib")
    session = Session(root, program)
    with session, session.start(worker) as first:
        session.read(first, money=606)
        assert session.line() == "bootstrapped"
        assert session.line().split()[0] == "connected" and session.line() == "delivered 1"
        session.assert_running()


def run(root, target, worker):
    report = {}
    session = Session(root.resolve(), target)
    with session:
        refusals(session, worker)
    with session:
        journey(session, worker, report)
    with session:
        live_test(session, worker, report)
    lost_worker(session, worker)
    bundled(session.root, target, worker)
    unknown(session, worker)
    return report
