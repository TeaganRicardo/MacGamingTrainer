"""Use the native watchdog on macOS and a bounded direct process on Linux."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from macos_fixture_policy import launch_fixture

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

LINUX_FLAGS = ["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []


def launch_worker_fixture(argv, *, journey, budgets, wrapper_step=None, phase_file=None, **kwargs):
    if sys.platform == "darwin":
        return launch_fixture(argv, journey=journey, budgets=budgets, wrapper_step=wrapper_step,
                              phase_file=phase_file, **kwargs)
    return subprocess.run(argv, timeout=90, **kwargs)


def worker_exchange(worker: Path, manifest: Path, home: Path, requests: list[dict], *, expected=0) -> list[dict]:
    """Run one actual worker instance, with an independent private session on every restart."""
    # Launching a prebuilt worker does not need the Python framing implementation.
    from core.framing import JsonLineFileSession, SESSION_ENVIRONMENT

    home.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="mgt-ipc-") as temporary:
        session = Path(temporary)
        (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
        env[SESSION_ENVIRONMENT] = str(session)
        channel = JsonLineFileSession(session)
        try:
            with tempfile.TemporaryFile() as stdin:
                for request in requests:
                    line = channel.encode(json.dumps(request), request["id"])
                    stdin.write(line.encode() + b"\n")
                stdin.seek(0)
                result = launch_worker_fixture(
                    [str(worker), str(manifest), "--game", json.loads(manifest.read_text())["id"]],
                    env=env, stdin=stdin, capture_output=True,
                    journey="native.swift_worker_exchange", budgets={"native.swift_worker_exchange": 15.0},
                )
            assert result.returncode == expected, (result.returncode, result.stderr)
            replies = [channel.decode(line) for line in result.stdout.splitlines()]
            assert not list(session.glob("payload-*.json"))
            return replies
        finally:
            channel.close()
