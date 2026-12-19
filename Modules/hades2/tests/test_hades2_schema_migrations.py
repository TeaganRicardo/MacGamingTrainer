"""Legacy connected-schema witnesses that need the retired Python adapter."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]


def check_connected_schema():
    # The Swift fixture checks the compatible input and resulting replay plan.
    # Keep the adapter's forced reconnect handoff and exactly-once teardown on
    # future schema refusal until a connected witness replaces them.
    sys.path.insert(0, str(ROOT / "Backend"))
    from games.hades2.adapter import Hades2Adapter
    from games.hades2.desired_reconciliation import DesiredReconciliationOutcome
    from games.hades2.persistence import UnsupportedSchemaVersionError
    from hades2_adapter_fixture import hades2_adapter_context, FakeTimeWarpController

    class FakeTransport:
        pid = 123
        last_duration = 0.0

        def alive(self):
            return True

        def detach(self):
            pass

        def close(self):
            pass

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    class RecordingReconciler:
        def __init__(self):
            self.calls = []

        def reconcile(self, desired, observed, *, force_full=False):
            self.calls.append(
                (
                    json.loads(json.dumps(desired)),
                    json.loads(json.dumps(observed)),
                    force_full,
                )
            )
            return DesiredReconciliationOutcome(reply=None, confirmed=True, mismatches=())

    class FutureSchemaTransport:
        pid = 9001
        last_duration = 0.01

        def __init__(self):
            self.execute_calls = 0

        def alive(self):
            return True

        def execute(self, source):
            self.execute_calls += 1
            return json.dumps(
                {
                    "status": "ready",
                    "scene": "run",
                    "capabilities": {},
                    "desiredFeatures": {"invincibility": True},
                    "activeFeatures": {"invincibility": True},
                }
            )

        def detach(self):
            pass

        def close(self):
            pass

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    with tempfile.TemporaryDirectory(prefix="h2-connected-schema-") as temporary:
        base = Path(temporary)
        # Malformed legacy desired-state never breaks reconnect replay.
        context = hades2_adapter_context(base / "adapter")
        context.data_dir.mkdir(parents=True)
        (context.data_dir / "desired-state.json").write_text(
            json.dumps(
                {
                    "gardenQoL": True,
                    "resourceLocks": {"Money": "oops"},
                    "elementLocks": {"Fire": "oops"},
                    "statLocks": {"grasp": 12.5},
                    "rerollsLock": 2.9,
                }
            ),
            encoding="utf-8",
        )
        adapter = Hades2Adapter(context=context, transport=FakeTransport())
        adapter.state.update(
            {
                "connected": True,
                "status": "ready",
                "capabilities": {"setFeature": True},
                "desiredFeatures": {},
                "stats": {},
                "resources": [],
                "elements": [],
                "healthLocked": False,
                "manaLocked": False,
                "armorLocked": False,
                "rerollsLocked": False,
                "nextRoomReward": None,
            }
        )
        recorder = RecordingReconciler()
        adapter.desired_reconciler = recorder
        adapter._replay_preferences(dict(adapter.state), force_full=True)
        assert len(recorder.calls) == 1
        assert recorder.calls[0][2] is True

        adapter_base = base / "future-adapter"
        context = hades2_adapter_context(adapter_base)
        context.data_dir.mkdir(parents=True)
        adapter_desired = context.data_dir / "desired-state.json"
        adapter_desired.write_text(json.dumps({"schemaVersion": 15, "godMode": True}, sort_keys=True), encoding="utf-8")
        adapter_desired_bytes = adapter_desired.read_bytes()

        future_transport = FutureSchemaTransport()
        adapter = Hades2Adapter(context=context, transport=future_transport)
        assert adapter.preference_write_blocked is True
        assert adapter.preference_dirty is False
        state = adapter.execute("status", {})
        assert state["status"] == "ready"
        assert adapter.preference_initialized is False
        assert adapter_desired.read_bytes() == adapter_desired_bytes

        calls_before_teardown = future_transport.execute_calls
        try:
            adapter.execute("disable_all", {})
        except UnsupportedSchemaVersionError as error:
            assert error.code == "unsupported_schema"
        else:
            raise AssertionError("future desired-state teardown hid its durable-state error")
        assert future_transport.execute_calls == calls_before_teardown + 1
        assert adapter_desired.read_bytes() == adapter_desired_bytes


if __name__ == "__main__":
    check_connected_schema()
    print("hades2_schema_migrations_ok")
