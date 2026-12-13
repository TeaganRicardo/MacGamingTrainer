"""Run the native Hades II lease against the shipped resident inside a disposable Lua child."""

import json
import os
from pathlib import Path
import subprocess
import time
from types import SimpleNamespace
from unittest.mock import patch

from core.resident_source import resident_source
from games.hades2.adapter import Hades2Adapter
from games.hades2.reply_projection import Hades2ReplyProjection
from games.hades2.resident_session import Hades2ResidentSession, lua_value
from lua_native_prerequisites import require_lua52_native
from macos_fixture_policy import read_fixture_line
from offline_lua_transport import OfflineLuaTransport, RESIDENT_FIXTURE


MODULE = Path(__file__).resolve().parents[1]


def build_consumer(root):
    _, compiler, flags = require_lua52_native("Hades II owned mailbox", language="c")
    image = root / "owned.dylib"
    subprocess.run([compiler, "-std=c11", "-dynamiclib", "-I", MODULE.parents[1] / "Native/CommandMailbox",
                    MODULE / "tests/fixtures" / "owned_hades2_mailbox.c", *flags, "-o", image], check=True)
    main = root / "main.c"
    main.write_text("extern int runOwned(const char*,const char*,const char*);\n"
                    "int main(int n, char** a) { return n == 4 ? runOwned(a[1],a[2],a[3]) : 1; }\n")
    subprocess.run([compiler, main, image, "-o", root / "child-bin"], check=True)


# Give the two independent Lua states matching run and installation identities.
SEED = ('setmetatable(CurrentRun,{__tostring=function() return "run-A" end}); '
        '__MacGamingTrainerV1.observe("status",{includeCatalogs=false},"owned",nil)')
VALUE = {"id": "value-1", "command": "set_resource", "params": {"resource": "MetaCurrency", "amount": 123}}
RESTORE = {"id": "value-2", "command": "set_resource", "params": {"resource": "MetaCurrency", "amount": 100}}
CATALOG = {"id": "catalog", "command": "catalog", "params": {"generation": "owned"}}


def read(i):
    return {"id": f"read-{i}", "command": "status", "params": {}}


def python_replies(root, pid, requests):
    transport = OfflineLuaTransport()
    try:
        transport.pid = pid
        transport.execute(SEED + '\nreturn "{}"')
        session = Hades2ResidentSession(transport, bootstrap="", game_path=root / "Fixture.app")
        projection = Hades2ReplyProjection()
        adapter = SimpleNamespace(runtime=session, state={})
        rows = {}
        for request in requests:
            cmd, key = request["command"], request["id"]
            if key in rows:
                projection.invalidate()
                continue
            if cmd == "catalog":
                rows[key] = dict(session.catalog("owned"), pid=pid)
                continue
            if cmd == "status":
                reply = session.observe_status({})
            else:
                reply = session.mutate(cmd, dict(request["params"], requestId=key))
            adapter.state = {}
            Hades2Adapter._merge_resident_reply(adapter, reply)
            rows[key] = dict(projection.publish(adapter.state, "snapshot" if cmd == "status" else "patch"))
        return [rows[row["id"]] for row in requests]
    finally:
        transport.close()


def setup_resident(root):
    runtime = root / "runtime.lua"
    runtime.write_text(resident_source((MODULE / "backend/runtime/hades.lua").read_text()))
    setup = root / "setup.lua"
    setup.write_text(f'arg={{{lua_value(str(runtime))},"1","1","2","2","load"}}\n'
                     f'dofile({lua_value(str(RESIDENT_FIXTURE))})\n{SEED}\n')


def run(root, mode, requests, run_worker):
    setup = root / "setup.lua"
    (root / "requests.json").write_text(json.dumps(requests))
    with subprocess.Popen([root / "child-bin", setup, root, mode], stdout=subprocess.PIPE) as proc:
        try:
            assert read_fixture_line(proc.stdout, deadline=time.monotonic() + 5, description="H2 owned") == "ready"
            (root / "child").write_text(f"{proc.pid} {mode}")
            replies = run_worker(root, "swift", journey="hades2.worker_mailbox." + mode)
        except subprocess.CalledProcessError as error:
            print(error.stderr[-1500:])
            raise
        finally:
            proc.terminate()
            stdout, _ = proc.communicate(timeout=5)
    return proc.pid, replies, stdout.decode().splitlines()


