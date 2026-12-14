"""Run the real Hades session router with a cooperating release child and a typed mailbox."""

import json
from pathlib import Path
import subprocess
from unittest.mock import patch

import build_swift_worker
from build_inputs import runtime_source_files


def check_worker_session(root, launcher, invoke, steam_id):
    def files(checkout, directory):
        for path in runtime_source_files(checkout, directory):
            yield Path(__file__).with_name("WorkerSession.swift") if path.name == "HadesWorkerRuntime.swift" else path

    worker = root / "session-worker"
    home = root / "session"
    home.mkdir()
    with patch.object(build_swift_worker, "runtime_source_files", files):
        build_swift_worker.build_worker("hades", worker, optimize=False)
    subprocess.run(["swiftc", build_swift_worker.ROOT / "tests/fixtures/swift/BootstrapChild.swift",
                    "-o", home / "Child"], check=True, timeout=90)

    commands = ["launch", "connect", "connect", "status", "connect", "observe_status", "diagnostics",
                "disconnect", "connect", "set_feature", "status", "connect", "status", "disconnect"]
    batch = [dict(id=str(i), command=command) for i, command in enumerate(commands)]
    batch[2] = batch[1]
    batch[9]["params"] = {"feature": "invincibility", "value": True}
    result = invoke(home, launcher, batch, worker=worker)
    rows = result["replies"]
    assert not rows[0]["result"]["connected"]
    assert rows[1] == rows[2] and rows[1]["result"]["status"] == "waiting" and not rows[1]["result"]["heroReady"]
    for seq, index in enumerate([1, 3, 4, 6, 8], start=1):
        assert rows[index]["targetScope"] == {"kind": "process", "pid": result["pid"]}
        assert rows[index]["result"]["connected"] and rows[index]["result"]["target"]["heroId"] == f"hero-{seq}"
    for index in [5, 7, 12, 13]:
        assert not rows[index]["result"]["connected"]
    report = {check["id"]: check for check in rows[6]["result"]["diagnostics"]["checks"]}
    assert report["connection"]["ok"] and report["hero"]["detail"] == "hero-4"
    assert not rows[9]["ok"] and rows[9]["state"]["connected"]
    assert all(rows[i]["error"]["code"] == "restart_required" and not rows[i]["state"]["connected"] for i in [10, 11])
    data = home / "Library/Application Support/MacGamingTrainer/hades"
    assert not (data / "preferences.json").exists()
    receipt = json.loads((data / "runtime-request.json").read_bytes())
    assert receipt["outcome"] == "confirmed" and receipt["receipt"]["heroId"] == "hero-6"
    assert (home / "trace").read_text().splitlines() == [
        f"steam://run/{steam_id}", "ping", "bootstrap", "ping", "configure", "ack",
        "status", "ack", "status", "ack", "status", "ack", "close", "ping", "status", "ack", "status", "close",
    ]
    print("Hades worker session: cold, duplicate, passive, fresh status, warm reuse, lost ACK and non-replay")
