"""Opt-in Hades II sidecar comparison. Use only a disposable signed fixture."""

import argparse
from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[4]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests/fixtures/lldb_worker")]

from measure import HERE, beats, command, image_id, prepare, runtime, wait_for_beats  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.runtime_recovery import process_identity  # noqa: E402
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


def check_attachment(worker, root, python):
    executable = root / "heartbeat"
    command(
        "xcrun", "clang", "-arch", GAME_ARCHITECTURE, Path(__file__).with_name("OwnedHeartbeat.c"), "-o", executable
    )
    command("codesign", "-f", "-s", "-", "--timestamp=none", executable)
    command("codesign", "--verify", "--strict", executable)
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


def main():
    if not __debug__:
        raise SystemExit("Run this fixture without Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("build", type=Path)
    parser.add_argument("--native-build", type=Path, required=True)
    parser.add_argument("--attach", action="store_true")
    args = parser.parse_args()
    command("codesign", "--verify", "--deep", "--strict", args.app)
    python = args.app.resolve() / "Contents/Resources/Python/arm64"
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        worker = build_worker(root, args.build.resolve(), python, args.native_build.resolve())
        if args.attach:
            check_attachment(worker, root, python)
            return
        fixture = root / "signed 可执行文件"
        command("xcrun", "clang", "-arch", GAME_ARCHITECTURE, HERE / "heartbeat.c", "-o", fixture)
        command("codesign", "-f", "-s", "-", "--timestamp=none", fixture)
        command("codesign", "--verify", "--strict", fixture)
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