def environment(root):
    return patch.dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(root), MGT_PROFILE_OPERATIONS="0",
                      MGT_PROFILE_EVENTS=str(root / "events"), MGT_PROFILE_TRAITS="1",
                      MGT_PROFILE_CATALOG="2", MGT_PROFILE_RESOURCES="2")


def verify(root, run_worker):
    def journey(mode, requests, expected):
        pid, replies, trace = run(root, mode, requests, run_worker)
        assert trace == [f"executed:{n}" for n in expected], (mode, trace)
        assert [r["id"] for r in replies] == [r["id"] for r in requests]
        for row in replies:
            if row["ok"]:
                assert row["targetScope"] == {"kind": "process", "pid": pid}, row
        journal = root / f"recovery-{mode}.json"
        if mode in ("unknown", "mismatch"):
            doc = json.loads(journal.read_bytes())
            assert doc["pid"] == pid and len(doc["requests"]) == 1
            outstanding = doc["requests"][0]
            assert outstanding["requestId"] == VALUE["id"] and outstanding["outcome"] == "unknown"
        else:
            assert not journal.exists(), mode
        return pid, replies

    def count(row):
        return next(r["count"] for r in row["result"]["resources"] if r["id"] == "MetaCurrency")

    sequence = [read(1), VALUE, VALUE, read(2), RESTORE, read(3), CATALOG]
    pid, rows = journey("normal", sequence, range(1, 7))
    assert [r["result"] for r in rows] == python_replies(root, pid, sequence)
    assert rows[1] == rows[2] and [count(rows[i]) for i in (0, 3, 5)] == [100, 123, 100]
    assert [rows[i]["result"]["lastAction"]["requestId"] for i in (1, 4)] == [VALUE["id"], RESTORE["id"]]

    # Unclaimed requests expire before running. Their next explicit read can still use the lease.
    _, rows = journey("stopped", [read(1), read(2)], [2])
    assert rows[0]["error"]["code"] == "waiting" and count(rows[1]) == 100
    _, rows = journey("expired", [read(1), VALUE, read(2)], [1, 3])
    assert rows[1]["error"]["code"] == "waiting" and count(rows[2]) == 100

    # A fresh binding to the same PID and a replacement resident are distinct cases.
    _, rows = journey("rebound", [read(1), VALUE], [])
    assert all(row["error"]["code"] == "disconnected" for row in rows)
    _, rows = journey("changed", [read(1), VALUE, read(2)], [1, 2, 3])
    assert rows[1]["error"]["code"] == "resident_generation_missing" and count(rows[2]) == 100

    for mode, steps in (("tray", 6), ("receipt", 5)):
        _, rows = journey(mode, [read(1), VALUE, read(2), RESTORE, read(3)], range(1, steps + 1))
        assert count(rows[2]) == 123 and count(rows[4]) == 100
        if mode == "receipt":
            assert rows[1]["error"]["code"] == "action_observation_failed"
            state = rows[1]["state"]
            assert state["applied"] and state["duplicate"] is False
            assert state["resources"] == rows[0]["result"]["resources"]  # Last observed, not updated by the receipt.
        else:
            assert rows[1]["result"]["applied"]

    for mode in ("unknown", "mismatch"):
        _, rows = journey(mode, [read(1), VALUE, VALUE, read(2), RESTORE], [1, 2])
        assert rows[1] == rows[2] and rows[1]["error"]["code"] == "outcome_unknown"
        # The same unresolved action blocks both commands before a new execution.
        assert all(row["error"]["code"] == "outcome_unknown" and
                   row["error"]["presentation"] == "hades2.error.outcomeUnknownGeneric" for row in rows[3:])


def verify_owned_mailbox(root, run_worker):
    build_consumer(root)
    setup_resident(root)
    with environment(root):
        verify(root, run_worker)
    print("Hades II owned mailbox: Python parity, readback/restore, lease and recovery checks passed")
