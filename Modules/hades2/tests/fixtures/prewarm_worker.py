"""Opt-in Hades II sidecar comparison. Use only a disposable signed fixture."""

import argparse
from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[4]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests/fixtures/lldb_worker"), str(ROOT / "tests")]

from measure import HERE, beats, command, image_id, prepare, runtime, wait_for_beats  # noqa: E402
from reference_module_project import MODULE_ID, create_swift_project, tool  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.runtime_recovery import ProcessLifetime, process_identity  # noqa: E402
from core.sidecar import DEFAULT_MAX_LINE_BYTES, JsonLineSidecarClient  # noqa: E402
from games.hades2.config import GAME_ARCHITECTURE, LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS  # noqa: E402
from games.hades2.transport_client import Hades2LuaTransport, _LLDBWorkerClient, _worker_released_target  # noqa: E402


def build_worker(root, build, python, native):
    cache = (native / "CMakeCache.txt").read_text().splitlines()
    llvm = Path(next(line.split("=", 1)[1] for line in cache if line.startswith("LLVM_DIR:"))).parents[2]
    library = next(name for name in runtime.LIBRARIES if name.startswith("libLLVM."))
    if image_id(llvm / "lib" / library) != image_id(python / runtime.APP_DIR / "lib" / library):
        raise RuntimeError("LLVM headers must accompany the packaged LLVM library")
    return prepare(
        root,
        build,
        python,
        native,
        worker_source=ROOT / "Modules/hades2/native/DebuggerWorker.cpp",
        extra_flags=(
            "-DNDEBUG",
            "-isystem",
            llvm / "include",
            Path(__file__).with_name("HeartbeatOwner.cpp"),
            root / "stage/lib" / library,
        ),
    )


def sidecar(argv, root, **extra):
    return JsonLineSidecarClient(
        list(map(str, argv)),
        cwd=root,
        env=dict(PATH="/usr/bin:/bin", HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root), **extra),
        reply_timeout_seconds=LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS,
        child_owns_cleanup=True,
        child_cleanup_pending=False,
    )


def run_session(channel, executable, *, ready=True, native=True):
    client = _LLDBWorkerClient(sidecar=channel)
    try:

        def call(method, **params):
            value, state = client.call("transport." + method, params)
            assert _worker_released_target(state) and state["tainted"] is False, state
            return value

        assert call("alive") is False
        assert call("prewarm", executable=str(executable)) is ready
        assert call("prewarm", executable=str(executable)) is False
        assert call("alive") is False
        if native:
            for method, params in (("prewarm", {"executable": "file\0suffix"}), ("attach", {})):
                try:
                    call(method, **params)
                except AdapterError as error:
                    assert error.code == "debugger_protocol", error
                else:
                    raise AssertionError("a malformed or unsupported request succeeded")
        assert call("detach") is True
        assert call("close") is True
        if native:
            assert channel._process.wait(timeout=5) == 0
    finally:
        client.close_without_request()


def check_framing(argv, root):
    # Exact bound, oversized prefix, malformed JSON, then another valid
    # request. EOF releases this worker without a transport.close request.
    hello = b'{"id":"a","method":"hello"}'
    padded = hello.ljust(DEFAULT_MAX_LINE_BYTES - 1)
    wire = b"\n".join((padded, padded + b" ", b"{", hello, b""))
    channel = sidecar(argv, root)
    result = subprocess.run(
        argv,
        input=wire,
        env=channel.env,
        cwd=root,
        stdout=subprocess.PIPE,
        check=True,
        timeout=channel.reply_timeout_seconds,
    )
    first, oversized, malformed, last = map(json.loads, result.stdout.splitlines())
    assert first == last and last["id"] == "a" and last["result"]["capabilities"] == ["prewarm"]
    for invalid in (oversized, malformed):
        assert invalid["id"] is None and invalid["error"]["code"] == "debugger_protocol"


def python_sidecar(python, root):
    return sidecar(
        [python / "bin/python3", "-B", "-u", "-m", "games.hades2.lldb_worker"],
        root,
        PYTHONNOUSERSITE="1",
        PYTHONPATH=os.pathsep.join(map(str, (python / runtime.APP_DIR / runtime.PYTHON_ABI, ROOT / "Backend"))),
    )


