"""The Dead Cells backend keeps desired settings and profiles; it never reports a game value.

Each case drives the real JSONL server for the module from this checkout, with
a temporary home, the way the Host does.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
from core.adapter import AdapterError, GameAdapterContext  # noqa: E402
from games.deadcells.adapter import DESIRED_DEFAULTS as DEFAULTS, DeadCellsAdapter  # noqa: E402


def run(home: Path, *requests: tuple[str, dict]) -> list[dict]:
    lines = "".join(
        json.dumps({"id": str(index), "command": command, "params": params}) + "\n"
        for index, (command, params) in enumerate(requests, 1)
    )
    completed = subprocess.run(
        [sys.executable, "-B", "-u", str(ROOT / "Backend/core/server.py"), "--game", "deadcells"],
        input=lines,
        text=True,
        capture_output=True,
        env={**os.environ, "HOME": str(home), "TMPDIR": str(home)},
        timeout=60,
        check=True,
    )
    replies = [json.loads(line) for line in completed.stdout.splitlines()]
    assert [reply["id"] for reply in replies] == [str(index) for index in range(1, len(requests) + 1)], (
        completed.stdout,
        completed.stderr,
    )
    return replies


def error_key(reply: dict) -> str:
    assert reply["ok"] is False, reply
    return reply["error"]["presentation"]


with tempfile.TemporaryDirectory(prefix="mgt-deadcells-backend-") as td:
    home = Path(td)

    descriptions, bad_descriptions = run(home, ("item_description_catalog", {}),
                                         ("item_description_catalog", {"unexpected": True}))
    assert descriptions["result"] == {"itemDescriptions": {}}
    assert descriptions["targetScope"] == {"kind": "independent"}
    assert error_key(bad_descriptions) == "deadcells.error.invalidCommand"

    # Nothing is observed: status reports no connection and only the desired settings.
    status, health_on, speed, after = run(
        home,
        ("status", {}),
        ("set_desired", {"feature": "infiniteHealth", "value": True}),
        ("set_desired", {"feature": "gameSpeed", "value": 2.5}),
        ("status", {}),
    )
    assert status["targetScope"] == after["targetScope"] == {"kind": "observation"}
    assert status["result"] == {"connected": False, "desired": DEFAULTS}, status
    assert health_on["result"]["desired"]["infiniteHealth"] is True
    assert speed["result"]["desired"] == {**DEFAULTS, "infiniteHealth": True, "gameSpeed": 2.5}
    assert after["result"] == {"connected": False, "desired": {**DEFAULTS, "infiniteHealth": True, "gameSpeed": 2.5}}

    # Only the acknowledged snapshot crosses worker lifetimes. Invalid
    # replacements (including a one-shot field) must leave it intact.
    snapshot = after["result"]["desired"]
    restored, partial, action, invalid, again = run(
        home,
        ("restore_desired", snapshot),
        ("restore_desired", {"infiniteHealth": False}),
        ("restore_desired", {**DEFAULTS, "money": 250}),
        ("restore_desired", {**DEFAULTS, "cellsMultiplier": True}),
        ("status", {}),
    )
    assert restored["result"] == again["result"] == after["result"]
    assert all(not reply["ok"] for reply in (partial, action, invalid))

    # Invalid desired values are refused and leave the stored settings alone.
    *refused, unchanged = run(
        home,
        ("set_desired", {"feature": "gameSpeed", "value": 10.5}),
        ("set_desired", {"feature": "gameSpeed", "value": -0.1}),
        ("set_desired", {"feature": "gameSpeed", "value": True}),
        ("set_desired", {"feature": "gameSpeed", "value": "2"}),
        ("set_desired", {"feature": "infiniteHealth", "value": 1}),
        ("set_desired", {"feature": "invincibility", "value": True}),
        ("status", {}),
    )
    assert [error_key(reply) for reply in refused] == [
        "deadcells.error.gameSpeedRange",
        "deadcells.error.gameSpeedRange",
        "deadcells.error.invalidValue",
        "deadcells.error.invalidValue",
        "deadcells.error.invalidValue",
        "deadcells.error.invalidValue",
    ]
    assert unchanged["result"]["desired"] == DEFAULTS
    # Each run starts a new backend, so the stored settings start from defaults.
    edges = run(
        home,
        ("set_desired", {"feature": "gameSpeed", "value": 0.25}),
        ("set_desired", {"feature": "gameSpeed", "value": 3}),
    )
    assert [reply["result"]["desired"]["gameSpeed"] for reply in edges] == [0.25, 3.0]

    # The module offers no connection, so connect is not a command.
    (connect,) = run(home, ("connect", {}))
    assert error_key(connect) == "deadcells.error.invalidCommand"

    # A profile stores the desired settings; Disable All resets them.
    saved, cleared, loaded = run(
        home,
        ("set_desired", {"feature": "infiniteHealth", "value": True}),
        ("set_desired", {"feature": "gameSpeed", "value": 3.0}),
        ("set_desired", {"feature": "infiniteGold", "value": True}),
        ("save_profile", {"name": "Speedrun"}),
        ("disable_all", {}),
        ("load_profile", {"name": "Speedrun"}),
    )[3:]
    assert [row["name"] for row in saved["result"]["profiles"]] == ["Speedrun"]
    # A committed worker edit contains no connection or live observation.
    for receipt in (health_on, speed, cleared, loaded):
        assert receipt["targetScope"] == {"kind": "independent"}
        assert set(receipt["result"]) <= {"desired", "shortcuts", "profiles"}
    assert cleared["result"]["desired"] == DEFAULTS
    assert loaded["result"]["desired"] == {**DEFAULTS, "infiniteHealth": True, "gameSpeed": 3.0, "infiniteGold": True}
    (missing,) = run(home, ("load_profile", {"name": "Nope"}))
    assert error_key(missing) == "deadcells.error.profileNotFound"
    # A profile can decode successfully but fail while loading its metadata.
    # Its unconfirmed settings must not surface on a later status or launch.
    adapter = DeadCellsAdapter(GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=home))
    failure = AdapterError("profile_read_failed", "deadcells.error.profileReadFailed")
    with patch.object(adapter.profiles, "list", side_effect=failure):
        try:
            adapter.dispatch("load_profile", {"name": "Speedrun"}, None)
        except AdapterError as error:
            assert error is failure
        else:
            raise AssertionError("failed profile read was reported as successful")
    assert adapter.dispatch("status", {}, None)["desired"] == DEFAULTS and not adapter.preferences_pending

    deleted, listed = run(home, ("delete_profile", {"name": "Speedrun"}), ("list_profiles", {}))
    assert deleted["result"]["profiles"] == [] and listed["result"]["profiles"] == []

    # Diagnostics pass the session and profile store and warn that the game is unreachable.
    (diagnostics,) = run(home, ("diagnostics", {}))
    checks = {check["id"]: check for check in diagnostics["result"]["diagnostics"]["checks"]}
    assert list(checks) == ["backend_session", "game_connection", "profile_store"], checks
    assert checks["backend_session"]["ok"] and checks["profile_store"]["ok"]
    assert checks["game_connection"]["status"] == "warning"
    assert checks["game_connection"]["detail"] == "deadcells.status.connectionUnavailable"

print("deadcells_backend_ok")
