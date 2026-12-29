"""Run the prebuilt Reference worker with no legacy framing or backend imports."""

import json
import os
from pathlib import Path
import re
import select
import subprocess
import sys
import tempfile


def check(root, worker, manifest):
    # Controls a real Host won't send. A rejected line must leave the next request intact.
    module = json.loads(manifest.read_bytes())
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root))
    session = root / "session"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
    env["MGT_JSONL_SESSION_V1"] = str(session)
    raw = root / "controls"
    def frame(identity, data, token=None):
        data = data.ljust(4500)
        name = "payload-" + (token or identity).zfill(32) + ".json"
        (session / name).write_bytes(data)
        return json.dumps(dict(type="mgt.file", id=identity, file=name, bytes=len(data))).encode() + b"\n"

    # A replay needs its own consumable reply file, not the prior frame.
    text = "合法\n\x00" * 27000
    echo = json.dumps(dict(id="ec", command="status", params=dict(probe="echo", text=text)),
                      ensure_ascii=False).encode()
    raw.write_bytes(b'garbage\n' + b'x' * 40000 + b'\n'
                    b'{"id":"bad","type":"mgt.file","file":"other","bytes":4096}\n'
                    b'{"id":"bad-params","command":"status","params":false}\n'
                    b'{"id":"ok","command":"connect"}\n'
                    b'{"id":"number","command":"set_gold","params":{"value":1.0}}\n'
                    b'{"id":"number","command":"set_gold","params":{"value":1}}\n'
                    b'{"id":"comma","command":"set_gold","params":{"value":456, }}\n'
                    b'{"id":"outer","command":"set_enabled","params":{"value":true},}\n'
                    b'{"id":"list","command":"set_enabled","params":{"value":[true,\t]}}\n'
                    + frame("10", b'{"id":"10","command":"set_gold","params":{"value":123,\r }}')
                    + b'{"id":"after","command":"status","params":{"note":"\\\", }"}}\n'
                    b'{"id":"zero","command":"set_gold","params":{"value":-0}}\n'
                    b'{"id":"later","command":"set_gold","params":{"value":17}}\n'
                    + frame("14", b'{"id":"14","command":"set_gold","params":{"value":-0}}')
                    + b'{"id":"last","command":"set_gold","params":{"value":42}}\n'
                    b'{"id":"zero","command":"set_gold","params":{"value":0}}\n'
                    b'{"id":"14","command":"set_gold","params":{"value":0}}\n'
                    b'{"id":"end","command":"status"}\n'
                    b'{"id":"exp","command":"set_gold","params":{"value":1e0}}\n'
                    b'{"id":"exp","command":"set_gold","params":{"value":1}}\n'
                    + frame("ec", echo) + frame("ec", echo, "ed"))
    with raw.open("rb") as stdin:
        result = subprocess.run([worker, manifest, "--game", module["id"]], env=env, cwd=root,
                                stdin=stdin, capture_output=True, check=True, timeout=12)
    lines = result.stdout.splitlines(keepends=True)
    assert len(lines) == 23 and all(len(line) <= 4096 for line in lines)
    rows = [json.loads(line) for line in lines[:-2]]
    frames = [json.loads(line) for line in lines[-2:]]
    assert frames[0]["file"] != frames[1]["file"]
    replies = []
    for control in frames:
        assert control["id"] == "ec" and control["type"] == "mgt.file"
        assert re.fullmatch(r"payload-[a-f0-9]{32}\.json", control["file"])
        path = session / control["file"]
        data = path.read_bytes()
        assert len(data) == control["bytes"] > 4096
        reply = json.loads(data)
        assert reply["id"] == "ec" and reply["ok"] and reply["result"] == {"echo": text}
        replies.append(data)
        path.unlink()
    assert replies[0] == replies[1]
    assert [row["id"] for row in rows[:7]] == [None, None, "bad", "bad-params", "ok", "number", "number"]
    assert all(row["error"]["code"] == "invalid_request" for row in rows[:4])
    assert rows[5]["error"]["code"] == "invalid_value"
    assert rows[6]["error"]["code"] == "duplicate_conflict"
    assert all(row["error"]["code"] == "invalid_request" for row in rows[7:11])
    assert [row["id"] for row in rows[7:11]] == [None, None, None, "10"]
    assert rows[11]["result"] == {"connected": True, "enabled": False, "active": False, "gold": 0, "sampleScale": 1, "sampleChance": 25, "sampleOutput": 80}
    assert [row["result"]["gold"] for row in rows[12:19]] == [0, 17, 0, 42, 0, 0, 42]
    assert [row["error"]["code"] for row in rows[19:]] == ["invalid_value", "duplicate_conflict"]
    assert rows[12] == rows[16] and rows[14] == rows[17]
    assert not list(session.glob("payload-*.json"))