@contextmanager
def heartbeat(root):
    ticks = root / "ticks"
    ticks.unlink(missing_ok=True)
    with subprocess.Popen(["./heartbeat"], cwd=root, stdin=subprocess.PIPE) as child:
        try:
            wait_for_beats(ticks, 6)
            identity = process_identity(child.pid, 2)
            assert identity
            yield child, identity
        finally:
            if child.poll() is None:
                child.kill()


def assert_running(root, child, identity):
    ticks = root / "ticks"
    wait_for_beats(ticks, len(beats(ticks)) + 6)
    # While traced macOS can temporarily transfer wait ownership to
    # debugserver. Popen.poll() would cache ECHILD as a clean exit.
    assert process_identity(child.pid, 2) == identity


def transport_for(channel):
    transport = Hades2LuaTransport()
    transport._worker = _LLDBWorkerClient(sidecar=channel, on_state=transport._adopt_state)
    return transport


def expect_refusal(transport, pid, code):
    try:
        transport.attach(pid)
    except AdapterError as error:
        assert error.code == code, (error.code, error.diagnostic)
    else:
        raise AssertionError("unexpected target accepted")
    assert transport.pid is None and not transport.cleanup_pending and transport.pending_resume_pid is None


def sign(path):
    command("codesign", "-f", "-s", "-", "--timestamp=none", path)
    command("codesign", "--verify", "--strict", path)


def build_heartbeat(root, *flags):
    executable = root / "heartbeat"
    command(
        "xcrun",
        "clang",
        "-arch",
        GAME_ARCHITECTURE,
        *flags,
        Path(__file__).with_name("OwnedHeartbeat.c"),
        "-o",
        executable,
    )
    sign(executable)
    return executable


def check_attachment(worker, root, python):
    executable = build_heartbeat(root)
    argv = [worker, GAME_ARCHITECTURE, image_id(executable)]
    with heartbeat(root) as (child, identity):
        for mode in ("detach", "close", "eof"):
            channel = sidecar([*argv, identity], root)
            transport = transport_for(channel)
            with closing(transport._worker) as client:
                assert "verifiedReadOnlyAttach" in client.call("hello")[0]["capabilities"]
                assert client.call("transport.prewarm", {"executable": str(executable)})[0] is True
                worker_pid = channel._process.pid
                start = time.monotonic()
                transport.attach(child.pid)
                elapsed = time.monotonic() - start
                assert transport.pid == child.pid and transport.alive()
                assert channel._process.pid == worker_pid
                assert_running(root, child, identity)
                print(json.dumps(dict(release=mode, roundTrip=elapsed, **transport.last_attach_profile)), flush=True)
                transport.attach(child.pid)
                assert transport.last_attach_profile["reused"]
                if mode == "detach":
                    transport.detach()
                    assert not transport.alive() and transport.pid is None
                    assert not transport.cleanup_pending and transport.pending_resume_pid is None
                    assert_running(root, child, identity)
                    transport.attach(child.pid)
                    assert transport.alive() and transport.last_attach_profile["attachProcess"] > 0
                    transport.detach()
                elif mode == "eof":
                    channel._process.stdin.close()
                    assert channel._process.wait(timeout=5) == 0
                    # EOF delivers no release receipt. The parent must still
                    # surface its unresolved ownership instead of retrying.
                    try:
                        transport.close()
                    except AdapterError as error:
                        assert error.code == "detach_failed"
                    else:
                        raise AssertionError("missing release receipt was accepted")
                else:
                    transport.close()
                    assert transport.pid is None and not transport.cleanup_pending
            assert_running(root, child, identity)

        for args, code in (
            (argv, "disconnected"),
            ([*argv, identity + "-stale"], "disconnected"),
            ([worker, GAME_ARCHITECTURE, image_id(worker), identity], "incompatible"),
            ([worker, "x86_64", image_id(executable), identity], "incompatible"),
        ):
            with closing(transport_for(sidecar(args, root))) as transport:
                expect_refusal(transport, child.pid, code)
            assert_running(root, child, identity)

        # Roll back between sessions. The original binding must obtain its own
        # debugger stop, refuse this non-game image, then release the same PID.
        with closing(transport_for(python_sidecar(python, root))) as transport:
            expect_refusal(transport, child.pid, "incompatible")
            assert transport.last_attach_profile["attachProcess"] > 0
        assert_running(root, child, identity)

        with closing(transport_for(sidecar([*argv, identity], root))) as transport:
            transport.attach(child.pid)
            child.stdin.close()
            deadline = time.monotonic() + 5
            while transport.alive() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not transport.alive()
            transport.detach()
            assert child.wait(timeout=5) == 0
            with heartbeat(root) as (replacement, start):
                expect_refusal(transport, replacement.pid, "disconnected")
                assert_running(root, replacement, start)
                with closing(transport_for(sidecar([*argv, start], root))) as fresh:
                    fresh.attach(replacement.pid)
                    assert fresh.alive()
                assert_running(root, replacement, start)
    print("PASS: owned attachment, reuse, release, EOF, mismatch, Python rollback, exit and replacement")


