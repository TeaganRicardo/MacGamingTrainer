"""Real selected-Worker lifecycle wire contract over disposable fixture logs."""
from __future__ import annotations

import json
from dataclasses import dataclass
import os
from pathlib import Path
import select
import subprocess
import tempfile
import time
import uuid

from macos_fixture_policy import read_fixture_line


@dataclass(frozen=True)
class LifecycleScenario:
    directory: str
    log_name: str
    partial_line: str
    remaining_lines: str
    signals: tuple[str, ...]
    unfinished_scene: tuple[str, ...]
    ready_lines: str
    ready_signals: tuple[str, ...]
    stale_scene: tuple[str, ...]
    reset_line: str
    prefix_before_activation: str = ""
    suffix_after_activation: str = ""
    shutdown_lines: str = ""
    shutdown_completion: str = ""


def check_worker_lifecycle(worker: Path, manifest: Path, game: str, root: Path, scenario: LifecycleScenario) -> None:
    """Neither a real game process nor its log/preferences is accessed."""
    module_version = json.loads(manifest.read_bytes())["protocolVersion"]
    with tempfile.TemporaryDirectory(prefix="lifecycle-", dir=root) as temporary:
        home = Path(temporary) / "home"
        support = home / scenario.directory
        support.mkdir(parents=True)
        log = support / scenario.log_name
        log.write_bytes(b"old private fixture text\n")
        ipc = Path(temporary) / "ipc"
        ipc.mkdir(mode=0o700)
        (ipc / "session.json").write_text(json.dumps({"version": 1, "inlineBytes": 65536, "hostPID": os.getpid()}))
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_JSONL_SESSION_V1=str(ipc))
        event_fields = {"type", "gameID", "protocolVersion", "moduleProtocolVersion", "subscription", "sequence", "signal"}

        def target(running: bool, pid: int | None = None) -> str:
            ticket = str(uuid.uuid4()).upper()
            staging = ipc / ".target-fixture"
            staging.write_text(json.dumps({"subscription": ticket, "running": running,
                                           "pid": (pid if pid is not None else os.getpid()) if running else None}))
            staging.chmod(0o600)
            staging.replace(ipc / "lifecycle-v1.json")
            return ticket

        def append(text: str) -> None:
            with log.open("ab", buffering=0) as stream:
                stream.write(text.encode())

        def read(stream, description: str):
            return json.loads(read_fixture_line(stream, deadline=time.monotonic() + 5, description=description))

        def event(stream, ticket, seq, signal):
            row = read(stream, f"lifecycle {signal}")
            assert set(row) == event_fields and row == dict(type="lifecycle", gameID=game, protocolVersion=6,
                moduleProtocolVersion=module_version, subscription=ticket, sequence=seq, signal=signal), row

        def quiet(stream):
            assert not select.select([stream], [], [], 0.14)[0], "unexpected lifecycle replay or raw log disclosure"

        def greet(proc):
            proc.stdin.write(b'{"id":"hello","command":"hello","params":{}}\n')
            proc.stdin.flush()
            row = read(proc.stdout, "hello")
            assert row["id"] == "hello" and row["ok"] and row["result"]["lifecycleEventsVersion"] == 1, row

        idle = target(False)
        with subprocess.Popen([worker, manifest, "--game", game], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=env, bufsize=0) as proc:
            try:
                greet(proc)
                event(proc.stdout, idle, 1, "observationAvailable")
                quiet(proc.stdout)
                if scenario.prefix_before_activation:
                    # A stateful parser must not skip a reset that preceded
                    # the target subscription in the same proven lifetime.
                    append(scenario.prefix_before_activation)
                active = target(True)
                event(proc.stdout, active, 1, "observationAvailable")
                quiet(proc.stdout)
                sequence = 2
                if scenario.suffix_after_activation:
                    append(scenario.suffix_after_activation)
                    event(proc.stdout, active, sequence, "runtimeReady")
                    sequence += 1
                append("unrelated private line\n" + scenario.partial_line)
                quiet(proc.stdout) # Incomplete lines are not events.
                append(scenario.remaining_lines)
                for seq, signal in enumerate(scenario.signals, sequence):
                    event(proc.stdout, active, seq, signal)
                quiet(proc.stdout)
                # Change target ownership with *no request*. This exercises
                # the independent private-file notification rather than the
                # serial Worker request loop waiting for another command.
                replacement = target(True)
                event(proc.stdout, replacement, 1, "observationAvailable")
                quiet(proc.stdout)
                append(scenario.reset_line)
                event(proc.stdout, replacement, 2, "runtimeReset")
                stopped = target(False)
                event(proc.stdout, stopped, 1, "observationAvailable")
                append("unrelated teardown text\n")
                quiet(proc.stdout)
            finally:
                proc.stdin.close()
                proc.wait(timeout=5)
            assert proc.returncode == 0, proc.stderr.read().decode(errors="replace")
        # Restart with a *new* token and a historical incomplete reset. No
        # prior subscription, sequence or usable readiness is replayed.
        restarted = target(True)
        with subprocess.Popen([worker, manifest, "--game", game], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=env, bufsize=0) as proc:
            try:
                greet(proc)
                event(proc.stdout, restarted, 1, "observationAvailable")
                for seq, signal in enumerate(scenario.unfinished_scene, 2):
                    event(proc.stdout, restarted, seq, signal)
                quiet(proc.stdout)
            finally:
                proc.stdin.close()
                proc.wait(timeout=5)
            assert proc.returncode == 0, proc.stderr.read().decode(errors="replace")
        # A complete ready observation in a log created during this exact
        # fixture process lifetime may seed the late Worker; old resets are
        # not replayed. This preserves launch readiness even if boot beat IPC.
        append(scenario.ready_lines)
        ready = target(True)
        with subprocess.Popen([worker, manifest, "--game", game], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=env, bufsize=0) as proc:
            try:
                greet(proc)
                event(proc.stdout, ready, 1, "observationAvailable")
                for seq, signal in enumerate(scenario.ready_signals, 2):
                    event(proc.stdout, ready, seq, signal)
                quiet(proc.stdout)
            finally:
                proc.stdin.close()
                proc.wait(timeout=5)
            assert proc.returncode == 0, proc.stderr.read().decode(errors="replace")
        # A different fixture process's start is newer than these same log
        # bytes. The historical menu/ready line is not a receipt for it.
        with subprocess.Popen([worker, manifest, "--game", game], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=env, bufsize=0) as proc:
            try:
                newer = target(True, proc.pid)
                greet(proc)
                event(proc.stdout, newer, 1, "observationAvailable")
                for seq, signal in enumerate(scenario.stale_scene, 2):
                    event(proc.stdout, newer, seq, signal) # Conservative scene, not readiness.
                quiet(proc.stdout)
            finally:
                proc.stdin.close()
                proc.wait(timeout=5)
            assert proc.returncode == 0, proc.stderr.read().decode(errors="replace")
        if scenario.shutdown_lines:
            append(scenario.shutdown_lines)
            retired = target(True)
            with subprocess.Popen([worker, manifest, "--game", game], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env, bufsize=0) as proc:
                try:
                    greet(proc)
                    event(proc.stdout, retired, 1, "observationAvailable")
                    quiet(proc.stdout) # Teardown completion cannot grant readiness.
                    append(scenario.shutdown_completion)
                    quiet(proc.stdout)
                finally:
                    proc.stdin.close()
                    proc.wait(timeout=5)
                assert proc.returncode == 0, proc.stderr.read().decode(errors="replace")
        print(f"{game}_worker_lifecycle_wire_ok")