def check_request_member_replay(root, worker, manifest):
    """The Worker preserves the legacy winner and freezes its normalized receipt."""
    session = root / "request-member-session"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
    identity = json.loads(manifest.read_bytes())["id"]
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_JSONL_SESSION_V1=str(session))
    repeated = (
        br'{"id":"first","\u0069d":"last","command":"status","params":'
        br'{"probe":"echo","text":12,"\u0074ext":9007199254740993},"unknown":"one","unknown":"two"}'
    )
    # Darwin Foundation historically kept the first exact key, whereas
    # Corelibs Foundation kept the last. Test both the value and replay stamp.
    legacy_first = sys.platform == "darwin"
    request_id = "first" if legacy_first else "last"
    echo = 12 if legacy_first else 9007199254740993
    effective = dict(id=request_id, command="status", params=dict(probe="echo", text=echo),
                     unknown="one" if legacy_first else "two")
    payload = json.dumps(effective).encode().ljust(4500)
    name = "payload-" + "c" * 32 + ".json"
    path = session / name
    path.write_bytes(payload)
    control = json.dumps(dict(type="mgt.file", id=request_id, file=name, bytes=len(payload))).encode()
    effective["unknown"] = "changed"
    conflict = json.dumps(effective).encode()
    run = subprocess.run([worker, manifest, "--game", identity], env=env, cwd=root,
                         input=b"\n".join([repeated, control, conflict]) + b"\n",
                         capture_output=True, check=True, timeout=12)
    lines = run.stdout.splitlines()
    assert len(lines) == 3 and lines[0] == lines[1], lines
    first, _, refused = map(json.loads, lines)
    assert first["ok"] and first["id"] == request_id and first["result"] == {"echo": echo}, first
    assert not refused["ok"] and refused["id"] == request_id
    assert refused["error"]["code"] == "duplicate_conflict", refused
    assert not path.exists()


def check_descriptors(root, worker, manifest):
    """Only an exact v1 file control can consume its file and dispatch."""
    session = root / "descriptor-session"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
    identity = json.loads(manifest.read_bytes())["id"]
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_JSONL_SESSION_V1=str(session))
    name = "payload-" + "a" * 32 + ".json"
    file = session / name
    body = b'{"id":"file-connect","command":"connect"}'.ljust(4500)
    file.write_bytes(body)
    valid = dict(id="file-connect", type="mgt.file", file=name, bytes=len(body))
    controls = [valid | {"bytes": value} for value in (4500.0, "4500", True, 4095, 2**64 - 1)]
    controls += [valid | {"extra": "not a v1 member"}, {key: value for key, value in valid.items() if key != "bytes"}]
    transcript = [*controls, {"id": "before-file", "command": "status"}, valid, {"id": "after-file", "command": "status"}]
    lines = [json.dumps(item).encode() for item in transcript]
    # Valid JSON escape spellings are not a distinct wire key or frame type.
    lines[-2] = lines[-2].replace(b'"mgt.file"', br'"mgt\u002efile"').replace(b'"bytes"', br'"\u0062ytes"')
    # A repeated control key, even with an alternative escape spelling, must
    # not consume the same pending file or execute its command.
    duplicate = json.dumps(valid).encode()[:-1] + br', "\u0062ytes": 4500}'
    lines.insert(len(controls), duplicate)
    run = subprocess.run([worker, manifest, "--game", identity], env=env, cwd=root,
                         input=b"\n".join(lines) + b"\n",
                         capture_output=True, check=True, timeout=12)
    receipts = [json.loads(line) for line in run.stdout.splitlines()]
    assert len(receipts) == len(lines)
    duplicate_reply = receipts.pop(len(controls))
    assert duplicate_reply["id"] is None and duplicate_reply["error"]["code"] == "invalid_request", duplicate_reply
    assert duplicate_reply["error"]["diagnostic"] == "Duplicate key in backend receipt.", duplicate_reply
    assert [row["id"] for row in receipts] == [item["id"] for item in transcript]
    for reply in receipts[:len(controls)]:
        assert not reply["ok"] and reply["error"]["code"] == "invalid_request", reply
        assert reply["error"]["diagnostic"] == "Invalid private message descriptor.", reply
    initial, attached, final = receipts[-3:]
    assert initial["ok"] and initial["result"]["connected"] is False
    assert attached["ok"] and final["ok"] and final["result"]["connected"] is True
    assert not file.exists()


