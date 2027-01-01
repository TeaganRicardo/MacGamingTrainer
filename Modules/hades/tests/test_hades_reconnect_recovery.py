"""Which lost Hades room commands a later worker may settle, and the journal that says so."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from build_swift_worker import worker_inputs  # noqa: E402
from portable_worker_fixture import WORKER_PROBE_COMPILER  # noqa: E402

OBJECTS = dict(objects=["well"], objectReasons={"trove": "hades.error.chamberObjectExists",
                                               "purge": "hades.error.chamberObjectPlacement"})
DOOR = dict(doorToken="door-1", roomKind="combat", reward="AthenaUpgrade",
            activeLease=dict(room="combat", reward="AthenaUpgrade", leaseToken="exit:lost"))
EXISTING_FISH = dict(canFish=False, fishingReason="existing")
EXISTING_GATE = dict(canChaos=False, chaosReason="existing")
OCCURRENCE = dict(occurrence=dict(target="Story", leaseToken="occurrence:lost"))


def receipt(method, scene="run", world=None, *, request_id="lost", **state):
    result = dict(scene=scene, heroReady=True, heroId="first", status="ready", **state)
    if scene == "run":
        result["world"] = dict(roomId="A", **(world or {}))
    return dict(method=method, receipt=dict(__mgtReceipt=dict(id=request_id, method=method), result=result))


PROVEN = {
    "reward in a room": receipt("spawn_reward"),
    "reward in the House": receipt("spawn_reward", "house"),
    "reward in the Courtyard": receipt("spawn_reward", "courtyard"),
    "fishing point": receipt("generate_fishing", world=EXISTING_FISH),
    "Chaos gate": receipt("generate_chaos_gate", world=EXISTING_GATE),
    "cancelled occurrence": receipt("cancel_world_occurrence"),
}
UNPROVEN = {
    "another request": receipt("spawn_reward", request_id="other"),
    "another method": dict(receipt("spawn_reward"), method="generate_fishing"),
    "not a room command": receipt("set_feature"),
    "Hero not ready": dict(method="spawn_reward", receipt=dict(
        __mgtReceipt=dict(id="lost", method="spawn_reward"),
        result=dict(scene="run", heroReady=False, heroId="", status="waiting", world=dict(roomId="A")))),
    # The worker that sent these compares them with the player's choice or with the
    # doors before it. Their receipts alone cannot show that, so none is accepted,
    # even under a key that an earlier version journaled.
    "a facility, not which was asked for": receipt("generate_chamber_object", world=OBJECTS),
    "an occurrence, not which was asked for": receipt("apply_world_occurrence", world=OCCURRENCE),
    "an exit, not which was asked for": receipt("apply_world_exit", world=dict(doors=[DOOR])),
    "an exit that is still reserved": receipt("cancel_world_exit", world=dict(doors=[DOOR])),
    "an exit, not what it was before": receipt("cancel_world_exit", world=dict(doors=[dict(doorToken="door-1", reward="Shop")])),
    "no fishing point": receipt("generate_fishing", world=dict(canFish=False, fishingReason="blocked")),
    "fishing still possible": receipt("generate_fishing", world=dict(canFish=True, fishingReason="existing")),
    "occurrence still reserved": receipt("cancel_world_occurrence", world=OCCURRENCE),
}
# Each room command, with a room that offers it.
COMBAT = dict(kind="roomCategory", id="combat", enabled=True, acceptsReward=True)
REQUESTS = {
    "spawn_reward": (dict(reward="GemDrop"), {}),
    "generate_fishing": ({}, dict(canFish=True)),
    "generate_chaos_gate": ({}, dict(canChaos=True)),
    "generate_chamber_object": (dict(object="well"), dict(objects=["trove", "well", "purge"], objectReasons={})),
    "apply_world_occurrence": (dict(targetID="Story"), dict(occurrenceTargets=[dict(id="Story")])),
    "cancel_world_occurrence": (dict(leaseToken="occurrence:lost"), OCCURRENCE),
    "apply_world_exit": (dict(doorToken="door-1", room="combat"),
                         dict(doors=[dict(doorToken="door-1", roomKind="shop", reward="Shop", targets=[COMBAT])])),
    "cancel_world_exit": (dict(doorToken="door-1", leaseToken="exit:lost"), dict(doors=[DOOR])),
}

# What runtime/hades.lua asserts in each command before it changes anything.
REFUSALS = {
    "spawn_reward": ("staleRoom", "staleTarget", "worldUnavailable"),
    "generate_fishing": ("staleRoom", "worldUnavailable"),
    "generate_chaos_gate": ("staleRoom",),
    "generate_chamber_object": ("staleRoom", "worldUnavailable", "chamberObjectExists", "chamberObjectPlacement",
                                "chamberObjectData"),
    "apply_world_exit": ("staleRoom", "staleDoor", "worldUnavailable"),
    "cancel_world_exit": ("staleRoom", "staleDoor"),
    "apply_world_occurrence": ("staleRoom", "worldUnavailable"),
    "cancel_world_occurrence": ("staleRoom", "staleTarget"),
    "open_sell_traits": ("worldUnavailable", "sellDataUnavailable", "sellScreenBusy"),
}
LINE = '[string "MacGamingTrainer.Hades"]:3655: '
REFUSED = [[method, prefix + "hades.error." + reason, reason]
           for method, reasons in REFUSALS.items() for reason in reasons for prefix in ("", LINE)]
UNKNOWN = [
    # The command had begun to change the game.
    ["generate_chamber_object", "hades.error.outcomeUnknown: hades.error.chamberObjectPlacement"],
    ["generate_chamber_object", f"hades.error.outcomeUnknown: {LINE}hades.error.chamberObjectPlacement"],
    ["generate_chamber_object", LINE + "hades.error.outcomeUnknown"],
    ["spawn_reward", "GiveLoot: hades.error.staleRoom"],
    ["spawn_reward", '[string "MacGamingTrainer.Hades"]:3580: attempt to call a nil value'],
    ["spawn_reward", "hades.error.staleRoom\nhades.error.outcomeUnknown"],
    ["spawn_reward", ""],
    # The same text can follow a native call in these commands.
    ["generate_chaos_gate", LINE + "hades.error.worldUnavailable"],
    ["open_sell_traits", "hades.error.sellScreenNotOpened"],
    # Another command's refusal, and a command that is not in the list.
    ["spawn_reward", "hades.error.staleDoor"],
    ["set_value", "hades.error.staleRoom"],
    ["gain_resource", "hades.error.worldUnavailable"],
]

with tempfile.TemporaryDirectory(prefix="mgt-hades-reconnect-") as tmp:
    root = Path(tmp)
    runtime, backend, worker = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend", MODULE / "worker"
    binary, binding = root / "ReconnectRecovery", root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        *WORKER_PROBE_COMPILER,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, *[worker / f"Hades{name}.swift" for name in (
            "RecoveryJournal", "Preferences", "ColdConnect", "ResidentScene", "RoomChoice", "ExitChoice", "Catalog")],
        ROOT / "tests/fixtures/swift/JournalFormatContract.swift", MODULE / "tests/fixtures/ReconnectRecovery.swift",
        "-o", binary,
    ], check=True, timeout=90)
    (root / "catalog.json").write_text(json.dumps(dict(entries=[], traitNames={}, traitDescriptions={})))
    (root / "resource_catalog.json").write_text('{"groups":[],"items":[]}')
    (root / "world_catalog.json").write_text(json.dumps(dict(
        rewards={"GemDrop": {}}, rewardOrder=["GemDrop"], terms={}, descriptions={})))
    (root / "cases.json").write_text(json.dumps(dict(
        receipts=PROVEN | UNPROVEN, diagnostics=[row[:2] for row in REFUSED + UNKNOWN], requests={
        method: dict(params=dict(params, target=dict(heroId="first"), roomId="A"),
                     state=receipt("status", world=world)["receipt"]["result"])
        for method, (params, world) in REQUESTS.items()})))
    result = json.loads(subprocess.run([binary, root], check=True, capture_output=True, timeout=30).stdout)
    records = result["proven"]
    for name, case in PROVEN.items():
        assert records[name] == dict(method=case["method"], requestId="lost", connected=True, heroId="first"), name
    assert {name for name, record in records.items() if record is None} == set(UNPROVEN), records
    assert result["keyed"] == {method: method in {case["method"] for case in PROVEN.values()} for method in REQUESTS}
    assert result["reasons"] == [reason for _, _, reason in REFUSED] + [None] * len(UNKNOWN), result["reasons"]
    provable = {case["method"] for case in PROVEN.values()}
    assert result["clean"] == {
        method: {reason: ["runtime_not_ready", "hades.error." + reason, "settledRefusal" if method in provable else None, True]
                 for reason in REFUSALS[method]} for method in REQUESTS}, result["clean"]
    assert result["refused"] == {"unknown": ["outcome_unknown", "host.backend.error.targetOutcomeUnknown", True],
                                 "confirmed": ["restart_required", "hades.error.commandResultConnectionLost", False]}
print("hades_reconnect_recovery_ok")
