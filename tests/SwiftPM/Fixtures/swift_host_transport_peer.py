"""Independent stdlib peer for the Swift Host large-message lifecycle test.

The temporary filename selects a blocked worker, malformed reply, or the
normal echo. It knows only the fixture's framing and replies.
"""

import json
import os
from pathlib import Path
import re
import signal
import struct
import sys
import time
from uuid import uuid4
directory = Path(os.environ['MGT_JSONL_SESSION_V1'])
with (Path(__file__).parent / 'sessions.jsonl').open('a') as log:
    log.write(json.dumps(str(directory)) + '\n')
# Every deliberately broken business-receipt fixture first greets correctly;
# this keeps the framing and unknown-outcome controls aimed at the business write.
greet = json.loads(sys.stdin.buffer.readline())
assert greet["command"] == "hello" and greet["params"] == {}
sys.stdout.buffer.write(json.dumps(dict(type="result", id=greet["id"], protocolVersion=6,
    moduleProtocolVersion=1, gameID="fixture", ok=True,
    result={"backendVersion": "fixture", "hostProtocolVersion": 6, "game": {"id": "fixture"}})).encode() + b"\n")
sys.stdout.buffer.flush()

if Path(__file__).name == 'blocked.py':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    child = os.fork()
    if child == 0:
        os.closerange(3, os.sysconf('SC_OPEN_MAX'))
        time.sleep(30)
        os._exit(0)
    (Path(__file__).parent / 'child').write_text(str(child))
    (Path(__file__).parent / 'ready').write_text('ready')
    time.sleep(30)
    raise SystemExit(0)
invalid_replies = {
    'invalid-overflow.py': b'1e309',
    'invalid-nan.py': b'NaN',
    'invalid-infinity.py': b'Infinity',
    'invalid-key.py': b'{1:2}',
    'invalid-utf8.py': b'"\xff"',
    'invalid-string.py': b'"\\uZZZZ"',
}
if Path(__file__).name in invalid_replies:
    request = json.loads(sys.stdin.readline())
    prefix = json.dumps({'type': 'result', 'id': request['id'], 'protocolVersion': 6,
                         'moduleProtocolVersion': 1, 'gameID': 'fixture', 'ok': True})[:-1]
    sys.stdout.buffer.write(prefix.encode() + b', "result":{"value":'
                            + invalid_replies[Path(__file__).name] + b'}}\n')
    sys.stdout.buffer.flush()
    sys.stdin.read()
    raise SystemExit(0)

# Verify the independent v1 reader sees the session record with negotiated range & capabilities.
config = json.loads((directory / "session.json").read_bytes())
assert set(config) == {"version", "inlineBytes", "hostPID", "hostProtocolRange", "capabilities"}
assert type(config["version"]) is int and type(config["inlineBytes"]) is int and type(config["hostPID"]) is int
assert config["version"] == 1 and config["hostPID"] == os.getppid()
assert config["hostProtocolRange"] == {"minimum": 6, "maximum": 6}
assert isinstance(config["capabilities"], list) and "file_channel_v1" in config["capabilities"]
inline_bytes = config["inlineBytes"]
assert 4096 <= inline_bytes <= 1_048_576


def read_request(line):
    envelope = json.loads(line)
    if envelope.get("type") != "mgt.file":
        return envelope, False
    assert set(envelope) == {"type", "id", "file", "bytes"}
    assert re.fullmatch(r"payload-[0-9a-f]{32}\.json", envelope["file"])
    path = directory / envelope["file"]
    payload = path.read_bytes()
    assert len(payload) == envelope["bytes"] >= inline_bytes
    path.unlink()
    request = json.loads(payload)
    assert request["id"] == envelope["id"]
    return request, True


def send_payload(payload, request_id):
    if len(payload) + 1 > inline_bytes:
        name = f"payload-{uuid4().hex}.json"
        with os.fdopen(os.open(directory / name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as file:
            file.write(payload)
        control = json.dumps(dict(type="mgt.file", id=request_id, file=name, bytes=len(payload))).encode()
        if Path(__file__).name == "invalid-file-length.py":
            # The descriptor still decodes to an integral Int with JSONDecoder.
            control = control[:-1] + b".0}"
        else:
            control = control.replace(b'"mgt.file"', br'"mgt\u002efile"').replace(b'"bytes"', br'"\u0062ytes"')
        payload = control
    sys.stdout.buffer.write(payload + b"\n")
    sys.stdout.buffer.flush()


def send_reply(reply):
    payload = json.dumps(reply, ensure_ascii=False, allow_nan=False).encode()
    send_payload(payload, reply["id"])


mode = Path(__file__).name
if mode in {"invalid-duplicate-inline.py", "invalid-duplicate-file.py", "invalid-file-length.py"}:
    request_id = read_request(sys.stdin.buffer.readline())[0]["id"]
    prefix = json.dumps({"type": "result", "id": request_id, "protocolVersion": 6,
                         "moduleProtocolVersion": 1, "gameID": "fixture", "ok": True})[:-1].encode()
    if mode == "invalid-duplicate-inline.py":
        # Escaped spelling names the same member and conflicts about success.
        payload = prefix + br', "o\u006b":false, "result":{}}'
        assert len(payload) + 1 <= inline_bytes
    elif mode == "invalid-file-length.py":
        payload = prefix + b', "result":{"padding":"' + b'x' * inline_bytes + b'"}}'
    else:
        # Force file framing, with conflicting nested target evidence.
        payload = (prefix + b', "targetScope":{"kind":"process","pid":42,"kind":"independent"},'
                   b' "result":{"padding":"' + b'x' * inline_bytes + b'"}}')
        assert len(payload) + 1 > inline_bytes
    send_payload(payload, request_id)
    sys.stdin.buffer.read()
    raise SystemExit(0)


for calls, line in enumerate(sys.stdin.buffer, start=1):
    request, file_backed = read_request(line)
    params = request["params"]
    result = {"payload": params.get("payload"), "calls": calls}
    if request["command"].startswith("core.save."):
        result["received"] = params
        result["fileBacked"] = file_backed
    if "numbers" in params:
        result["numbers"] = params["numbers"]
        result["numberBits"] = [format(struct.unpack(">Q", struct.pack(">d", value))[0], "x")
                                for value in params["numbers"]]
        result["negativeZero"] = -0.0
        detail = -0.0
        for level in reversed(range(250)):
            detail = {"entries": [level, detail]}
        result["detail"] = detail
        result["integerMetadata"] = params["integerMetadata"]
        result["integerTypes"] = [type(value) is int for value in params["integerMetadata"].values()]
        result["witnessContent"] = {"n": "0", "s:n": {"n": "1"}, "\u0301key": "\u0301value",
                                    "values": [True, False, None, '{"n":"0"}']}
    reply = dict(type="result", id=request["id"], protocolVersion=6,
                 moduleProtocolVersion=1, gameID="fixture", ok=True, result=result)
    if "numbers" in params:
        reply["state"] = {key: value for key, value in result.items() if key not in {"payload", "calls"}}
    send_reply(reply)
