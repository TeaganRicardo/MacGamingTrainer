"""Use the native watchdog on macOS and a bounded direct process on Linux."""

import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

from macos_fixture_policy import launch_fixture

ROOT = Path(__file__).resolve().parents[1]
LINUX_FLAGS = ["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []
# These standalone probes compile every source afresh. Use one frontend for
# the entire module and keep its code generation bounded on shared runners.
WORKER_PROBE_COMPILER = (
    "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library",
    "-whole-module-optimization", "-num-threads", "2", *LINUX_FLAGS,
)
INLINE_BYTES = 4096


def launch_worker_fixture(argv, *, journey, budgets, wrapper_step=None, phase_file=None, **kwargs):
    if sys.platform == "darwin":
        return launch_fixture(argv, journey=journey, budgets=budgets, wrapper_step=wrapper_step,
                              phase_file=phase_file, **kwargs)
    return subprocess.run(argv, timeout=90, **kwargs)


def _encode_request(session, request):
    data = json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
    if len(data) + 1 <= INLINE_BYTES:
        return data
    name = f"payload-{uuid.uuid4().hex}.json"
    # Requests are all prepared before starting the worker, not published live.
    with os.fdopen(os.open(session / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as payload:
        payload.write(data)
    return json.dumps(dict(type="mgt.file", id=request["id"], file=name, bytes=len(data))).encode()


def _decode_reply(session, line):
    def reject_constant(token):
        raise ValueError(f"Non-finite fixture reply: {token}")

    assert len(line) <= INLINE_BYTES, line[:120]
    frame = json.loads(line, parse_constant=reject_constant)
    if frame.get("type") != "mgt.file":
        return frame
    assert set(frame) == {"id", "type", "file", "bytes"}, frame
    assert re.fullmatch(r"payload-[a-f0-9]{32}\.json", frame["file"]), frame
    path = session / frame["file"]
    assert not path.is_symlink() and path.is_file(), path
    data = path.read_bytes()
    assert type(frame["bytes"]) is int and len(data) == frame["bytes"] >= INLINE_BYTES, frame
    reply = json.loads(data, parse_constant=reject_constant)
    assert reply["id"] == frame["id"], frame
    path.unlink()
    return reply


def unsupported_game(worker: Path, manifest: Path, home: Path, installed: str, *, command="status",
                     version="9.9.9", steam_build="99999999") -> dict:
    """Ask a real Worker about a closed game of another build. Return its page."""
    spec = json.loads(manifest.read_text())
    target, app_id = spec["targetApplication"], spec["steamAppId"]
    steam = home / "Library/Application Support/Steam/steamapps"
    executable = steam / "common" / installed
    executable.parent.mkdir(parents=True)
    shutil.copy2(worker, executable)  # A readable image with a UUID of its own.
    (executable.parents[1] / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleExecutable": executable.name, "CFBundleIdentifier": target.get("bundleIdentifier", "fixture"),
        "CFBundleShortVersionString": version, "CFBundleVersion": version}))
    (steam / f"appmanifest_{app_id}.acf").write_text(
        f'"AppState" {{ "appid" "{app_id}" "installdir" "{Path(installed).parts[0]}" "buildid" "{steam_build}" }}')
    reply, = worker_exchange(worker, manifest, home, [dict(id="other-build", command=command)])
    assert reply["ok"], reply
    page = reply["result"]["workbench"]
    found = [row["text"]["arguments"] for row in page["currentIssues"] if row["id"] == "unsupportedGame"]
    named = [] if "contentBuildInfo" in spec["supportedBuild"] else [version]
    assert found == [[" · ".join([*named, "Steam " + steam_build])]], page["currentIssues"]
    return page


def worker_exchange(worker: Path, manifest: Path, home: Path, requests: list[dict], *, expected=0) -> list[dict]:
    """Exchange well-formed fixture traffic with one prebuilt Swift worker."""
    home.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="mgt-ipc-") as temporary:
        session = Path(temporary)
        config = dict(version=1, inlineBytes=INLINE_BYTES, hostPID=os.getpid())
        (session / "session.json").write_text(json.dumps(config))
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_JSONL_SESSION_V1=str(session))
        with tempfile.TemporaryFile() as stdin:
            for request in requests:
                stdin.write(_encode_request(session, request) + b"\n")
            stdin.seek(0)
            result = launch_worker_fixture(
                [str(worker), str(manifest), "--game", json.loads(manifest.read_text())["id"]],
                env=env, stdin=stdin, capture_output=True,
                journey="native.swift_worker_exchange", budgets={"native.swift_worker_exchange": 15.0},
            )
        assert result.returncode == expected, (result.returncode, result.stderr)
        replies = [_decode_reply(session, line) for line in result.stdout.splitlines(keepends=True)]
        assert not list(session.glob("payload-*.json"))
        return replies
