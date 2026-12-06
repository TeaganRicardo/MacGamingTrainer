MGT_PLATFORM = "macos"

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from macos_fixture_policy import launch_fixture, FixtureWorker
from hades2_save_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test
"""Actual container controls through the temporary production Save backend."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

if sys.platform != "darwin":
    raise SystemExit("macOS-only container Save frontend test")
ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path.insert(0, str(ROOT / "Backend"))
from games.hades2.save_document import Hades2SaveDocument


def state(path):
    return Hades2SaveDocument.load(path).lua_state["GameState"]["AdvancedFixture"]


with tempfile.TemporaryDirectory(prefix="mgt-container-save-journey-") as temporary:
    base = Path(temporary)
    (base / ".fixture-owned").touch()
    home = base / "home"
    home.mkdir()
    swiftc = shutil.which("swiftc")
    if not swiftc:
        raise SystemExit("swiftc required")
    binary = base / "advanced-save-journey"
    compile_swift_test(
        games=("hades2",),
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                         ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                         FIXTURES / "SaveContainerPlayerJourney.swift"],
        output=binary,
        swiftc=swiftc,
        cwd=ROOT,
    )
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               PYTHONPATH=str(ROOT / "Backend"), MGT_SAVE_JOURNEY_FIXTURE=str(base), MGT_SAVE_CONTAINER_FIXTURE="1")
    result = launch_fixture([str(binary), FixtureWorker(sys.executable), str(FIXTURES / "save_editor_player_journey.py")],
                            cwd=ROOT, env=env, text=True, capture_output=True, journey='native.hades2_save_container_frontend', budgets=JOURNEY_BUDGETS)
    if result.returncode:
        print(result.stdout)
        print(result.stderr)
        print((base / "commands.jsonl").read_text())
        raise SystemExit(result.returncode)
    assert (base / "saves/Profile1.sav").read_bytes() == (base / "source-original.sav").read_bytes()
    installed = Hades2SaveDocument.load(base / "saves/Profile2.sav")
    assert installed.header.timestamp == 18446744073709551614
    assert installed.header.completed_runs == 4294967295
    assert installed.lua_values[1] == -5.25
    assert installed.lua_values[2]["Child"] == "container table"
    assert installed.lua_values[3] == -float("inf")
    assert installed.lua_state["NewRoot"] == "created"
    assert installed.lua_values[4][float("inf")]["Nested"] == "infinite edited"
    assert installed.lua_values[4]["UniqueSibling"] == "sibling edited"
    requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
    assert any(request["command"] == "save_editor_query" and request["params"].get("path") == [{"saveContainer": "header"}] for request in requests)
    assert any(request["command"] == "save_editor_query" and request["params"].get("path") == [{"saveContainer": "payload"}] for request in requests)
    assert sum(request["command"] == "save_editor_apply" for request in requests) == 1
    assert all(request["command"] == "hello" or request["command"].startswith("save_editor_") for request in requests)
    print(result.stdout.strip())
    print("container_save_native_bytes_and_reopen_ok")