def check_termination(root, worker, manifest, mode):
    """A stalled or vanished Host must not prevent serial adapter cleanup."""
    identity = json.loads(manifest.read_bytes())["id"]
    session = root / ("termination-" + mode)
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=1048576, hostPID=os.getpid())))
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_JSONL_SESSION_V1=str(session))
    request = {"id": "ready", "command": "status", "params": {"probe": "lease", "root": str(session)}}
    with subprocess.Popen([worker, manifest, "--game", identity], env=env, cwd=root,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        try:
            process.stdin.write(json.dumps(request).encode() + b'\n')
            if mode == "partial":
                process.stdin.write(b'{"id":"partial"')
            process.stdin.flush()
            assert select.select([process.stdout], [], [], 10)[0], "no response to lease request"
            ready = json.loads(process.stdout.readline())
            assert ready["id"] == "ready" and ready["ok"], ready
            if mode != "partial":
                # Start one frame larger than the OS pipe but below the negotiated limit.
                # Readiness proves the Worker reached stdout without draining its bytes.
                text = "a" * (512 * 1024)
                echo = {"id": "echo", "command": "status", "params": {"probe": "echo", "text": text}}
                process.stdin.write(json.dumps(echo).encode() + b'\n')
                process.stdin.flush()
                assert select.select([process.stdout], [], [], 10)[0], "no output from large reply"
            if mode == "drain":
                # A normal final unterminated request must still receive its full reply.
                data, _ = process.communicate(b'{"id":"end","command":"status"}', timeout=10)
                first, last = map(json.loads, data.splitlines())
                assert first["id"] == "echo" and first["result"]["echo"] == text
                assert last["id"] == "end" and last["ok"]
            elif mode == "closed":
                process.stdout.close()
            else:
                for _ in range(4):
                    process.terminate()
            assert process.wait(timeout=5) == 0, mode
            if mode == "partial":
                assert process.stdout.read() == b"", "partial command processed during shutdown"
            elif mode == "blocked":
                assert b"\n" not in process.stdout.read(), "test did not fill the output pipe"
            assert (session / "closed").read_bytes() == b"closed", mode
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)


def check_session_record(root, worker, manifest):
    """An independent v1 writer exercises the actual worker startup decoder."""
    session = root / "v1-session"
    session.mkdir(mode=0o700)
    directory = session / "session.json"
    identity = json.loads(manifest.read_bytes())["id"]
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_JSONL_SESSION_V1=str(session))
    valid = {"version": 1, "inlineBytes": 4096, "hostPID": os.getpid()}
    for record, accepted in [
        (valid | {"inlineBytes": 1_048_576, "extra": "ignored"}, True),
        (valid | {"version": 2}, False), (valid | {"hostPID": os.getppid()}, False),
        (valid | {"inlineBytes": 4095}, False), (valid | {"inlineBytes": 1_048_577}, False),
        (valid | {"inlineBytes": None}, False),
    ]:
        directory.write_text(json.dumps(record))
        run = subprocess.run([worker, manifest, "--game", identity], env=env, cwd=root,
                             input=b'{"id":"v1","command":"hello"}\n', capture_output=True, timeout=12)
        if accepted:
            assert run.returncode == 0 and json.loads(run.stdout)["ok"], run
        else:
            assert run.returncode != 0 and not run.stdout, run


def check_error_presentations(root, worker, manifest, keys):
    module = json.loads(manifest.read_bytes())
    session = root / "presentation-session"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
    env = dict(PATH=os.defpath, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_JSONL_SESSION_V1=str(session))
    requests = (
        "not json",
        '{"id":"","command":"status","params":{}}',
        '{"id":"a","command":"status","params":{}}',
        '{"id":"a","command":"other","params":{}}',
        '{"id":"b","command":"status","params":{"v":NaN}}',
    )
    process = subprocess.run([worker, manifest, "--game", module["id"]], env=env, cwd=root,
                             input=("\n".join(requests) + "\n").encode(), capture_output=True,
                             check=True, timeout=12)
    replies = [json.loads(line) for line in process.stdout.splitlines()]
    assert [reply["ok"] for reply in replies] == [False, False, True, False, False], replies
    assert [reply["error"]["code"] for reply in replies if not reply["ok"]] == [
        "invalid_request", "invalid_request", "duplicate_conflict", "invalid_request",
    ], replies
    assert replies[2]["result"] == {"connected": False, "enabled": False, "active": False, "sampleScale": 1, "sampleChance": 25, "sampleOutput": 80}
    for reply in replies:
        if not reply["ok"]:
            assert reply["error"]["presentation"] in keys and reply["error"].get("diagnostic"), reply


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder).resolve()
        worker, manifest = (Path(arg).resolve() for arg in sys.argv[1:3])
        check(root, worker, manifest)
        check_request_member_replay(root, worker, manifest)
        check_session_record(root, worker, manifest)
        for mode in ("partial", "drain", "closed", "blocked"):
            check_termination(root, worker, manifest, mode)
        check_descriptors(root, worker, manifest)
        if len(sys.argv) == 4:
            check_error_presentations(root, worker, manifest, set(json.loads(Path(sys.argv[3]).read_bytes())))
