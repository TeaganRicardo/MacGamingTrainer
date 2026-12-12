"""Opt-in Hades II sidecar comparison. Parse a signed local fixture, never a process."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests/fixtures/lldb_worker")]

from measure import HERE, command, image_id, prepare, runtime  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.sidecar import DEFAULT_MAX_LINE_BYTES, JsonLineSidecarClient  # noqa: E402
from games.hades2.config import GAME_ARCHITECTURE, LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS  # noqa: E402
from games.hades2.transport_client import _LLDBWorkerClient, _worker_released_target  # noqa: E402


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
        extra_flags=("-DNDEBUG", "-isystem", llvm / "include", root / "stage/lib" / library),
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


def main():
    if not __debug__:
        raise SystemExit("Run this fixture without Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("build", type=Path)
    parser.add_argument("--native-build", type=Path, required=True)
    args = parser.parse_args()
    command("codesign", "--verify", "--deep", "--strict", args.app)
    python = args.app.resolve() / "Contents/Resources/Python/arm64"
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        worker = build_worker(root, args.build.resolve(), python, args.native_build.resolve())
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
        run_session(
            sidecar(
                [python / "bin/python3", "-B", "-u", "-m", "games.hades2.lldb_worker"],
                root,
                PYTHONNOUSERSITE="1",
                PYTHONPATH=os.pathsep.join(map(str, (python / runtime.APP_DIR / runtime.PYTHON_ABI, ROOT / "Backend"))),
            ),
            fixture,
            native=False,
        )
        print("PASS: native prewarm, missing file, UUID mismatch, idle worker loss, Python rollback")


if __name__ == "__main__":
    main()