def build_consumer(root, game, *flags):
    helper = root / "owned.dylib"
    image = ",".join(map(str, uuid.UUID(game).bytes))
    command(
        "xcrun",
        "clang",
        "-arch",
        GAME_ARCHITECTURE,
        "-std=c11",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-dynamiclib",
        "-I",
        ROOT / "Native/CommandMailbox",
        f"-DMGT_SUPPORTED_GAME_UUID_BYTES={image}",
        *flags,
        Path(__file__).with_name("OwnedMailbox.c"),
        "-o",
        helper,
    )
    sign(helper)
    return helper


def build_client(root, *, adapter=ROOT / "tests/fixtures/swift/MailboxClient.swift", sources=()):
    checkout = root / "checkout"
    module = create_swift_project(checkout)
    shutil.copy2(adapter, module / "worker/ReferenceWorker.swift")
    for name in sources:
        shutil.copy2(ROOT / "Modules/hades2/worker" / name, module / "worker" / name)
    swift = root / "swift-client"
    tool(checkout, "build_swift_worker.py", MODULE_ID, "--output", swift)
    sign(swift)
    return [swift, module / "module.json", "--game", MODULE_ID]


def check_swift_handoff(swift, root, child, identity, helper, game):
    # No debugger exists now. Use the same Swift adapter as the Core
    # differential test, with the signed heartbeat's actual image UUID.
    def session(*commands):
        directory = root / ("session-" + commands[0])
        directory.mkdir(mode=0o700)
        manifest = dict(version=1, inlineBytes=1048576, hostPID=os.getpid())
        (directory / "session.json").write_text(json.dumps(manifest))
        env = dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(root), MGT_JSONL_SESSION_V1=str(directory))
        params = dict(pid=child.pid, helper=str(helper), uuid=game, arch=GAME_ARCHITECTURE)
        wire = "".join(json.dumps(dict(id=name, command=name, params=params)) + "\n" for name in commands)
        output = subprocess.check_output(swift, input=wire, cwd=root, env=env, text=True, timeout=10)
        assert_running(root, child, identity)
        replies = [json.loads(line) for line in output.splitlines()]
        assert all(r["ok"] for r in replies), replies
        return replies

    replies = session("mutation", "mutation", "count")
    assert replies[0] == replies[1] and [r["result"]["count"] for r in replies] == ["1", "1", "1"]
    assert not session("worker_loss")  # Exit after completion, before acknowledgement.
    assert len(session("reconnect")) == 1  # Fresh Swift worker requires a target restart.
    assert (root / "executed").read_text().splitlines() == ["mutation:1", "count:1", "mutation:2"]


def expect_missing_resident(root, argv, lifetime, path):
    with closing(transport_for(sidecar(argv, root))) as transport:
        try:
            transport._bootstrap_mailbox(lifetime, path)
        except AdapterError as error:
            assert error.code == "incompatible", error
            assert transport.last_attach_profile["attachProcess"] > 0
            assert transport.pid is None and not transport.cleanup_pending and transport.pending_resume_pid is None
        else:
            raise AssertionError("missing or mismatched mailbox accepted")


