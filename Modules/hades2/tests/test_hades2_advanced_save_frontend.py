MGT_PLATFORM = "macos"

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from macos_fixture_policy import launch_fixture, FixtureWorker
from hades2_save_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test
"""Actual Advanced controls through the temporary production Save backend."""
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

if sys.platform != "darwin":
    raise SystemExit("macOS-only Advanced Save frontend test")
ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path.insert(0, str(ROOT / "Backend"))
from games.hades2.save_document import Hades2SaveDocument


def state(path):
    return Hades2SaveDocument.load(path).lua_state["GameState"]["AdvancedFixture"]


with tempfile.TemporaryDirectory(prefix="mgt-advanced-save-journey-") as temporary:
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
                         FIXTURES / "SaveAdvancedPlayerJourney.swift"],
        output=binary,
        swiftc=swiftc,
        cwd=ROOT,
    )
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               PYTHONPATH=str(ROOT / "Backend"), MGT_SAVE_JOURNEY_FIXTURE=str(base))
    result = launch_fixture([str(binary), FixtureWorker(sys.executable), str(FIXTURES / "save_editor_player_journey.py")],
                            cwd=ROOT, env=env, text=True, capture_output=True, journey='native.hades2_advanced_save_frontend', budgets=JOURNEY_BUDGETS)
    if result.returncode:
        print(result.stdout)
        print(result.stderr)
        raise SystemExit(result.returncode)
    assert (base / "saves/Profile1.sav").read_bytes() == (base / "source-original.sav").read_bytes()
    first = state(base / "after-advanced-first.sav")
    assert first["Number"] == 8.25 and first["Boolean"] is False
    assert first["Text"] == "  exact  " and first["Empty"] == ""
    assert first["Binary"].encode("utf-8", errors="surrogateescape") == b"\x00\xfe"
    assert first["Nil"] == 3 and "Removed" not in first
    assert first["Members"][True] == "boolean changed"
    assert first["Members"][1] == "number changed"
    assert first["Members"]["1"] == "string changed"
    assert first["Members"]["\udcff"] == "binary changed"
    nan_bits = {"QuietNaN": "010000000000f8ff", "SignalingNaN": "020000000000f07f"}
    float_bits = {**nan_bits, "PositiveInfinity": "000000000000f07f", "NegativeInfinity": "000000000000f0ff"}
    for document in (first, state(base / "saves/Profile2.sav")):
        assert document["NumericZero"] == 0 and type(document["NumericZero"]) is float
        assert document["NumericOne"] == 1 and type(document["NumericOne"]) is float
        assert document["LargeScalar"] == 2**101
        precision = document["Precision"]
        assert precision["Sibling"] == "changed"
        assert precision["Large"] == 2**100 and precision["Huge"] == 2**1023
        assert precision[float(2**100)] == "large numeric key"
        assert struct.pack("<d", precision["Zero"]) == struct.pack("<d", -0.0)
        for key, bits in float_bits.items():
            assert struct.pack("<d", precision["FloatBits"][key]).hex() == bits
    installed = state(base / "saves/Profile2.sav")
    assert "Nil" in installed and installed["Nil"] is None
    assert installed["Members"]["Added"] is False
    assert "1" not in installed["Members"]
    assert installed["Members"][True] == "boolean changed" and installed["Members"][1] == "number changed"
    assert installed["Members"]["\udcff"] == "binary changed"
    requests = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
    commands = [request["command"] for request in requests]
    assert commands.count("save_editor_apply") == 2
    assert any(request["command"] == "save_editor_stage" and request["params"].get("value") == "" for request in requests)
    assert any(request["command"] == "save_editor_stage" and request["params"].get("operation") == "addMembership" for request in requests)
    assert any(request["command"] == "save_editor_stage" and request["params"].get("operation") == "removeMembership" for request in requests)
    assert all(command == "hello" or command.startswith("save_editor_") for command in commands)
    precision_stage = next(request for request in requests if request["command"] == "save_editor_stage"
                           and request["params"]["operation"] == "set"
                           and isinstance(request["params"].get("value"), dict)
                           and any(entry["key"].get("value") == "Sibling"
                                   for entry in request["params"]["value"].get("entries", [])))
    entries = precision_stage["params"]["value"]["entries"]
    values = {entry["key"]["value"]: entry["value"] for entry in entries}
    assert values["Sibling"]["value"] == "changed"
    assert values["Large"]["value"] == 2**100 and values["Huge"]["value"] == 2**1023
    assert 'encoding' in values["Large"] and values["Large"]["encoding"] is None
    assert values[float(2**100)]["value"] == "large numeric key"
    assert values["Zero"] == {"luaType": "number", "encoding": "ieee754", "value": "0000000000000080"}
    nested = {entry["key"]["value"]: entry["value"] for entry in values["FloatBits"]["entries"]}
    for key, bits in nan_bits.items():
        assert nested[key] == {"luaType": "number", "encoding": "ieee754", "value": bits}
    scalar_stages = [request["params"]["value"] for request in requests
                     if request["command"] == "save_editor_stage"
                     and request["params"]["entryId"].startswith('advanced:["GameState","AdvancedFixture","LargeScalar"]:')]
    assert scalar_stages == [2**101] and type(scalar_stages[0]) in (int, float)
    print(result.stdout.strip())
    print("advanced_save_native_bytes_and_reopen_ok")
