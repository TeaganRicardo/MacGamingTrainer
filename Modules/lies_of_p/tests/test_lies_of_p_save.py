# mgt-test: both
"""Synthetic GVAS save coverage through the exact pack codec + shared Core Save."""
from pathlib import Path
import json
import os
import subprocess
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]

from swiftpm_offline_fixture import build_offline_fixture
from lies_of_p_save import prepare


def build(output):
    backend = ROOT / "Sources/Backend"
    state = backend / "State"
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [
        *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
        *(state / f"{name}.swift" for name in ("BackendFiles", "AtomicFilePublication", "BackendTargetProbe", "RuntimeRecovery",
                                               "SteamBundleInstall", "WorkerLifecycle")),
        *sorted((backend / "Save").glob("*.swift")),
        *sorted((MODULE / "worker/Save").rglob("*.swift")),
        MODULE / "tests/fixtures/LiesOfPSaveFixture.swift",
    ]
    flags = []
    if sys.platform == "linux":
        sources.append(state / "LinuxSHA256.swift")
        flags = ["-I", ROOT / "Native/LinuxWorker"]
    build_offline_fixture("lies_of_p_save", modules=[], private=True, flags=flags, output=output, harness_sources=sources)


def run():
    with tempfile.TemporaryDirectory(prefix="mgt-lies-of-p-save-") as temporary:
        base = Path(temporary)
        binary = base / "save-fixture"
        build(binary)
        locale_root = base / "fixture-locales"
        locale_root.mkdir()
        for source in (MODULE / "presentation/Localization").glob("*.json"):
            shutil.copy2(source, locale_root / source.name)
        locale = sorted(locale_root.glob("*.json"))
        env = dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps(list(map(str, locale))))
        env.pop("MGT_MODULE_RESOURCES_ROOT", None)
        manifest = json.loads((MODULE / "module.json").read_text())
        resources = base / "resources"
        resources.mkdir()
        for name in ("save_rules.json", "item_names.json"):
            shutil.copy2(MODULE / "data" / name, resources / name)
        (resources / "module.json").write_text(json.dumps(manifest))
        names = json.loads((MODULE / "data/item_names.json").read_text())
        label = names["items"]["Consume_Throw_Gear"]
        env["MGT_FIXTURE_ITEM_EN"], env["MGT_FIXTURE_ITEM_ZH"] = label["en"], label["zh-CN"]

        def launch(folder, mode, expected=0, declaration=resources / "module.json"):
            result = subprocess.run([binary, folder, mode, declaration], env=env, capture_output=True, text=True, timeout=40)
            print(result.stdout, end="")
            assert result.returncode == expected, (mode, result.returncode, result.stdout, result.stderr)
            return result.stdout

        stale = base / "stale-target"
        prepare(stale)
        assert "lies_of_p_save_stale_target_ok" in launch(stale, "stale-target")

        progression = base / "progression"
        prepare(progression)
        assert "lies_of_p_save_progression_ok" in launch(progression, "progression")
        unreadable = base / "unavailable"
        prepare(unreadable)
        empty = base / "empty-resources"
        empty.mkdir()
        missing = empty / "module.json"
        missing.write_text(json.dumps(manifest))
        assert "lies_of_p_save_readonly_ok" in launch(unreadable, "readonly", declaration=missing)
        # Corrupt exact rules bytes are no more authoritative than missing.
        (empty / "save_rules.json").write_text("{}")
        (empty / "item_names.json").write_text("{}")
        corrupt = base / "corrupt-resources"
        prepare(corrupt)
        assert "lies_of_p_save_readonly_ok" in launch(corrupt, "readonly", declaration=missing)

        # The very same rule bytes must also match the selected manifest.
        # Item names and progression have independent availability.
        wrong = resources / "different-build.json"
        wrong.write_text(json.dumps(manifest | {"supportedBuild": manifest["supportedBuild"] | {"steamBuildID": "0"}}))
        prepare(base / "different-build")
        assert "lies_of_p_save_readonly_ok" in launch(base / "different-build", "unverified-rules", declaration=wrong)
        no_catalog = resources / "no-catalog.json"
        no_catalog.write_text(json.dumps(manifest | {"appResources": [
            item for item in manifest["appResources"] if item["destination"] != "item_names.json"
        ]}))
        prepare(base / "no-catalog")
        assert "lies_of_p_save_missing_catalog_ok" in launch(base / "no-catalog", "missing-catalog", declaration=no_catalog)

        ordinary = base / "ordinary"
        prepare(ordinary)
        assert "lies_of_p_save_fixture_ok" in launch(ordinary, "ordinary")

        interrupted = base / "interrupted"
        saves, members = prepare(interrupted)
        launch(interrupted, "interrupted", expected=73)
        assert (saves / "SaveData-1_Character_1.sav").read_bytes() == (interrupted / "candidate.sav").read_bytes()
        for name, content in members.items():
            if name != "SaveData-1_Character_1.sav":
                assert (saves / name).read_bytes() == content
        assert "lies_of_p_save_unknown_ok" in launch(interrupted, "after-interruption")


def run_worker_chain():
    # Optional actual-Worker chain for the existing fixture-pack build. Keep
    # the standard portable Save lane on its single lightweight Swift build;
    # the mounted Workbench owner can reuse exercise() with its own pack.
    if sys.platform != "darwin":
        raise RuntimeError("The real stopped-target probe requires macOS")
    sys.path.insert(0, str(ROOT / "Tools"))
    from lies_of_p_save_worker import exercise
    from test_lies_of_p_workbench import build as build_worker_fixture
    with tempfile.TemporaryDirectory(prefix="mgt-lies-of-p-save-worker-") as temporary:
        base = Path(temporary)
        pack = build_worker_fixture(base)
        exercise(pack, MODULE, base / "save-chain")


if __name__ == "__main__":
    if sys.argv[1:] == ["--worker-chain"]:
        run_worker_chain()
    else:
        run()
