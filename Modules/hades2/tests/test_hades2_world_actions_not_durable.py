"""World one-shot actions never become durable preferences or profiles."""

import json
from pathlib import Path
import sys
import tempfile
import traceback

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2.command_contract import Hades2CommandContract, command_metadata
from games.hades2.preferences import (
    DESIRED_STATE_SCHEMA_VERSION,
    Hades2PreferenceStore,
    normalize_persisted_desired,
)
from games.hades2.profile_service import Hades2ProfileService


RETIRED_FIELDS = {
    "nextRoomReward": "WeaponUpgrade",
    "nextRoomRewardToken": "reward-token",
    "nextOccurrenceTarget": "npc:Nemesis",
    "nextOccurrenceToken": "occurrence-token",
}


def check_persisted_world_intent():
    for version in (3, 4, 8, 9, 11, 12, 13, DESIRED_STATE_SCHEMA_VERSION):
        normalized = normalize_persisted_desired(
            dict(RETIRED_FIELDS, schemaVersion=version), version,
        )
        assert RETIRED_FIELDS.keys().isdisjoint(normalized), (version, normalized)
    assert RETIRED_FIELDS.keys().isdisjoint(Hades2PreferenceStore.defaults())

    with tempfile.TemporaryDirectory(prefix="mgt-retired-next-room-") as temporary:
        data_dir = Path(temporary)
        store = Hades2PreferenceStore(data_dir / "desired-state.json")
        store.save(dict(
            Hades2PreferenceStore.defaults(),
            nextRoomReward="WeaponUpgrade",
            nextRoomRewardToken="must-drop",
        ))
        persisted = json.loads((data_dir / "desired-state.json").read_text(encoding="utf-8"))
        assert persisted["schemaVersion"] == DESIRED_STATE_SCHEMA_VERSION
        assert "nextRoomReward" not in persisted
        assert "nextRoomRewardToken" not in persisted

        profiles = Hades2ProfileService(data_dir / "profiles")
        profiles.save(
            "current",
            dict(
                Hades2PreferenceStore.defaults(),
                nextRoomReward="MaxHealthDrop",
                nextRoomRewardToken="must-drop-profile",
            ),
        )
        desired = profiles.load("current")["desired"]
        assert "nextRoomReward" not in desired
        assert "nextRoomRewardToken" not in desired

        legacy_profile = profiles.path("legacy")
        legacy_profile.write_text(json.dumps({
            "schemaVersion": 6,
            "desiredSchemaVersion": 11,
            "name": "legacy",
            "updatedAt": "2026-11-09T00:00:00Z",
            "desired": dict(
                Hades2PreferenceStore.defaults(),
                nextRoomReward="WeaponUpgrade",
                nextRoomRewardToken="old",
            ),
        }), encoding="utf-8")
        legacy = profiles.load("legacy")["desired"]
        assert "nextRoomReward" not in legacy
        assert "nextRoomRewardToken" not in legacy


def check_live_world_routing():
    class RuntimeProbe:
        def alive(self):
            return True

    class AdapterProbe:
        def __init__(self):
            self.runtime = RuntimeProbe()
            self.calls = []

        def execute(self, command, params):
            self.calls.append((command, dict(params)))
            return {"worldActions": {"exits": []}}

    probe = AdapterProbe()
    contract = Hades2CommandContract(probe)

    contract.dispatch(
        "apply_world_exit",
        {"doorToken": "exit:1:2:3:4:5", "room": "combat", "reward": "WeaponUpgrade"},
        "world-exit-apply",
    )
    contract.dispatch(
        "cancel_world_exit",
        {"doorToken": "exit:1:2:3:4:5", "leaseToken": "lease-1"},
        "world-exit-cancel",
    )
    contract.dispatch(
        "apply_world_occurrence",
        {"target": "npc:Nemesis"},
        "world-occurrence-request",
    )
    contract.dispatch(
        "cancel_world_occurrence",
        {"leaseToken": "world-occurrence-request"},
        "world-occurrence-cancel",
    )
    assert probe.calls == [
        ("apply_world_exit", {
            "doorToken": "exit:1:2:3:4:5", "room": "combat",
            "reward": "WeaponUpgrade", "requestId": "world-exit-apply",
        }),
        ("cancel_world_exit", {
            "doorToken": "exit:1:2:3:4:5", "leaseToken": "lease-1",
            "requestId": "world-exit-cancel",
        }),
        ("apply_world_occurrence", {
            "target": "npc:Nemesis", "requestId": "world-occurrence-request",
        }),
        ("cancel_world_occurrence", {
            "leaseToken": "world-occurrence-request",
            "requestId": "world-occurrence-cancel",
        }),
    ]

    for retired in (
        "set_next_room_reward_desired", "set_next_room_reward_once",
        "set_next_occurrence_desired", "set_next_occurrence_once",
    ):
        try:
            contract.dispatch(retired, {}, "retired-request")
        except Exception:
            pass
        else:
            raise AssertionError(retired + " remained a public Host command")

    runtime = (ROOT / "Modules/hades2/backend/runtime/hades.lua").read_text(encoding="utf-8")
    replay = runtime[runtime.index("runtimeConfig.preferenceReplayCommands = {"):runtime.index(
        "function M.dispatchBatch", runtime.index("runtimeConfig.preferenceReplayCommands = {")
    )]
    assert "set_next_room_reward" not in runtime
    assert 'command == "set_next_occurrence"' not in runtime
    assert "set_next_occurrence" not in replay
    assert "M.nextRoomReward" not in runtime
    assert "nextRoomRewardToken" not in runtime
    assert 'command == "apply_world_exit"' in runtime
    assert 'command == "cancel_world_exit"' in runtime

    commands = {row["name"] for row in command_metadata()}
    assert "set_next_room_reward_desired" not in commands
    assert "set_next_room_reward_once" not in commands
    assert {"apply_world_exit", "cancel_world_exit"} <= commands


if __name__ == "__main__":
    failures = []
    for check in (check_persisted_world_intent, check_live_world_routing):
        try:
            check()
            print(check.__name__ + "_ok")
        except Exception:
            traceback.print_exc()
            failures.append(check.__name__)
    if failures:
        raise SystemExit("Failed Hades II world action checks: " + ", ".join(failures))
