"""Two live backend workers keep their identity, requests and shutdown state across selection,
a game page is built on its first selection and then kept, and a game's worker starts the
first time it is needed: on selection, its target running or a staged restore."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from reference_module_project import build_reference_worker, stage_project
from swiftpm_offline_fixture import build_offline_fixture

if sys.platform != "darwin":
    raise SystemExit("macOS-only shared module context harness")

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "ContractFixtures/reference_module"

HARNESS = (ROOT / "tests/fixtures/swift/MultiGameContextHarness.swift").read_text(encoding="utf-8")


def run_context_journey(*, state_only=True):
    assert state_only
    with tempfile.TemporaryDirectory(prefix="mgt-multi-context-") as directory:
        project = Path(directory)
        shutil.copytree(ROOT / "Sources/Backend", project / "Sources/Backend")
        shutil.copytree(ROOT / "Native", project / "Native")
        shutil.copytree(ROOT / "Sources/Core", project / "Sources/Core")
        shutil.copytree(ROOT / "Resources", project / "Resources")
        shutil.copytree(ROOT / "Tools", project / "Tools")
        shutil.copy2(ROOT / "Info.plist", project / "Info.plist")
        for language in ("en", "zh-CN"):
            localized = project / f"{language}.lproj"
            localized.mkdir()
            shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj/Host.strings", localized / "Host.strings")
        modules = []
        for word, name in (("First", "first_fixture"), ("Second", "second_fixture")):
            localization_prefix = word.lower() + "Fixture."
            module = project / "Modules" / name
            worker_root = module / "worker"
            shutil.copytree(FIXTURE / "worker", worker_root)
            for worker_source in worker_root.rglob("*.swift"):
                worker_source.write_text(worker_source.read_text().replace("referenceFixture.", localization_prefix))
            adapter = worker_root / "ReferenceWorker.swift"
            source = adapter.read_text()
            edits = {
                "    init(dataDirectory: URL) throws {": (
                    "    private let settingsPath: URL\n"
                    "    init(dataDirectory: URL) throws {\n"
                    '        settingsPath = dataDirectory.appendingPathComponent("preferences.json")'
                ),
                "        case .status: break": '        case .status: return observation(["workerPID": Int(getpid())])',
                "        case .disableAll: enabled = false": (
                    "        case .disableAll:\n"
                    "            enabled = false\n"
                    "            if FileManager.default.fileExists(atPath: settingsPath.path) {\n"
                    '                try Data("disabled".utf8).write(to: settingsPath)\n'
                    "            }"
                ),
            }
            for old, new in edits.items():
                assert source.count(old) == 1, old
                source = source.replace(old, new)
            adapter.write_text(source)
            manifest = json.loads((FIXTURE / "module.json").read_text())
            manifest["id"] = name
            manifest["displayName"] = word + " Fixture"
            manifest["commandContract"]["enumName"] = word + "FixtureCommand"
            manifest["frontend"]["swiftModule"] = word + "Fixture"
            manifest["frontend"]["moduleType"] = word + "FixtureGameModule"
            manifest["targetApplication"]["processName"] = word + "InertTarget"
            manifest["targetApplication"]["bundleIdentifier"] = "test." + name
            commands = next(resource for resource in manifest["appResources"] if resource["destination"] == "commands.json")
            command_source = commands["source"]
            (module / command_source).write_text(
                (FIXTURE / command_source).read_text(encoding="utf-8").replace("referenceFixture.", localization_prefix),
                encoding="utf-8",
            )
            manifest["appResources"] = [
                {
                    "source": f"frontend/Localization/{name}.{language}.json",
                    "destination": f"{name}.{language}.json",
                }
                for language in ("zh-CN", "en")
            ]
            manifest["appResources"].append(commands)
            # These disposable clones stage text and commands, not the source
            # fixture's sidebar icon; keep the new pack metadata consistent
            # with their renamed namespace and declared quit-reset settings.
            capabilities = manifest["hostCapabilities"]
            capabilities["presentationKeyPrefix"] = localization_prefix
            capabilities["quitResetSettingsPaths"] = [f"{name}/preferences.json"]
            capabilities.pop("sidebarIconResource", None)
            manifest.pop("app", None)
            (module / "module.json").write_text(json.dumps(manifest))
            frontend_dir = module / "frontend"
            (frontend_dir / "Localization").mkdir(parents=True)
            for language in ("zh-CN", "en"):
                raw_table = (FIXTURE / f"frontend/Presentation/Localization/reference_fixture.{language}.json").read_text(encoding="utf-8")
                table = json.loads(raw_table.replace("referenceFixture.", localization_prefix))
                (frontend_dir / "Localization" / f"{name}.{language}.json").write_text(
                    json.dumps(table, ensure_ascii=False), encoding="utf-8"
                )
            frontend = FIXTURE / "frontend"
            for original in sorted(frontend.rglob("*.swift")):
                relative = original.relative_to(frontend)
                source = frontend_dir / relative.with_name(relative.name.replace("ReferenceFixture", word + "Fixture"))
                source.parent.mkdir(parents=True, exist_ok=True)
                fixture_source = (
                    original.read_text()
                    .replace("referenceFixture.", localization_prefix)
                    .replace("reference_fixture", name)
                    .replace("ReferenceFixture", word + "Fixture")
                    .replace(
                        f"struct {word}FixtureGameModule: TrainerGameModule {{",
                        f"struct {word}FixtureGameModule: TrainerGameModule {{\n"
                        f'    static let quitResetSettingsPaths = ["{name}/preferences.json"]\n',
                    )
                    .replace(
                        "        guard !connected, hostActionsEnabled else { return }\n"
                        "        send(.connect, operation: \"host.connectGame\")",
                        "        guard !connected, hostActionsEnabled else { return }\n"
                        "        connectReasons.append(reason)\n"
                        "        if backendStatus.backendProtocolVersion == nil { connectsBeforeReady += 1 }\n"
                        "        send(.connect, operation: \"host.connectGame\")",
                    )
                    .replace(
                        "    func applyStaleBackendPayload(_ payload: [String: Any]) {\n",
                        "    var stalePayloads = 0\n"
                        "    func applyStaleBackendPayload(_ payload: [String: Any]) {\n        stalePayloads += 1\n",
                    )
                    .replace(
                        "    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {",
                        "    var targetLifetimes: [TrainerTargetObservation] = []\n"
                        "    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {\n"
                        "        targetLifetimes.append(observation)",
                    )
                    .replace(
                        "    func setEnabled(_ value: Bool",
                        "    var connectReasons: [TrainerHostConnectReason] = []\n    var connectsBeforeReady = 0\n"
                        "    var postponeTermination = false\n    var pendingTermination: (() -> Void)?\n"
                        "    var resetSettingsOnQuit = false\n"
                        "    func finishPostponedTermination() {\n        let done = pendingTermination\n"
                        "        pendingTermination = nil\n        done?()\n    }\n"
                        "    func prepareForTermination(completion: @escaping () -> Void) {\n"
                        "        if postponeTermination { pendingTermination = completion; return }\n"
                        "        guard resetSettingsOnQuit, backendSession.isRunning else { completion(); return }\n"
                        "        send(.disableAll, operation: \"host.disableAll\", completion: { _ in completion() })\n    }\n"
                        "    func setEnabled(_ value: Bool",
                    )
                )
                source.write_text(fixture_source)
            modules.append(name)
        product = json.loads((ROOT / "app.json").read_text())
        product["modules"] = modules
        (project / "app.json").write_text(json.dumps(product))
        resources = project / "Fixture.app/Contents/Resources"
        assert not stage_project(project, resources, "all").exists()
        workers = []
        for name in modules:
            worker = project / f"{name}-worker"
            build_reference_worker(project, worker, game_id=name)
            workers.append(FixtureWorker(str(worker)))
        main = project / "Harness.swift"
        main.write_text(HARNESS)
        binary = project / "test"
        build_offline_fixture(
            "multi_game_context_state",
            games=modules,
            checkout=project,
            harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main],
            output=binary,
        )
        env = {**os.environ, "HOME": str(project / "home"), "CFFIXED_USER_HOME": str(project / "home"), "PYTHONDONTWRITEBYTECODE": "1"}
        Path(env["HOME"]).mkdir()
        launch_fixture(
            [str(binary), str(resources), *workers],
            journey="multi_game.context_state",
            budgets=JOURNEY_BUDGETS,
            cwd=project,
            env=env,
            check=True,
        )
