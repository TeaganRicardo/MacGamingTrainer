"""Opt-in direct Time Warp handoff. Run only against the owned heartbeat."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import uuid

from prewarm_worker import (
    GAME_ARCHITECTURE,
    ROOT,
    ProcessLifetime,
    assert_running,
    beats,
    build_client,
    build_consumer,
    build_heartbeat,
    build_worker,
    command,
    expect_missing_resident,
    heartbeat,
    image_id,
    sidecar,
    transport_for,
    wait_for_beats,
)


def release_debugger(worker, root, evidence):
    pid, identity = evidence["pid"], evidence["identity"]
    argv = [worker, GAME_ARCHITECTURE, evidence["game"], identity, image_id(evidence["helper"])]
    lifetime = ProcessLifetime(pid, identity)
    path = root / f"mgt-r-test-{pid}.sock"
    expect_missing_resident(root, [*argv, evidence["game"]], lifetime, path)
    channel = sidecar([*argv, evidence["speed"]], root)
    transport = transport_for(channel)
    try:
        transport._bootstrap_mailbox(lifetime, path)
        print("Released debugger:", transport.last_attach_profile, flush=True)
        assert transport._worker.call("transport.close")[0] is True
        assert channel._process.wait(timeout=5) == 0
    finally:
        transport._worker.close_without_request()


@contextmanager
def client(swift, root):
    with tempfile.TemporaryDirectory(dir=root) as directory:
        manifest = dict(version=1, inlineBytes=1048576, hostPID=os.getpid())
        (Path(directory) / "session.json").write_text(json.dumps(manifest))
        env = dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(root), MGT_JSONL_SESSION_V1=directory)
        with subprocess.Popen(
            swift, cwd=root, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
        ) as proc:

            def call(request, name, *, error=None, **params):
                proc.stdin.write(json.dumps(dict(id=request, command=name, params=params)) + "\n")
                proc.stdin.flush()
                assert select.select([proc.stdout], [], [], 10)[0], name
                response = json.loads(proc.stdout.readline())
                assert response["id"] == request, response
                if error:
                    assert not response["ok"] and response["error"]["code"] == error, response
                    return
                assert response["ok"], response
                return response["result"].get("speed")

            try:
                yield call, proc.pid
                proc.stdin.close()
                assert proc.wait(timeout=6) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()


def check_clock(root, expected):
    ticks = root / "ticks"
    wait_for_beats(ticks, len(beats(ticks)) + 12)
    samples = (root / "clock").read_bytes().split(b"\n")[:-1]
    (t0, c0), (t1, c1) = [map(int, samples[i].split()) for i in (-9, -1)]
    observed = (c1 - c0) / (t1 - t0)
    assert abs(observed - expected) < 0.05, observed
    print(f"clock {observed:.4f}x", flush=True)


def check_normal(swift, root, evidence):
    with client(swift, root) as (call, _):
        call("owner", "bind", **dict(evidence, identity="stale"), error="disconnected")
        call("endpoint", "bind", **dict(evidence, tag="absent"), error="disconnected")
        call("helper", "bind", **dict(evidence, speed=evidence["game"]))
        call("rejected", "set", value=2, error="time_warp_load_failed")
    assert not (root / "journal.json").exists()
    check_clock(root, 1)
    with client(swift, root) as (call, owner):
        call("bind", "bind", **evidence)
        assert call("initial", "read") == 1
        call("out-of-range", "set", value=11, error="invalid_request")
        assert call("boost", "set", value=2) == call("boost", "set", value=2) == 2
        assert call("observed", "read") == 2
        check_clock(root, 2)
        assert call("reset", "set", value=1) == call("readback", "read") == 1
        check_clock(root, 1)
        assert call("again", "set", value=2) == 2
        # WorkerMain releases this same lease on EOF.
    check_clock(root, 1)
    controls = (root / "controls").read_text().splitlines()
    assert len(controls) == 8 and controls[0].startswith("2 24 -1 "), controls
    sequence = [(1, 1), (2, 2), (1, 2), (3, 1), (1, 1), (2, 2), (3, 1)]
    assert controls[1:] == [f"{op} 24 0 {actual} {owner} 2" for op, actual in sequence], controls
    with client(swift, root) as (call, _):
        call("bind", "bind", **evidence)
        call("retire", "retire")
        call("stale", "set", value=2, error="disconnected")
    assert (root / "controls").read_text().splitlines() == controls
    with client(swift, root) as (call, owner):
        call("bind", "bind", **evidence)
        assert call("boost", "set", value=2) == 2
        call("release", "close")
        check_clock(root, 1)
    assert (root / "controls").read_text().splitlines() == controls + [
        f"2 24 0 2 {owner} 4",
        f"3 24 0 1 {owner} 4",
    ]
    assert not (root / "journal.json").exists()


def check_failure(swift, root, evidence, fault):
    (root / fault).touch()
    with client(swift, root) as (call, owner):
        call("bind", "bind", **evidence)
        call("uncertain", "set", value=2, error="outcome_unknown")
        call("uncertain", "set", value=2, error="outcome_unknown")
        call("blocked", "set", value=2, error="restart_required")
    (root / fault).unlink()
    with client(swift, root) as (call, _):
        call("reconnect", "bind", **evidence, error="restart_required")
    journal = json.loads((root / "journal.json").read_text())
    assert journal["pid"] == evidence["pid"] and journal["identity"] == evidence["identity"]
    assert len(journal["requests"]) == 1 and journal["requests"][0]["outcome"] == "unknown"
    assert (root / "controls").read_text().splitlines() == [f"2 24 0 2 {owner} 1"]
    check_clock(root, 2)


def check_speed(worker, scratch, resources):
    root = scratch / "Modules/hades2/native"
    root.mkdir(parents=True, mode=0o700)
    helper = Path("Backend/core/native/libMGTTimeWarp.dylib")
    (scratch / helper).parent.mkdir(parents=True)
    shutil.copy2(resources / helper, scratch / helper)
    command("codesign", "--verify", "--strict", scratch / helper)
    speed = image_id(scratch / helper)
    executable = build_heartbeat(root, "-DMGT_OWNED_MAILBOX=1", "-DMGT_OWNED_SPEED=1")
    game = image_id(executable)
    image = ",".join(map(str, uuid.UUID(speed).bytes))
    mailbox = build_consumer(
        root,
        game,
        "-DMGT_OWNED_SPEED=1",
        "-I",
        ROOT / "Modules/hades2/native",
        f"-DMGT_PROCESS_TIME_WARP_UUID_BYTES={image}",
    )
    swift = build_client(
        root,
        adapter=Path(__file__).with_name("OwnedSpeed.swift"),
        sources=("Hades2Mailbox.swift", "Hades2SpeedControl.swift", "Hades2ResidentObservation.swift"),
    )
    print("Signed speed helper", speed, flush=True)
    for scenario in ("normal", "wrong-readback", "late-reply", "replacement"):
        (root / "controls").unlink(missing_ok=True)
        with heartbeat(root) as (child, identity):
            evidence = dict(
                pid=child.pid,
                identity=identity,
                executable=str(executable),
                tag="test",
                game=game,
                helper=str(mailbox),
                speed=speed,
            )
            release_debugger(worker, root, evidence)
            assert_running(root, child, identity)
            if scenario == "normal":
                check_normal(swift, root, evidence)
            elif scenario == "replacement":
                with client(swift, root) as (call, _):
                    call("bind", "bind", **evidence)
                    assert call("fresh", "read") == 1
                assert not (root / "journal.json").exists()
            else:
                check_failure(swift, root, evidence, scenario)
            assert_running(root, child, identity)
            print("PASS", scenario, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run this fixture without Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("build", type=Path)
    parser.add_argument("--native-build", type=Path, required=True)
    args = parser.parse_args()
    command("codesign", "--verify", "--deep", "--strict", args.app)
    resources = args.app.resolve() / "Contents/Resources"
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="mgt-speed-") as temporary:
        root = Path(temporary).resolve()
        worker = build_worker(root, args.build.resolve(), resources / "Python/arm64", args.native_build.resolve())
        check_speed(worker, root, resources)