def check_handoff(worker, root):
    executable = build_heartbeat(root, "-DMGT_OWNED_MAILBOX=1")
    game = image_id(executable)
    helper = build_consumer(root, game)
    swift = build_client(root)
    with heartbeat(root) as (child, identity):
        path = root / f"mgt-r-test-{child.pid}.sock"
        lifetime = ProcessLifetime(child.pid, identity)
        argv = [worker, GAME_ARCHITECTURE, game, identity]
        expect_missing_resident(root, [*argv, game], lifetime, path)  # Wrong helper UUID.
        assert_running(root, child, identity)

        channel = sidecar([*argv, image_id(helper)], root)
        transport = transport_for(channel)
        client = transport._worker
        try:
            assert "verifiedResidentHandoff" in client.call("hello")[0]["capabilities"]
            assert client.call("transport.prewarm", {"executable": str(executable)})[0] is True
            bootstrap = dict(pid=child.pid, processIdentity=identity, socketPath=str(path))
            for method, params, code in (
                ("attach", dict(pid=float(child.pid)), "debugger_protocol"),
                ("bootstrap_mailbox", dict(bootstrap, pid=float(child.pid)), "debugger_protocol"),
                ("bootstrap_mailbox", dict(bootstrap, pid=os.getpid()), "disconnected"),
                ("bootstrap_mailbox", dict(bootstrap, processIdentity=identity + "-stale"), "disconnected"),
                ("bootstrap_mailbox", dict(bootstrap, socketPath=str(root / "other.sock")), "disconnected"),
            ):
                try:
                    client.call("transport." + method, params)
                except AdapterError as error:
                    assert error.code == code, error
                    assert transport.pid is None and not transport.last_attach_profile
                else:
                    raise AssertionError(f"invalid {method} accepted")
            transport._bootstrap_mailbox(lifetime, path)
            assert transport.last_attach_profile["attachProcess"] > 0 and not transport.alive()
            print(json.dumps(transport.last_attach_profile))
            assert client.call("transport.close")[0] is True
            assert channel._process.wait(timeout=5) == 0
        finally:
            client.close_without_request()
        assert_running(root, child, identity)

        check_swift_handoff(swift, root, child, identity, helper, game)
        path.unlink()  # Mapped helper alone is insufficient without a socket.
        expect_missing_resident(root, [*argv, image_id(helper)], lifetime, path)
        assert_running(root, child, identity)

    # Conversely, a matching file and socket on disk do not establish that
    # the target loaded the helper. Start the plain child without a mailbox.
    plain = build_heartbeat(root)
    with heartbeat(root) as (child, identity), socket.socket(socket.AF_UNIX) as decoy:
        path = root / f"mgt-r-test-{child.pid}.sock"
        decoy.bind(str(path))
        argv = [worker, GAME_ARCHITECTURE, image_id(plain), identity, image_id(helper)]
        expect_missing_resident(root, argv, ProcessLifetime(child.pid, identity), path)
        assert_running(root, child, identity)
    print("PASS: verified resident handoff, explicit debugger exit, Swift lease, duplicate, lost ACK, no replay")


def main():
    if not __debug__:
        raise SystemExit("Run this fixture without Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("build", type=Path)
    parser.add_argument("--native-build", type=Path, required=True)
    parser.add_argument("--attach", action="store_true")
    parser.add_argument("--handoff", action="store_true")
    args = parser.parse_args()
    command("codesign", "--verify", "--deep", "--strict", args.app)
    python = args.app.resolve() / "Contents/Resources/Python/arm64"
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        worker = build_worker(root, args.build.resolve(), python, args.native_build.resolve())
        if args.attach:
            check_attachment(worker, root, python)
        if args.handoff:
            check_handoff(worker, root)
        if args.attach or args.handoff:
            return
        fixture = root / "signed 可执行文件"
        command("xcrun", "clang", "-arch", GAME_ARCHITECTURE, HERE / "heartbeat.c", "-o", fixture)
        sign(fixture)
        argv = [worker, GAME_ARCHITECTURE, image_id(fixture)]
        check_framing(argv, root)
        run_session(sidecar(argv, root), fixture)
        run_session(sidecar(argv, root), root / "absent", ready=False)
        run_session(sidecar([worker, "x86_64", image_id(fixture)], root), fixture, ready=False)
        run_session(sidecar([worker, GAME_ARCHITECTURE, image_id(worker)], root), fixture, ready=False)
        # A dead speculative worker is disposable. A subsequent explicit
        # session can choose the unmodified Python worker in the same client.
        channel = sidecar(argv, root)
        client = _LLDBWorkerClient(sidecar=channel)
        try:
            assert client.call("transport.alive")[0] is False
            channel._process.kill()
            assert channel._process.wait(timeout=5) < 0
            assert not client.available and not channel.cleanup_quarantined
        finally:
            client.close_without_request()
        run_session(python_sidecar(python, root), fixture, native=False)
        print("PASS: native prewarm, missing file, UUID mismatch, idle worker loss, Python rollback")


if __name__ == "__main__":
    main()
