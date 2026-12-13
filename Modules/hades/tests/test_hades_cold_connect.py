"""Replay the shipping configure observation behind a scripted release and Ping."""

import json
from pathlib import Path
import subprocess
import tempfile

from hades_lua_fixture import HadesLLDBWorker, PersistentGameLua
from games.hades.recovery import HadesRecoveryJournal
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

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

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "receipts.json").write_text(json.dumps(raw))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ColdConnect"
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", *sorted((backend / "State").glob("*.swift")),
        ROOT / "Modules/hades/worker/HadesColdConnect.swift", Path(__file__).parent / "fixtures/ColdConnect.swift",
        "-o", binary,
    ], check=True, timeout=90)
    process = launch_worker_fixture([str(binary), str(root)], journey="hades.cold_connect",
                                    budgets={"hades.cold_connect": 15}, capture_output=True, text=True, check=True)
    results = [json.loads(line) for line in process.stdout.splitlines()]
    failures = {
        "refused": ("incompatible", 1), "unreleased": ("outcome_unknown", 1),
        "noPeer": ("not_connected", 2), "replaced": ("not_connected", 2),
        "beforeSend": ("not_connected", 2),
        "lostAck": ("restart_required", 4), "staleAck": ("restart_required", 4),
        **{case: ("outcome_unknown", 3) for case in (
            "lost", "stale", "wrongMethod", "wrongSequence", "invalid", "numeric", "rebound", "unverifiedStatus")},
    }
    assert {row["mode"] for row in results} == set(scenes) | set(failures)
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
