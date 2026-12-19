"""Check Hades cold Connect with independent observations and exact journal bytes."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).parent / "fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(FIXTURES)]
from build_swift_worker import worker_inputs  # noqa: E402
from hades_connected_vectors import observation, receipt  # noqa: E402
from portable_worker_fixture import LINUX_FLAGS, launch_worker_fixture  # noqa: E402


house = observation("house")
court = dict(observation("house"), scene="courtyard", roomName="RoomPreRun")
run = observation("run")
retained = {key: value for key, value in run.items() if key not in ("world", "roomName")}
loading = dict(retained, scene="loading", status="waiting", heroId="", heroReady=False,
               health=0, maxHealth=0, money=0, rerolls=0)
death = dict(retained, scene="loading", status="waiting", roomName="RoomOpening")
observations = {
    "house": house, "courtyard": court, "run": run, "loading": loading, "death": death,
    "validOverrides": dict(house, roomName=None, chaosGateChance=None, fishingChance=0.25,
                           resourceLocks={"Gems": 1.0}, boonRarityTarget="Rare"),
}
raw = {name: receipt("configure", state) for name, state in observations.items()}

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
    raw[name] = receipt("configure", house | changes)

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
        ROOT / "Modules/hades/worker/HadesColdConnect.swift", FIXTURES / "ColdConnect.swift",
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
        journal = root / mode
        marker = {"pid": 42, "identity": "fixture-owner", "method": "connect"}
        if mode in ("lostAck", "staleAck"):
            marker.update(schemaVersion=2, outcome="confirmed", receipt=dict(
                ackId=row["ackID"], ackSequence=17, connected=True, method="connect", heroId=house["heroId"]))
        elif code != "outcome_unknown":
            assert not journal.exists(), mode
            continue
        assert journal.read_bytes() == json.dumps(marker, sort_keys=True, separators=(",", ":")).encode(), mode
    print(f"hades_cold_connect_ok: {len(results)} cases")
