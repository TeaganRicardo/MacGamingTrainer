# mgt-test: macos native.declared_pack_workbench declared_pack_journey_ok
"""End-to-end Core-only test building and loading a signed standalone pack outside any .app bundle."""

from __future__ import annotations

from concurrent.futures import Future, ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

from build_support_fixture import compile_build_tool
from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import launch_fixture, native_numeric_contract
from swift_build import ROOT, build_probe


class PackRootResolutionTests(unittest.TestCase):
    overlap_release = False
    release: Future[subprocess.CompletedProcess[str]] | None = None

    @classmethod
    def setUpClass(cls) -> None:
        scratch = tempfile.TemporaryDirectory(prefix="mgt-pack-harnesses-")
        cls.addClassCleanup(scratch.cleanup)
        products = Path(scratch.name)
        cls.build_tool = compile_build_tool(products / "mgt-build-tool")
        cls.declared_source = products / "reference_pack"
        cls.candidates = products / "candidates"
        cls.release = None
        fixtures = ROOT / "tests/fixtures/swift"
        journeys = ROOT / "tests/core_journeys"
        # Link Core once. Every launch still owns its process, home and pack root.
        cls.probe = build_probe("PackRootJourney", core=True, output=products / "PackRootJourney", harness_sources=[
            journeys / "DeclaredPackJourney.swift", journeys / "PackLifecycleJourney.swift",
            fixtures / "NativeAccessibility.swift", fixtures / "InMemoryDefaults.swift",
        ])

    def test_packs_install_update_wait_and_roll_back_in_a_running_core(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-lifecycle-") as td:
            tmp = Path(td).resolve()
            packs = tmp / "packs"
            # Found by path, like a Steam game without a bundle. Its name must fit the kernel's 15 characters.
            game = tmp / "game/mgt-refgame"
            game.parent.mkdir()
            subprocess.run(["xcrun", "clang", "-x", "c", "-", "-o", str(game)], check=True, text=True,
                           input="#include <unistd.h>\nint main(void) { return (int)sleep(120); }\n")

            def source(name: str, version: str, changes: dict[str, str]) -> Path:
                module = tmp / "sources" / name
                shutil.copytree(ROOT / "ContractFixtures/reference_pack", module)
                (module / "resident.txt").write_text("in-game code 1", encoding="utf-8")
                raw = json.loads((module / "module.json").read_text(encoding="utf-8"))
                raw["packVersion"] = version
                # Other worktrees can be running identically named stand-ins. Both Core and
                # the Worker must observe only the executables in this journey's directory.
                raw["targetApplication"] = {"processName": game.name,
                                            "executablePathSuffix": game.relative_to(tmp.parent).as_posix()}
                raw["appResources"].append({"source": "resident.txt", "destination": "resident.txt"})
                raw["hostCapabilities"]["residentResources"] = ["resident.txt"]
                (module / "module.json").write_text(json.dumps(raw), encoding="utf-8")

                # Test-only commands are compiled into the existing fixture Workers;
                # the production reference_pack stays small and unchanged.
                declaration = module / "commands.json"
                commands = json.loads(declaration.read_bytes())
                for command, trusted, ownership in (
                    ("fixture_connect", True, True), ("fixture_disconnect", True, True),
                    ("fixture_local_disconnect", False, False),
                    ("fixture_local_disable_all", False, True),
                    ("fixture_local_quit", False, False),
                ):
                    commands.append(dict(name=command, timeoutSeconds=6.0, requiresTrustedTarget=trusted,
                                         supportsOfflineIntent=False, requiresTargetOwnership=ownership))
                declaration.write_text(json.dumps(commands), encoding="utf-8")
                for file in [path for path in module.rglob("*") if path.is_file()]:
                    text = file.read_text(encoding="utf-8")
                    for before, after in changes.items():
                        text = text.replace(before, after)
                    file.write_text(text, encoding="utf-8")
                    file.rename(file.with_name(file.name.replace("reference_pack", changes.get("reference_pack", "reference_pack"))))
                return module

            def run(*args: object) -> None:
                done = subprocess.run([str(self.build_tool), *map(str, args)], cwd=ROOT, capture_output=True, text=True)
                self.assertEqual(done.returncode, 0, done.stderr)

            def variant(name: str, module: Path) -> None:
                """A version with the same compiled Worker, declared again."""
                run("emit-pack-manifest", "--manifest", module / "module.json", "--pack-dir", packs / name,
                    "--worker", f"worker/{json.loads((module / 'module.json').read_text(encoding='utf-8'))['id']}-worker")

            # A Worker that can connect, take its time, lose a request and meet newer settings.
            set_gold = 'gold = try integer(params["value"], in: 0...Self.goldLimit)'
            opening = "init(dataDirectory: URL) throws {"
            live_set = 'case .liveSet: throw WorkerFailure("not_running", "referencePack.error.notRunning")'
            worker = (ROOT / "ContractFixtures/reference_pack/worker/ReferencePackWorker.swift").read_text(encoding="utf-8")
            set_enabled = "            enabled = value\n"
            settings = "    private let profiles: ReferencePackProfiles\n"
            for text in (set_gold, opening, live_set, set_enabled, "private var gifts", "connected: false", "gifts += 1", settings):
                self.assertEqual(worker.count(text), 1, text)
            observed = {
                # A new Worker gets the setting back, but not the connection.
                "private var gifts": "private var live = false\n    private var gifts",
                "connected: false": "connected: live",
                set_enabled: set_enabled + "            live = value && !FileManager.default.fileExists(atPath: blocked.path)\n",
                live_set: 'case .liveSet:\n            enabled = params["value"] == .bool(true)\n            live = enabled',
                set_gold: set_gold + "\n            if gold == 13 { exit(3) }\n            if gold == 14 { Thread.sleep(forTimeInterval: 1.5) }",
            }
            older = {opening: opening + """
                try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
                let settings = try? String(contentsOf: dataDirectory.appendingPathComponent("settings.json"), encoding: .utf8)
                if settings?.contains("\\"schemaVersion\\":2") == true { throw WorkerFailure("newer_settings", "referencePack.error.changed") }"""}
            # A live game surrogate has its own trace and a persistent blocked
            # transport marker. Local operations cannot write its live state
            # or pretend that the outstanding native effect was removed.
            observed["private var gifts"] = r"""
    private var live = false
    private let fixtureDirectory: URL
    private let fixtureObservedReadiness: Bool
    private var blocked: URL { fixtureDirectory.appendingPathComponent("fixture-blocked") }
    private func trace(_ command: String) throws {
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        let file = fixtureDirectory.appendingPathComponent("fixture-commands")
        let line = Data((command + "\n").utf8)
        if FileManager.default.fileExists(atPath: file.path) {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: file)
        }
    }
    private func requireLiveRoute() throws {
        if FileManager.default.fileExists(atPath: blocked.path) {
            let original = try String(contentsOf: blocked, encoding: .utf8)
            throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown").aboutEarlierAction(requestID: original)
        }
    }
    private var gifts"""
            profile_init = "        profiles = ReferencePackProfiles(dataDirectory: dataDirectory,"
            # The same v2 executable is also mounted in the availability
            # pack. Follow its actual installed declaration: earlier packs
            # do not declare observedReadiness and must omit these fields.
            editor_dispatch = 'return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse'
            self.assertEqual(worker.count(editor_dispatch), 1)
            observed[editor_dispatch] = """var answer = try saves.dispatch(request.command, params: request.moduleParameters())
            if request.command == "save_editor_apply",
               FileManager.default.fileExists(atPath: fixtureDirectory.appendingPathComponent("fixture-save-write-crash").path) {
                try FileManager.default.removeItem(at: fixtureDirectory.appendingPathComponent("fixture-save-write-crash"))
                try trace("fixture_save_write_lost:" + request.id)
                exit(9)
            }
            let wrongTarget = fixtureDirectory.appendingPathComponent("fixture-save-wrong-target")
            if request.command == "save_editor_apply", FileManager.default.fileExists(atPath: wrongTarget.path) {
                try FileManager.default.removeItem(at: wrongTarget)
                answer["target"] = ["rootId": "main", "relativePath": "another.sav"]
            }
            return WorkerReply(answer).wireResponse"""
            observed[profile_init] = """
        fixtureDirectory = dataDirectory
        let declaration = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL
            .deletingLastPathComponent().appendingPathComponent("workbench.json")))
        fixtureObservedReadiness = (declaration["session"] as! [String: Any])["observedReadiness"] as? Bool == true
""" + profile_init
            observed["case .status: break"] = """
        case .status:
            if FileManager.default.fileExists(atPath: blocked.path) { live = false }
            let pendingRead = fixtureDirectory.appendingPathComponent("fixture-terminal-read-crash")
            if FileManager.default.fileExists(atPath: pendingRead.path) {
                try FileManager.default.removeItem(at: pendingRead)
                try trace("fixture_pure_read_lost")
                exit(7)
            }
        case .fixtureConnect:
            try trace(request.command)
            try requireLiveRoute()
            live = true
        case .fixtureDisconnect:
            try trace(request.command)
            try requireLiveRoute()
            live = false
        case .fixtureLocalDisconnect, .fixtureLocalQuit:
            try trace(request.command)
            live = false
        case .fixtureLocalDisableAll:
            try trace(request.command)
            enabled = false
            live = false
            values.merge(["power": 1, "speed": 1, "luck": Self.nativeLuck]) { $1 }
            try Data("disabled".utf8).write(to: fixtureDirectory.appendingPathComponent("fixture-intent-cleared"), options: .atomic)
            let localCrash = fixtureDirectory.appendingPathComponent("fixture-local-reset-crash")
            if FileManager.default.fileExists(atPath: localCrash.path) {
                try FileManager.default.removeItem(at: localCrash)
                exit(7)
            }
            var receipt = workbench
            receipt.notice = .init(text: .init("host.backend.error.intentClearedEffectsUnconfirmed"), tone: .warning)
            return TypedWorkerReply(body: WorkbenchReport(workbench: receipt), target: .independent)
"""
            observed[set_gold] = set_gold + """
            try trace("set_gold")
            if gold == 13 { exit(3) }
            if gold == 14 { Thread.sleep(forTimeInterval: 1.5) }
            if gold == 16 {
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown").asCompletedUnconfirmed
            }
            if gold == 19 {
                try Data().write(to: fixtureDirectory.appendingPathComponent("fixture-terminal-read-crash"))
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown").asCompletedUnconfirmed
            }
            if gold == 17 {
                try Data(request.id.utf8).write(to: blocked, options: .atomic)
                try trace("fixture_live_write_lost:" + request.id)
                exit(9) // The live write ran; its Worker actually lost the reply.
            }
"""
            desired = 'settings: ["enabled": .bool(enabled), "values": .object(values.mapValues(BackendValue.init(number:)))]'
            observed[desired] = desired + """,
            connectionMode: fixtureObservedReadiness ? .attachable : nil,
            sessionIssues: fixtureObservedReadiness ? (try? String(
                contentsOf: fixtureDirectory.appendingPathComponent("fixture-declarative-refusal"),
                encoding: .utf8)).map { ["connect": .init($0)] } : nil"""
            observed['controls["health"]?.maximum'] = """
        if FileManager.default.fileExists(atPath: blocked.path) { controls["gold"]?.value = nil }
        controls["health"]?.maximum"""
            observed["case .setGold:"] = "case .setGold:\n            try requireLiveRoute()"
            observed["case .addGold:"] = """case .addGold:
            if fixtureObservedReadiness {
                try trace("fixture_shortcut_refused")
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
                    .asCompletedUnconfirmed.aboutEarlierAction(requestID: "fixture-earlier-edit")
            }"""
            observed["values[field] = value"] = """values[field] = value
            if fixtureObservedReadiness && field == "speed" {
                try trace("fixture_speed_unknown")
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown").asCompletedUnconfirmed
            }"""
            observed["case .disableAll:"] = "case .disableAll:\n            try trace(request.command)\n            try requireLiveRoute()"
            observed["case .restoreSettings:"] = """
        case .restoreSettings:
            if FileManager.default.fileExists(atPath: fixtureDirectory.appendingPathComponent("fixture-intent-cleared").path),
               params["enabled"] == .bool(true) { try trace("stale_restore") }
"""
            observed['values.merge(["power": 1, "speed": 1, "luck": Self.nativeLuck]) { $1 }\n        default:'] = """
            values.merge(["power": 1, "speed": 1, "luck": Self.nativeLuck]) { $1 }
            if FileManager.default.fileExists(atPath: fixtureDirectory.appendingPathComponent("fixture-reset-crash").path) {
                try Data("disabled".utf8).write(to: fixtureDirectory.appendingPathComponent("fixture-intent-cleared"), options: .atomic)
                exit(7)
            }
        default:"""
            # Version 2 keeps its gifts in settings of a newer format, and reads them back.
            second = {'"Add Gold"': '"Add More Gold"', settings: "    private let settings: URL\n" + settings,
                      opening: opening + """
        settings = dataDirectory.appendingPathComponent("settings.json")
        gifts = (try? JSONDecoder().decode([String: Int64].self, from: Data(contentsOf: settings)))?["gifts"] ?? 0""",
                      "gifts += 1": r"""gifts += 2
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{\"schemaVersion\":2,\"gifts\":\(gifts)}".utf8).write(to: settings, options: .atomic)"""}
            builds = {
                "v1": source("v1", "1.0.0", observed | older),
                "v2": source("v2", "2.0.0", observed | second),
                # WorkerBinding embeds backendVersion. Build the changed code
                # at the same declared version, rather than relabel a v2 binary.
                # A development replacement keeps v1's settings format. Only
                # the actual executable behavior changes at the same version.
                "dev-same": source("dev-same", "1.0.0", observed | older | {
                    "gifts += 1": "gifts += 2", '"Add Gold"': '"Add More Gold"'}),
                "other": source("other", "1.0.0", {"reference_pack": "other_pack", "referencePack.": "otherPack.",
                                                        game.name: "mgt-othergame"}),
            }

            def build(name: str) -> None:
                run("build-pack", "--module-dir", builds[name], "--output", packs / name,
                    "--compiler", ROOT / "tests/fixtures/fixture-swiftc")

            with ThreadPoolExecutor(3) as pool:
                list(pool.map(build, ("v1", "v2", "other")))
            # The same compiled v2 Worker, with an explicit local session
            # contract. No additional native or Worker compilation.
            shutil.copytree(packs / "v2", packs / "availability")
            availability = source("availability", "6.0.0", observed | second)
            declaration = availability / "workbench.json"
            workbench = json.loads(declaration.read_bytes())
            workbench["session"].update({
                "connect": {"command": "fixture_connect"},
                "disconnect": {"command": "fixture_disconnect"},
                "observedReadiness": True,
                "localDisconnect": {"command": "fixture_local_disconnect"},
                "localDisableAll": {"command": "fixture_local_disable_all"},
                "localQuit": {"command": "fixture_local_quit"},
                "quit": {"command": "fixture_disconnect"},
            })
            declaration.write_text(json.dumps(workbench), encoding="utf-8")
            shutil.copy2(declaration, packs / "availability/workbench.json")
            variant("availability", availability)
            for name in ("damaged", "incompatible", "broken", "resident", "redeclared", "moved"):
                shutil.copytree(packs / "v2", packs / name)
            shutil.copytree(packs / "other", packs / "taking")
            (packs / "damaged/workbench.json").unlink()
            newer = json.loads((packs / "incompatible/pack.json").read_text(encoding="utf-8"))
            newer["requiredCoreCapabilities"].append("workbench_v99")
            (packs / "incompatible/pack.json").write_text(json.dumps(newer), encoding="utf-8")
            (packs / "broken/worker/reference_pack-worker").write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            variant("broken", source("broken", "3.0.0", {'"Add Gold"': '"Add More Gold"'}))
            # Development uses the ordinary verified pack replacement.
            # The freshly built same-version Worker has different bytes;
            # reuse the existing broken peer for the failed same-version offer.
            shutil.copytree(packs / "broken", packs / "dev-broken")
            variant("dev-broken", source("dev-broken", "1.0.0", {'"Add Gold"': '"Add More Gold"'}))
            run("verify-pack", packs / "dev-broken")
            # Real Worker lifecycle with a new shortcut layout, using the
            # existing broken and working binaries. No new Worker builds.
            for name, base, version in (("broken_shortcuts", "broken", "3.0.0"), ("good_shortcuts", "v2", "5.0.0")):
                shutil.copytree(packs / base, packs / name)
                module = source(name, version, {'"Add Gold"': '"Add More Gold"'})
                declaration_path = module / "workbench.json"
                declaration = json.loads(declaration_path.read_bytes())
                declaration["shortcuts"] = {
                    "storageVersion": 2, "actionPrefix": "shortcut.",
                    "slots": ["enabled", "addGold", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
                    "retired": ["retiredBinding"],
                }
                declaration_path.write_text(json.dumps(declaration), encoding="utf-8")
                shutil.copy2(declaration_path, packs / name / "workbench.json")
                if name == "broken_shortcuts":
                    (packs / name / "worker/reference_pack-worker").write_text("#!/bin/sh\nsleep 1\nexit 1\n", encoding="utf-8")
                variant(name, module)
            (packs / "resident/resident.txt").write_text("in-game code 2", encoding="utf-8")
            variant("resident", source("resident", "4.0.0", {}))
            # Only one journey uses these: both see the same game process.
            for name, version in (("broken_resident", "3.2.0"), ("broken_again", "3.3.0")):
                shutil.copytree(packs / "broken", packs / name)
                (packs / name / "resident.txt").write_text("in-game code 3", encoding="utf-8")
                variant(name, source(name, version, {'"Add Gold"': '"Add More Gold"'}))
            variant("redeclared", source("redeclared", "2.0.1", {}))
            # Takes a while to fail, so another pack can arrive during its trial. Its texts have another prefix.
            (packs / "moved/worker/reference_pack-worker").write_text("#!/bin/sh\nsleep 1\nexit 1\n", encoding="utf-8")
            renamed = source("moved", "3.1.0", {"referencePack.": "movedPack."})
            taking = source("taking", "2.0.0", {"reference_pack": "other_pack", game.name: "mgt-othergame"})
            for name, module in (("moved", renamed), ("taking", taking)):
                for resource in ("workbench.json", *(path.name for path in module.glob("*_pack.*.json"))):
                    shutil.copyfile(module / resource, packs / name / resource)
                variant(name, module)

            harness = tmp / "PackLifecycleJourney"
            shutil.copy2(self.probe, harness)
            shutil.copytree(ROOT / "Resources/Localization", tmp, dirs_exist_ok=True)

            def journey(name: str) -> tuple[str, subprocess.CompletedProcess[str]]:
                home = tmp / name
                home.mkdir()
                env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
                env.pop("MGT_MODULE_RESOURCES_ROOT", None)
                try:
                    return name, subprocess.run([str(harness), name, str(packs), str(game)], cwd=tmp, env=env, text=True,
                                                capture_output=True, timeout=120)
                finally:
                    if name == "changes":
                        # An assertion trap bypasses Swift's defers. Stop only the
                        # target in this test's unique directory.
                        owned = {str(game)}
                        processes = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True)
                        for row in processes.splitlines():
                            fields = row.split(None, 1)
                            if len(fields) == 2 and fields[1] in owned:
                                try:
                                    os.kill(int(fields[0]), signal.SIGKILL)
                                except ProcessLookupError:
                                    pass

            # Cold discovery uses only the original Workers. Build the
            # independent same-version replacement while the target is still
            # absent, then finish both before "changes" can launch the game.
            with ThreadPoolExecutor(3) as pool:
                startup = pool.submit(journey, "startup")
                build("dev-same")
                self.assertNotEqual((packs / "v1/worker/reference_pack-worker").read_bytes(),
                                    (packs / "dev-same/worker/reference_pack-worker").read_bytes())
                run("verify-pack", packs / "dev-same")
                first = startup.result()
                # The four lifecycle Workers have finished compiling. Build the
                # independent signed candidate while the two journeys run.
                if self.overlap_release:
                    type(self).release = pool.submit(self.prepare_declared_release)
                for name, done in (first, *pool.map(journey, ("changes", "recovery"))):
                    with self.subTest(journey=name):
                        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
                        self.assertIn(f"pack_{name}_journey_ok", done.stdout)

    @classmethod
    def prepare_declared_release(cls) -> subprocess.CompletedProcess[str]:
        # A genuine, unregistered pack is built from a temporary copy of
        # the public starter. Add the shared editor fixture to exercise
        # a valid layout that has a required subject and owner on later rows.
        source = cls.declared_source
        shutil.copytree(ROOT / "ContractFixtures/reference_pack", source)
        from fixtures.pack_choice_editor import declaration, worker_instrument
        editor = declaration()
        editor["editor"]["layout"]["rows"] = [
            ["editMode"], ["editSource"], ["editSubject", "editorAcquire", "editorRemove"],
        ]
        for action, command in zip(editor["editor"]["actions"], ["editor_acquire", "editor_remove"]):
            action["action"]["command"] = command
        workbench = source / "workbench.json"
        workbench_plan = json.loads(workbench.read_text())
        workbench_plan["sections"][1]["groups"].append(editor)
        # An old v1 independently delivered Pack may retain the former
        # Workshop declaration. New Core must mount it without surfacing it.
        workbench_plan["management"]["fileTransform"] = {
            "labels": "referencePack.file.", "icon": "workshop",
            "catalog": "status", "export": "set_value",
            "categories": [{"id": "data", "title": "referencePack.gold", "icon": "box"}],
            "ruleIcons": {"count": "chart"},
        }
        # A declared reset is a secondary action on the actual mounted
        # percent card, not a test-only primary button.
        power = next(metric for metric in workbench_plan["sections"][0]["groups"][0]["metrics"]
                     if metric["id"] == "power")
        power["resetTitle"] = "referencePack.resetPower"
        for language, title in (("en", "Restore {0} to Default"), ("zh-CN", "恢复{0}默认值")):
            strings = source / f"reference_pack.{language}.json"
            table = json.loads(strings.read_text())
            table["entries"]["referencePack.resetPower"] = title
            strings.write_text(json.dumps(table, ensure_ascii=False))
        workbench.write_text(json.dumps(workbench_plan))
        commands = source / "commands.json"
        command_plan = json.loads(commands.read_text())
        action_command = next(entry for entry in command_plan if entry["name"] == "set_value")
        command_plan.extend(dict(action_command, name=name) for name in
                            ["editor_acquire", "editor_remove", "editor_advance", "editor_narrow"])
        commands.write_text(json.dumps(command_plan))
        worker = source / "worker/ReferencePackWorker.swift"
        worker.write_text(worker_instrument(worker.read_text()))
        # Exercise the actual independently built and extracted candidate
        # rather than a second compilation just to verify delivery.
        env = {**os.environ, "MGT_BUILD_TOOL": str(cls.build_tool)}
        # The standalone route, unlike build.sh, cannot assume its
        # caller has exported the correct linker SDK environment.
        env.pop("SDKROOT", None)
        return subprocess.run(["bash", str(ROOT / "Tools/prepare_release_artifact.sh"),
                               "pack", str(source), str(cls.candidates)], cwd=ROOT, env=env,
                              check=False, capture_output=True, text=True)

    def test_core_opens_shows_and_drives_a_declared_pack(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-declared-pack-") as td:
            tmp = Path(td)
            build_tool = self.build_tool
            home = tmp / "home"
            modules = home / "Library/Application Support/MacGamingTrainer/Modules"
            pack = modules / "reference"

            source, candidates = self.declared_source, self.candidates
            prepared = self.release.result() if self.release is not None else self.prepare_declared_release()
            self.assertEqual(prepared.returncode, 0,
                             f"Release candidate wrapper failed ({prepared.returncode})\n"
                             f"stdout:\n{prepared.stdout}\nstderr:\n{prepared.stderr}")
            receipt_line = next(line for line in prepared.stdout.splitlines() if line.startswith("MGT_ARTIFACT_RESULT "))
            print(receipt_line)
            receipt = json.loads(receipt_line.removeprefix("MGT_ARTIFACT_RESULT "))
            archive = Path(receipt["archive"])
            self.assertEqual(receipt["id"], "reference_pack")
            self.assertEqual(receipt["version"], json.loads((source / "module.json").read_bytes())["packVersion"])
            self.assertEqual(receipt["bytes"], archive.stat().st_size)
            self.assertEqual(receipt["sha256"], hashlib.sha256(archive.read_bytes()).hexdigest())
            subprocess.run(["shasum", "-a", "256", "-c", archive.name + ".sha256"],
                           cwd=candidates, check=True, capture_output=True)
            extracted = tmp / "extracted-candidate"
            subprocess.run(["ditto", "-x", "-k", str(archive), str(extracted)], check=True)
            pack.parent.mkdir(parents=True)
            (extracted / "reference_pack.pack").rename(pack)

            # Reuse the signed extracted Worker, without another compile or
            # archive, to prove both exact linked version checks fail closed.
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
            for options, expected in [
                (["--linked-sdk", "1.0"], "expected minimum 26.0, SDK 1.0"),
                (["--linked-sdk", sdk, "--minimum-macos", "99.0"], f"expected minimum 99.0, SDK {sdk}"),
            ]:
                with self.subTest(incorrect_build_version=expected):
                    refused = subprocess.run([str(build_tool), "verify-pack", str(pack), "--module-dir", str(source),
                                              *options], cwd=ROOT, capture_output=True, text=True)
                    self.assertNotEqual(refused.returncode, 0, refused.stdout)
                    self.assertIn("Linked SDK/minimum mismatch", refused.stderr)
                    self.assertIn("observed minimum", refused.stderr)
                    self.assertIn(expected, refused.stderr)

            # A hash-consistent but unsigned Worker is not a deliverable pack.
            # Re-seal its file inventory, then demand that extracted ZIP
            # verification reject it without replacing the known-good archive.
            unsigned = tmp / "unsigned.pack"
            shutil.copytree(pack, unsigned)
            manifest = json.loads((unsigned / "pack.json").read_bytes())
            subprocess.run(["codesign", "--remove-signature", str(unsigned / manifest["worker"]["path"])],
                           check=True, capture_output=True)
            emit = [str(build_tool), "emit-pack-manifest", "--manifest", str(source / "module.json"),
                    "--pack-dir", str(unsigned), "--worker", manifest["worker"]["path"]]
            for arch in manifest["worker"]["architectures"]:
                emit += ["--arch", arch]
            subprocess.run(emit, cwd=ROOT, check=True, capture_output=True)
            refused = subprocess.run([str(build_tool), "verify-pack", str(unsigned), "--module-dir", str(source),
                                      "--archive", str(archive), "--linked-sdk", sdk, "--probe-local-worker"],
                                     cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(refused.returncode, 0, refused.stdout)
            self.assertIn("codesign", refused.stderr)
            self.assertEqual(hashlib.sha256(archive.read_bytes()).hexdigest(), receipt["sha256"])
            # Core must refuse a damaged copy and a second folder for the
            # same game without preventing the genuine pack from opening.
            shutil.copytree(pack, modules / "second-copy")
            shutil.copytree(pack, modules / "damaged")
            with (modules / "damaged/workbench.json").open("a") as declaration:
                declaration.write("\n")
            harness = tmp / "DeclaredPackJourney"
            shutil.copy2(self.probe, harness)
            shutil.copytree(ROOT / "Resources/Localization", tmp, dirs_exist_ok=True)
            save = home / "ReferencePack/Saves/Slot1.sav"
            save.parent.mkdir(parents=True)
            save.write_text("name=Hero\ngold=100\n", encoding="utf-8")
            env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
            env.pop("MGT_MODULE_RESOURCES_ROOT", None)
            journey, completion = native_numeric_contract(__file__)
            run = launch_fixture([str(harness), "declared"], journey=journey, budgets=JOURNEY_BUDGETS,
                                 native_completion=completion, cwd=tmp, env=env,
                                 text=True, capture_output=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn(completion, run.stdout.splitlines())



if __name__ == "__main__":
    loader = unittest.TestLoader()
    if len(sys.argv) == 1:
        # Full CI run only. A selected unittest (-k or a method name) builds
        # just the fixtures it needs, without depending on another test.
        PackRootResolutionTests.overlap_release = True
        declared = PackRootResolutionTests.test_core_opens_shows_and_drives_a_declared_pack.__name__
        loader.sortTestMethodsUsing = lambda left, right: (left == declared) - (right == declared)
    unittest.main(verbosity=2, testLoader=loader)
