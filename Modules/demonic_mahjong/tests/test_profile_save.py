# mgt-test: both
"""Schema-shaped fixtures only: exact profile ownership and Core Save receipt."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from swift_build import build_probe


def run():
    backend = ROOT / "Sources/Backend"
    state = backend / "State"
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [
        *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable", "WorkbenchState")),
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
        *(state / f"{name}.swift" for name in ("BackendFiles", "AtomicFilePublication", "BackendTargetProbe",
                                               "JournalFormat", "MailboxBootstrapPipes", "RuntimeRecovery",
                                               "RuntimeTargetSession", "SteamBundleInstall", "WorkerLifecycle")),
        *sorted((backend / "Save").glob("*.swift")),
        MODULE / "worker/Live/DemonicMahjongRecoveryJournal.swift",
        MODULE / "worker/Save/DemonicMahjongSaveCodec.swift",
        MODULE / "worker/Save/DemonicMahjongSavedInventory.swift",
        MODULE / "worker/Live/DemonicMahjongProgression.swift",
        MODULE / "worker/Live/DemonicMahjongPatterns.swift",
        MODULE / "worker/Live/DemonicMahjongRoles.swift",
        MODULE / "worker/Live/DemonicMahjongRoleUnlock.swift",
        MODULE / "worker/Live/DemonicMahjongCollectionDiscovery.swift",
        MODULE / "worker/Live/DemonicMahjongEligibility.swift",
        MODULE / "worker/Live/DemonicMahjongTalents.swift",
        MODULE / "worker/Live/DemonicMahjongDifficulty.swift",
        MODULE / "worker/Live/DemonicMahjongInventory.swift",
        MODULE / "worker/Live/DemonicMahjongSpiritProgress.swift",
        MODULE / "tests/fixtures/ProgressionWireFixture.swift",
        MODULE / "tests/fixtures/InventoryWireFixture.swift",
        MODULE / "tests/fixtures/SaveProfileFixture.swift",
    ]
    flags = []
    if sys.platform == "linux":
        sources.append(state / "LinuxSHA256.swift")
        flags = ["-I", ROOT / "Native/LinuxWorker"]
    with tempfile.TemporaryDirectory(prefix="mgt-demonic-save-") as temp:
        base = Path(temp)
        native = base / "profile-binding"
        subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-Wno-unused-function", "-I", MODULE / "native", "-I", ROOT / "Native/CommandMailbox",
                        MODULE / "tests/fixtures/ProfileBinding.c", "-o", native], check=True)
        native_result = subprocess.run([native], check=True, capture_output=True, text=True, timeout=10)
        assert "mahjong_profile_binding_ok" in native_result.stdout
        print(native_result.stdout, end="")
        binary = base / "save-fixture"
        build_probe("demonic_mahjong_save", harness_sources=sources, output=binary,
                    flags=["-parse-as-library", *flags])
        env = dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps([
            str(MODULE / "presentation/Localization/demonic_mahjong.en.json"),
            str(MODULE / "presentation/Localization/demonic_mahjong.zh-CN.json"),
        ]))
        result = subprocess.run([binary, base, MODULE / "module.json"], env=env,
                                capture_output=True, text=True, timeout=40)
        print(result.stdout, end="")
        assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
        assert "demonic_mahjong_profile_save_ok" in result.stdout


if __name__ == "__main__":
    run()
