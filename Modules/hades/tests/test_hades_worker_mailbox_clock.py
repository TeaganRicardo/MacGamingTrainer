"""Differential Hades I clock receipts against a synthetic rendezvous peer, no game or debugger."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
from unittest.mock import Mock
from uuid import uuid4

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core import mailbox_rendezvous as rdv  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.protocol import HOST_PROTOCOL_VERSION  # noqa: E402
from core.runtime_recovery import ProcessLifetime  # noqa: E402
from games.hades.client import HadesRuntimeClient  # noqa: E402
from games.hades.direct_mailbox import DirectHadesSidecar  # noqa: E402
from games.hades.recovery import HadesRecoveryJournal, process_identity  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402


class Peer:
    def __init__(self, directory, mode):
        self.journal = HadesRecoveryJournal(directory / "runtime-request.json")
        self.speed = 1
        self.mode = mode
        self.trace = []
        self.installs = 0

    def control(self, operation, payload=b"", **kwargs):
        self.trace.append((operation, payload, self.journal.describe()))
        status, sequence, tainted = 0, 0, False
        if operation == 2:
            value, = struct.unpack("<f", payload)
            if self.mode == "refuse":
                status, sequence = rdv.MGT_RDV_WAITING, 2
            else:
                self.speed = value
                sequence = 42
                if self.mode == "missing":
                    sequence = 0
                if self.mode == "mismatch":
                    self.speed = 9
                if self.mode == "unknown":
                    status, sequence, tainted = rdv.MGT_RDV_RESTART_REQUIRED, 4, True
                if self.mode == "lost":
                    raise rdv.RendezvousProtocolError("lost reply")
        elif operation == 4:
            assert payload == struct.pack("<I", 42)
            assert self.trace[-1][2]["outcome"] == "confirmed"
            if self.mode == "lost-ack":
                raise rdv.RendezvousProtocolError("lost ack")
        elif operation == 3:
            assert not payload
            if self.mode == "inactive" or (self.mode in ("replace", "lost-install") and self.installs == 1):
                status = rdv.MGT_RDV_UNAUTHORIZED
            elif self.mode != "failed-reset":
                self.speed = 1
                if self.mode == "lost-reset":
                    raise rdv.RendezvousProtocolError("lost reset")
        else:
            assert operation == 1 and not payload
            if self.mode == "lost-read" and self.installs == 1:
                raise rdv.RendezvousProtocolError("lost read")
            if self.mode == "timeout-read" and len(self.trace) == 1:
                raise TimeoutError("read timed out")
        return rdv.RendezvousControlReply(status, sequence, self.speed, True, tainted, "")

    def serve(self, server, game, helper, done):
        generation = None
        server.settimeout(0.05)
        while not done.is_set():
            try:
                channel, _ = server.accept()
            except TimeoutError:
                continue
            with channel:
                channel.settimeout(3)
                packet = channel.recv(rdv._REQUEST_STRUCT.size, socket.MSG_WAITALL)
                if not packet:  # A stale owner must disconnect before publication.
                    continue
                magic, version, op, sub, n, hi, lo, library, build = rdv._REQUEST_STRUCT.unpack(packet)
                assert (magic, version, library, build) == (rdv.MGT_RDV_MAGIC, rdv.MGT_RDV_VERSION, helper, game)
                status, flags, sequence, value = 0, rdv.MGT_RDV_RESP_READY, 0, 0
                if op == rdv.MGT_RDV_PING:
                    sequence = os.getpid()
                    if self.mode == "lost-ping":
                        continue
                    if self.mode == "bad-version":
                        version += 1
                    if self.mode == "bad-build":
                        build = uuid4().bytes
                elif op == rdv.MGT_RDV_INSTALL_SLOT:
                    assert lo and generation != (hi, lo)
                    generation = hi, lo
                    self.installs += 1
                    if self.mode == "lost-first-install" or (self.mode == "lost-install" and self.installs == 2):
                        continue
                else:
                    assert op == rdv.MGT_RDV_CONTROL and generation == (hi, lo)
                    try:
                        result = self.control(sub, rdv._recv_exact(channel, n))
                    except rdv.RendezvousProtocolError:
                        continue
                    except TimeoutError:
                        # Withhold the reply until the worker ends its read.
                        channel.settimeout(8)
                        assert channel.recv(1) == b""
                        continue
                    status, sequence, value = result.status, result.u32_value, result.f64_value
                    if result.tainted:
                        flags |= rdv.MGT_RDV_RESP_TAINTED
                channel.sendall(rdv._RESPONSE_STRUCT.pack(magic, version, status, flags, sequence, 0, value, library, build))


def oracle(peer, requests):
    sidecar = DirectHadesSidecar(lambda: None)
    sidecar.started = True
    runtime = HadesRuntimeClient(sidecar, recovery=peer.journal)
    runtime.pid = sidecar._transport.pid = os.getpid()
    runtime.process_identity = process_identity(os.getpid())
    runtime.connected = True
    sidecar._transport._client = peer
    sidecar._transport._lifetime = ProcessLifetime(runtime.pid, runtime.process_identity)

    def install(client, pid):
        client.installs += 1
        if client.mode == "lost-install" and client.installs == 2:
            raise rdv.RendezvousProtocolError("lost replacement lease")
        sidecar._transport._mailbox = Mock(installed=True, tainted=False, _pending_sequence=None)

    sidecar._transport._install = install
    install(peer, runtime.pid)
    results = {}
    for request in requests:
        key = request["id"]
        if key in results:
            yield results[key]
            continue
        try:
            if request["command"] == "set":
                result = runtime.set_game_speed(request["params"]["value"])
            elif request["command"] == "disconnect":
                result = runtime.disconnect()["gameSpeed"]
            else:
                result = runtime.current_game_speed()
        except AdapterError as error:
            result = (error.code, error.presentation)
        results[key] = result
        yield result
    sidecar.close()


def run(root, binary, mode, requests):
    reconnect = [{"id": "read-again", "command": "read"}] if mode in ("lost-read", "timeout-read") else []
    path = root / mode
    path.mkdir(mode=0o700)
    if mode == "journal-error":
        (path / "runtime-request.json.lock").mkdir()
    os.link(root / "stub.dylib", path / "stub.dylib")
    (path / "requests.json").write_text(json.dumps(requests))
    peer = Peer(path, mode)
    helper = rdv.slice_uuid_bytes(root / "stub.dylib", architecture="x86_64")
    game = uuid4()
    protocol = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]
    done = threading.Event()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server, ThreadPoolExecutor(1) as pool:
        server.bind(str(path / f"mgt-r-h1-{os.getpid()}.sock"))
        server.listen()
        task = pool.submit(peer.serve, server, game.bytes, helper, done)
        def request():
            proc = launch_fixture(
                [str(binary), str(path), str(os.getpid()), str(game), mode, str(protocol), str(HOST_PROTOCOL_VERSION)],
                journey="hades.worker_clock", budgets={"hades.worker_clock": 15}, check=True,
                env=dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(path)), stdout=subprocess.PIPE, text=True,
            )
            return [json.loads(line) for line in proc.stdout.splitlines()]

        try:
            rows = request()
            if peer.journal.describe() is not None:
                before = peer.journal.path.read_bytes()
                assert request()[0]["error"]["code"] == "restart_required"
                assert peer.journal.path.read_bytes() == before
            elif reconnect:
                (path / "requests.json").write_text(json.dumps(reconnect))
                rows.extend(request())
        finally:
            done.set()
            task.result()
    if mode == "journal-error":
        assert rows[0]["error"]["code"] == "recovery_failed"
        assert peer.installs == 0 and not peer.trace
        return
    if mode in ("stale", "bad-version", "bad-build", "lost-ping", "lost-first-install"):
        assert rows[0]["error"]["code"] == ("not_connected" if mode == "stale" else "incompatible"), rows
        assert not peer.trace and peer.journal.describe() is None
        return
    expected = Peer(path / "python", mode)
    actual = []
    for row in rows:
        assert "ok" in row, (mode, row)
        assert row["protocolVersion"] == HOST_PROTOCOL_VERSION
        assert row["gameID"] == "hades" and row["moduleProtocolVersion"] == protocol
        if row["ok"]:
            assert row["targetScope"] == {"kind": "process", "pid": os.getpid()}
            actual.append(row["result"]["gameSpeed"])
        else:
            actual.append((row["error"]["code"], row["error"]["presentation"]))
    wanted = list(oracle(expected, requests))
    if reconnect:
        wanted.extend(oracle(expected, reconnect))
    assert actual == wanted, (mode, actual, wanted)
    if reconnect:
        assert [op for op, _, _ in peer.trace] == [1, 1, 2, 4, 3, 1]
        assert peer.journal.describe() is None
    assert peer.installs == expected.installs, mode
    assert peer.trace == expected.trace, (mode, peer.trace, expected.trace)
    assert peer.journal.describe() == expected.journal.describe(), mode
    assert peer.speed == expected.speed, mode


with tempfile.TemporaryDirectory(prefix="h1-clock-", dir="/tmp") as temp:
    root = Path(temp)
    binary = root / "Clock"
    subprocess.run(["clang", "-dynamiclib", "-arch", "x86_64", "-x", "c", "-", "-o", root / "stub.dylib"],
                   input=b"void synthetic(void) {}", check=True)
    backend = ROOT / "Sources/Backend"
    runtime = ROOT / "Sources/Core/Runtime"
    subprocess.run([
        "swiftc", "-swift-version", "6", "-package-name", "MacGamingTrainer", "-parse-as-library",
        "-I", ROOT / "Native/CommandMailbox/SwiftClient",
        runtime / "BackendWire.swift", runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift",
        *sorted((backend / "State").glob("*.swift")), *sorted((backend / "Mailbox").glob("*.swift")),
        ROOT / "Modules/hades/worker/HadesMailboxClock.swift", Path(__file__).parent / "fixtures/MailboxClock.swift",
        "-o", binary,
    ], check=True, timeout=90)
    read = {"id": "a", "command": "read"}
    write = {"id": "b", "command": "set", "params": {"value": 2.1}}
    reset = {"id": "d", "command": "disconnect"}
    run(root, binary, "normal", [read, write, write, dict(read, id="c"), reset])
    for mode in ("lost-read", "timeout-read"):
        run(root, binary, mode, [read, dict(read, id="c"), write, reset])
    run(root, binary, "inactive", [read, reset])
    run(root, binary, "replace", [write, reset])
    run(root, binary, "lost-install", [write, reset])
    for mode in ("failed-reset", "lost-reset"):
        run(root, binary, mode, [write, reset, reset, dict(write, id="e")])
    run(root, binary, "bounds", [dict(write, id=str(v), params={"value": v}) for v in [-1, -0.0, 0, 1, 10, 11]] + [reset])
    for case in ["missing", "mismatch", "unknown", "lost", "lost-ack", "refuse",
                 "stale", "bad-version", "bad-build", "lost-ping", "lost-first-install", "journal-error"]:
        run(root, binary, case, [write, write, dict(write, id="e")])
print("hades_worker_mailbox_clock_ok")
