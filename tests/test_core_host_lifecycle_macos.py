# mgt-test: macos
"""Exercise Core Host context lifecycle, target monitor, management groups, and shortcut settings on macOS."""


from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import launch_fixture, FixtureWorker
from swift_build import build_probe
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

if sys.platform != "darwin":
    print("core_host_lifecycle_macos_only")
    raise SystemExit(0)

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
CLANG = shutil.which("clang")
PYTHON = shutil.which("python3")
assert SWIFTC and CLANG and PYTHON, "swiftc, clang and python3 are required"

TARGET_C = r'''
#include <unistd.h>
int main(void) {
    for (int i = 0; i < 30; ++i) {
        sleep(1);
    }
    return 0;
}
'''

WORKER_PY = r'''
import argparse, json, os, sys, time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--game", required=True)
args = parser.parse_args()
if Path(__file__).with_suffix(".crash").exists():
    with Path(__file__).with_suffix(".starts").open("a", encoding="utf-8") as output:
        output.write(json.dumps({"script": str(Path(__file__).resolve()), "pid": os.getpid()}) + "\n")
    sys.exit(7)
for raw in sys.stdin:
    request = json.loads(raw)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": 1, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    if request["command"] == "wait":
        release = Path(request["params"]["release"])
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
    if request["command"] == "unknown-reply":
        print(json.dumps({"type": "result", "id": request["id"], "ok": False,
            "protocolVersion": 6, "moduleProtocolVersion": 1, "gameID": args.game,
            "error": {"code": "outcome_unknown", "presentation": "host.backend.error.outcomeUnknown"}}), flush=True)
        continue
    reply = {"type": "result", "id": request["id"], "ok": True,
             "protocolVersion": 6, "moduleProtocolVersion": 1, "gameID": args.game, "result": {}}
    if request["command"] == "core.runtime.recover_outcome":
        reply["targetScope"] = {"kind": "independent"}
        reply["result"] = {"requestId": request["params"]["requestId"], "settled": True}
    print(json.dumps(reply), flush=True)
'''

HARNESS = (ROOT / "tests/core_journeys/CoreHostLifecycleHarness.swift").read_text(encoding="utf-8")

with tempfile.TemporaryDirectory(prefix="mgt-core-host-lifecycle-") as td:
    temp = Path(td)
    for language in ("zh-CN", "en"):
        (temp / f"{language}.lproj").mkdir()
        shutil.copy2(
            ROOT / f"Resources/Localization/{language}.lproj/Host.strings",
            temp / f"{language}.lproj/Host.strings",
        )

    target_c = temp / "target.c"
    target_c.write_text(TARGET_C, encoding="utf-8")
    target_bin = temp / "HostFixture" / "mgt_host_tgt"
    target_bin.parent.mkdir(parents=True)
    subprocess.run([CLANG, str(target_c), "-o", str(target_bin)], check=True)

    worker_py = temp / "worker.py"
    worker_py.write_text(WORKER_PY, encoding="utf-8")

    harness_swift = temp / "CoreHostLifecycleHarness.swift"
    harness_swift.write_text(HARNESS, encoding="utf-8")
    executable = temp / "core-host-lifecycle"
    build_probe("core_host_lifecycle_macos",
        core=True, harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            ROOT / "tests/core_journeys/WorkbenchSearchJourney.swift",
            ROOT / "tests/core_journeys/HostPageJourney.swift",
            ROOT / "tests/core_journeys/MeasuredLayoutJourney.swift",
            ROOT / "tests/core_journeys/ChangeableGameSetJourney.swift",
            ROOT / "tests/core_journeys/SectionScrollJourney.swift",
            harness_swift,
        ],
        output=executable,
        swiftc=SWIFTC,
        cwd=ROOT,
    )

    crash_worker = temp / "run-startup-crash" / "worker.py"
    crash_worker.parent.mkdir()
    shutil.copy2(worker_py, crash_worker)

    failures: list[str] = []
    for name, argv, journey, marker, expected_phase in (
        (
            "lifecycle",
            [str(executable), "lifecycle", str(target_bin), FixtureWorker(PYTHON), str(worker_py)],
            "native.core_host_lifecycle",
            "core_host_lifecycle_macos_ok",
            "complete",
        ),
        (
            "startup-crash",
            [str(executable), "startup-crash", str(target_bin), FixtureWorker(PYTHON), str(crash_worker)],
            "native.core_host_lifecycle",
            "core_host_startup_crash_macos_ok",
            "startup-crash.complete",
        ),
        (
            "text-field",
            [str(executable), "text-field"],
            "native.trainer_text_field_lifecycle",
            "trainer_text_field_lifecycle_ok",
            "text-field.complete",
        ),
        (
            "game-set",
            [str(executable), "game-set", FixtureWorker(PYTHON), str(worker_py)],
            "native.changeable_game_set",
            "changeable_game_set_ok",
            "game-set.complete",
        ),
    ):
        case_dir = temp / f"run-{name}"
        home = case_dir / "home"
        home.mkdir(parents=True)
        phase_file = case_dir / "phase.txt"
        try:
            result = launch_fixture(
                argv,
                cwd=ROOT,
                env=dict(
                    os.environ,
                    HOME=str(home),
                    CFFIXED_USER_HOME=str(home),
                    MGT_FIXTURE_PHASE_FILE=str(phase_file),
                ),
                capture_output=True,
                text=True,
                journey=journey,
                budgets=JOURNEY_BUDGETS,
                phase_file=phase_file,
            )
            if result.returncode != 0:
                if result.stdout:
                    print(result.stdout)
                if result.stderr:
                    print(result.stderr, file=sys.stderr)
                raise RuntimeError(f"{journey} exited with status {result.returncode}")
            assert marker in result.stdout, result.stdout
            recorded = phase_file.read_text(encoding="utf-8").strip() if phase_file.is_file() else ""
            assert expected_phase in recorded, f"{journey}: missing phase {expected_phase!r} in {recorded!r}"
            print(result.stdout.strip())
        except (Exception, SystemExit) as exc:
            print(f"FAILED {journey}: {exc}", file=sys.stderr, flush=True)
            failures.append(f"{journey}: {exc}")

    if failures:
        raise SystemExit(
            f"{len(failures)} core host lifecycle journey(s) failed: " + "; ".join(failures)
        )
