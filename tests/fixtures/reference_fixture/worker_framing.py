"""Run the prebuilt Reference worker with no legacy framing or backend imports."""

import json
import os
from pathlib import Path
import re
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
                    + frame("ec", echo) + frame("ec", echo, "ed"))
    with raw.open("rb") as stdin:
        result = subprocess.run([worker, manifest, "--game", module["id"]], env=env, cwd=root,
                                stdin=stdin, capture_output=True, check=True, timeout=12)
    lines = result.stdout.splitlines(keepends=True)
    assert len(lines) == 21 and all(len(line) <= 4096 for line in lines)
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
    assert rows[11]["result"] == {"connected": True, "enabled": False, "gold": 0}
    assert [row["result"]["gold"] for row in rows[12:]] == [0, 17, 0, 42, 0, 0, 42]
    assert rows[12] == rows[16] and rows[14] == rows[17]
    assert not list(session.glob("payload-*.json"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check(Path(folder).resolve(), Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
