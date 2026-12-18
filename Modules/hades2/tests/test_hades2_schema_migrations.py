"""Portable Hades II preference rules and the remaining legacy teardown check."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
TESTS = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from generate_module_commands import render_commands
from swift_test_compiler import compile_swift_test


def check_durable_rules():
    with tempfile.TemporaryDirectory(prefix="h2-durable-rules-") as directory:
        work = Path(directory)
        binding = work / "SelectedCommand.swift"
        binding.write_text(render_commands("hades2", worker=True) + "\ntypealias SelectedWorkerCommand = Hades2Command\n")
        core = ROOT / "Sources/Core/Runtime"
        backend = ROOT / "Sources/Backend"
        worker = ROOT / "Modules/hades2/worker"
        binary = work / "preferences"
        flags = ["-parse-as-library"]
        if sys.platform == "linux":
            flags += ["-I", str(ROOT / "Native/LinuxWorker")]
        compile_swift_test(modules=[], flags=flags, output=binary, harness_sources=[
            core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
            )),
            *(worker / f"{name}.swift" for name in ("Hades2Preferences", "Hades2DesiredReconciler", "Hades2CommandValidation")),
            binding, TESTS / "fixtures/Hades2PreferenceRules.swift",
        ])
        subprocess.run([str(binary), str(work)], check=True)


def check_connected_schema():
    # The Swift fixture covers the compatible input and replay plan. Normal
    # ready/status has used a diff since before the Swift cutover (#1648).
    # Keep the connected teardown witness until Swift tests its one cleanup
    # despite refusal to write newer preferences.
    sys.path.insert(0, str(ROOT / "Backend"))
    from games.hades2.adapter import Hades2Adapter
    from games.hades2.persistence import UnsupportedSchemaVersionError
    from hades2_adapter_fixture import hades2_adapter_context, FakeTimeWarpController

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
    check_durable_rules()
    check_connected_schema()
    print("hades2_schema_migrations_ok")
