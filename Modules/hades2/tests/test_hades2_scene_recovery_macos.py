# mgt-test: macos
"""Compile and run Hades II Swift scene-owner transport and recovery journal contracts."""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from generate_module_commands import render_commands
from lua_runtime_support import require_lua52
from swiftpm_offline_fixture import build_offline_fixture


def main() -> None:
    lua = require_lua52("Hades II Swift scene owner transport test")
    with tempfile.TemporaryDirectory(prefix="mgt-h2-scene-recovery-") as directory:
        work = Path(directory)
        binding = work / "SelectedCommand.swift"
        binding.write_text(
            render_commands("hades2", worker=True) + "\ntypealias SelectedWorkerCommand = Hades2Command\n",
            encoding="utf-8",
        )
        binary = work / "Hades2SceneRecoveryContract"
        build_offline_fixture(
            "hades2_scene_recovery_macos",
            modules=[],
            output=binary,
            harness_sources=[
                ROOT / "Sources/Core/Runtime/BackendWire.swift",
                ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
                ROOT / "Sources/Core/Input/TrainerJSONNumericInput.swift",
                ROOT / "Sources/Backend/State/BackendFiles.swift",
                ROOT / "Sources/Backend/State/RuntimeRecovery.swift",
                ROOT / "Sources/Backend/State/JournalFormat.swift",
                ROOT / "Sources/Backend/WorkerAdapter.swift",
                binding,
                MODULE / "worker/Hades2CommandValidation.swift",
                MODULE / "worker/Hades2Preferences.swift",
                MODULE / "worker/Hades2DesiredReconciler.swift",
                ROOT / "Sources/Backend/Mailbox/LuaLiteral.swift",
                MODULE / "worker/Hades2LuaCodec.swift",
                MODULE / "worker/Hades2RecoveryJournal.swift",
                FIXTURES / "Hades2SceneRecoveryContract.swift",
            ],
            cwd=ROOT,
        )
        proc = subprocess.run(
            [
                str(binary),
                lua,
                str(FIXTURES / "offline_resident.lua"),
                str(MODULE / "runtime/hades.lua"),
            ],
            cwd=ROOT,
            text=True,
            capture_output=True,
            timeout=30,
        )
        if proc.returncode != 0:
            print(proc.stdout, end="")
            print(proc.stderr, end="", file=sys.stderr)
            raise SystemExit(proc.returncode)
        print(proc.stdout, end="")
        assert "hades2_runtime_recovery_contract_swift_ok" in proc.stdout
        assert "hades2_scene_owner_transport_swift_ok" in proc.stdout
        assert "hades2_historical_durable_replay_ok" in proc.stdout
        assert "hades2_historical_tray_handoff_ok" in proc.stdout


if __name__ == "__main__":
    main()
