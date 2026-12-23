# mgt-test: both
"""Which retained receipts settle a lost Hades worker's room command, and its journal format."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from build_swift_worker import worker_inputs  # noqa: E402
from portable_worker_fixture import LINUX_FLAGS  # noqa: E402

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
    "object": receipt("generate_chamber_object", world=OBJECTS),
    "fishing point": receipt("generate_fishing", world=EXISTING_FISH),
    "Chaos gate": receipt("generate_chaos_gate", world=EXISTING_GATE),
    "occurrence": receipt("apply_world_occurrence", world=OCCURRENCE),
    "cancelled occurrence": receipt("cancel_world_occurrence"),
    "exit": receipt("apply_world_exit", world=dict(doors=[DOOR])),
    "boon shown by its run progress": receipt(
        "apply_world_exit", world=dict(doors=[dict(DOOR, reward="AthenaUpgradeRunProgress")])),
    "exit reserved for another room": receipt(
        "apply_world_exit", world=dict(doors=[dict(DOOR, roomKind="shop", reward="Shop")])),
    "cancelled exit": receipt("cancel_world_exit", world=dict(doors=[dict(doorToken="door-1", reward="Shop")])),
}
UNPROVEN = {
    "another request": receipt("spawn_reward", request_id="other"),
    "another method": dict(receipt("spawn_reward"), method="generate_fishing"),
    "not a room command": receipt("set_feature"),
    "Hero not ready": dict(method="spawn_reward", receipt=dict(
        __mgtReceipt=dict(id="lost", method="spawn_reward"),
        result=dict(scene="run", heroReady=False, heroId="", status="waiting", world=dict(roomId="A")))),
    "object in a hub": receipt("generate_chamber_object", "house"),
    "no object placed": receipt("generate_chamber_object", world=dict(
        objects=["well", "trove"], objectReasons={"purge": "hades.error.chamberObjectPlacement"})),
    "facility missing": receipt("generate_chamber_object", world=dict(
        objects=[], objectReasons={"trove": "hades.error.chamberObjectExists"})),
    "no fishing point": receipt("generate_fishing", world=dict(canFish=False, fishingReason="blocked")),
    "fishing still possible": receipt("generate_fishing", world=dict(canFish=True, fishingReason="existing")),
    "another request's occurrence": receipt("apply_world_occurrence", world=dict(
        occurrence=dict(target="Story", leaseToken="occurrence:other"))),
    "occurrence still reserved": receipt("cancel_world_occurrence", world=OCCURRENCE),
    "another request's exit": receipt("apply_world_exit", world=dict(
        doors=[dict(DOOR, activeLease=dict(DOOR["activeLease"], leaseToken="exit:other"))])),
    "reward not shown": receipt("apply_world_exit", world=dict(doors=[dict(DOOR, reward="ZeusUpgrade")])),
    "ambiguous doors": receipt("cancel_world_exit", world=dict(doors=[DOOR, DOOR])),
}

with tempfile.TemporaryDirectory(prefix="mgt-hades-reconnect-") as tmp:
    root = Path(tmp)
    runtime, backend, worker = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend", MODULE / "worker"
    binary, binding = root / "ReconnectRecovery", root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, *[worker / f"Hades{name}.swift" for name in (
            "RecoveryJournal", "Preferences", "ColdConnect", "ResidentScene", "RoomChoice", "ExitChoice", "Catalog")],
        ROOT / "tests/fixtures/swift/JournalFormatContract.swift", MODULE / "tests/fixtures/ReconnectRecovery.swift",
        "-o", binary,
    ], check=True, timeout=90)
    (root / "cases.json").write_text(json.dumps(PROVEN | UNPROVEN))
    records = json.loads(subprocess.run([binary, root], check=True, capture_output=True, timeout=30).stdout)
    for name, case in PROVEN.items():
        assert records[name] == dict(method=case["method"], requestId="lost", connected=True, heroId="first"), name
    assert {name for name, record in records.items() if record is None} == set(UNPROVEN), records
print("hades_reconnect_recovery_ok")
