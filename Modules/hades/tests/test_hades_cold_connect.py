"""Replay the shipping configure observation behind a scripted release and Ping."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

from hades_lua_fixture import HadesLLDBWorker, PersistentGameLua
from games.hades.recovery import HadesRecoveryJournal
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"


class Captured(PersistentGameLua):
    def execute(self, source, *, mutating=False):
        assert mutating
        reply = super().execute(source, mutating=mutating)
        self.raw = json.loads(json.dumps(reply))
        return reply


scenes = {
    "house": "CurrentRun.Hero.IsDead = true; CurrentDeathAreaRoom = { Name = 'DeathArea' }",
    "courtyard": "CurrentDeathAreaRoom = { Name = 'RoomPreRun' }",
    "run": "CurrentRun.CurrentRoom = { Name = 'RoomOpening' }",
    "loading": "CurrentRun.Hero.ObjectId = nil",
    "death": "CurrentRun.CurrentRoom = { Name = 'RoomOpening' }; CurrentRun.Hero.IsDead = true; CurrentRun.Hero.HandlingDeath = true",
}
observations, raw = {}, {}
for name, native in scenes.items():
    game = Captured()
    game.native("RoomSetData = {}; " + native)
    observations[name] = HadesLLDBWorker(game).dispatch("connect", {"pid": game.pid, "executable": "/fixture"})
    raw[name] = game.raw
assert {row["scene"] for row in observations.values()} == {"house", "courtyard", "run", "loading"}

# Perturb the same observed House envelope that the shipping worker parses.
# Each rejection must remain unknown, not a successful ACK with a ready Hero.
malformed = {
    "badRoom": {"roomName": 1}, "badHealth": {"healthLocked": 1}, "badMoney": {"moneyLocked": None},
    "badRerolls": {"rerollsLocked": "false"}, "badRarity": {"boonRarityTarget": "Unknown"},
    "badLegendary": {"boonForceLegendary": 0}, "badDuo": {"boonForceDuo": None},
    "badSell": {"canOpenSellTraits": "yes"}, "badFishing": {"fishingChance": True},
    "badGate": {"chaosGateChance": 101}, "badLocks": {"resourceLocks": None},
    "badResource": {"resourceLocks": {"Other": 1}}, "badCount": {"resourceLocks": {"Gems": 1.5}},
    "badStatus": {"status": False}, "badScene": {"scene": 1}, "badBootstrap": {"needsBootstrap": False},
}
for name, changes in malformed.items():
    envelope = dict(raw["house"], result={**raw["house"]["result"], **changes})
    try:
        HadesLLDBWorker._unwrap_direct_receipt(envelope, command_id=envelope["__mgtReceipt"]["id"],
                                              method="configure", allow_bootstrap=False)
    except ValueError:
        raw[name] = envelope
    else:
        raise AssertionError(f"Python accepted {name}")
valid = dict(raw["house"]["result"], roomName=None, chaosGateChance=None, fishingChance=0.25,
             resourceLocks={"Gems": 1.0}, boonRarityTarget="Rare")
raw["validOverrides"] = dict(raw["house"], result=valid)
observations["validOverrides"] = HadesLLDBWorker._validate_status_payload(valid)

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "receipts.json").write_text(json.dumps(raw))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ColdConnect"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, ROOT / "Modules/hades/worker/HadesPreferences.swift",
        ROOT / "Modules/hades/worker/HadesColdConnect.swift", Path(__file__).parent / "fixtures/ColdConnect.swift",
        "-o", binary,
    ], check=True, timeout=90)
    launch_worker_fixture([str(binary), "--contract", str(root / "independent")], journey="hades.connect_contract",
                          budgets={"hades.connect_contract": 15}, stdout=subprocess.DEVNULL, check=True)
    process = launch_worker_fixture([str(binary), str(root)], journey="hades.cold_connect",
                                    budgets={"hades.cold_connect": 15}, capture_output=True, text=True, check=True)
    results = [json.loads(line) for line in process.stdout.splitlines()]
    failures = {
        "refused": ("incompatible", 1), "unreleased": ("outcome_unknown", 1),
        "noPeer": ("not_connected", 2), "replaced": ("not_connected", 2),
        "beforeSend": ("not_connected", 2),
        "pingTimeout": ("not_connected", 2), "pingTainted": ("restart_required", 2),
        "lostAck": ("restart_required", 4), "staleAck": ("restart_required", 4),
        **{case: ("outcome_unknown", 3) for case in (*malformed,
            "lost", "stale", "wrongMethod", "wrongSequence", "invalid", "numeric", "rebound", "unverifiedStatus")},
    }
    assert {row["mode"] for row in results} == set(observations) | set(failures)
    for row in results:
        mode = row["mode"]
        code, count = failures.get(mode, (None, 4))
        assert row["code"] == code and row["trace"] == ["bootstrap", "ping", "configure", "ack"][:count], row
        expected = observations.get(mode, {})
        assert row["ready"] == (expected.get("status") == "ready"), row
        assert row["hero"] == expected.get("heroId") and row["scene"] == expected.get("scene"), row
        journal = HadesRecoveryJournal(root / mode).describe()
        if code == "outcome_unknown":
            assert journal["outcome"] == "unknown" and journal["method"] == "connect" and journal["receipt"] is None
        elif mode in ("lostAck", "staleAck"):
            assert journal["outcome"] == "confirmed" and journal["receipt"] == dict(
                ackId=row["ackID"], ackSequence=17, connected=True, method="connect", heroId=observations["house"]["heroId"])
        else:
            assert journal is None
    print(f"hades_cold_connect_ok: {len(results)} cases")
