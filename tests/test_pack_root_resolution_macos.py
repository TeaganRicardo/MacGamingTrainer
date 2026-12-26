# mgt-test: macos
"""End-to-end Core-only test building and loading a signed standalone pack outside any .app bundle."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from build_support_fixture import compile_build_tool
from swift_fixture_layout import ROOT, SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture


def configure_resource_fixture(source: Path) -> None:
    """An actual Worker with typed item addresses and independently versioned live catalog."""
    plan_file = source / "workbench.json"
    plan = json.loads(plan_file.read_bytes())
    editors = [
        {"id": "resources", "title": "referencePack.gold", "icon": "chest", "catalog": "resources.json",
         "count": {"minimum": 0, "maximum": 9999}, "action": {"command": "set_resource", "valueParam": "value"},
         "lock": {"command": "lock_resource", "valueParam": "locked"}, "refresh": {"command": "read_static"}},
        {"id": "dynamicResources", "title": "referencePack.gifts", "icon": "crystal",
         "initialItem": "runtime", "count": {"minimum": 0, "maximum": 9999},
         "action": {"command": "set_resource", "valueParam": "value"}, "refresh": {"command": "read_dynamic"}},
    ]
    plan["sections"][0]["groups"] += [{"kind": "resourceEditor", "editor": editor} for editor in editors]
    plan_file.write_text(json.dumps(plan), encoding="utf-8")
    module_path = source / "module.json"
    module = json.loads(module_path.read_bytes())
    module["appResources"].append({"source": "resources.json", "destination": "resources.json"})
    module_path.write_text(json.dumps(module), encoding="utf-8")
    catalog = {"groups": [{"id": "currency", "names": {"en": "Currency", "zh-CN": "货币"}},
                          {"id": "other", "names": {"en": "Other", "zh-CN": "其他"}}],
               "items": [
                   {"id": "currency/101", "group": "currency", "names": {"en": "Coins", "zh-CN": "金币"},
                    "params": {"store": "currency", "item": 101}},
                   {"id": "other/201", "group": "other", "names": {"en": "Shell", "zh-CN": "贝壳"},
                    "params": {"store": "other", "item": 201},
                    "descriptions": {"en": "A shell", "zh-CN": "一个贝壳"}},
                   {"id": "other/202", "group": "other", "names": {"en": "Unknown", "zh-CN": "未知"},
                    "params": {"store": "other", "item": 202}},
               ]}
    (source / "resources.json").write_text(json.dumps(catalog), encoding="utf-8")
    commands_path = source / "commands.json"
    commands = json.loads(commands_path.read_bytes())
    for name, template in [("read_static", "status"), ("read_dynamic", "status"), ("advance_resource", "status"),
                           ("set_resource", "set_gold"), ("lock_resource", "set_gold")]:
        commands.append({**next(row for row in commands if row["name"] == template), "name": name})
    commands_path.write_text(json.dumps(commands), encoding="utf-8")
    worker_path = source / "worker/ReferencePackWorker.swift"
    code = worker_path.read_text(encoding="utf-8")
    for old, new in [
        ("    private var enabled = false", """    private var resourceCounts: [String: Int64] = ["currency/101": 7, "other/201": 0]
    private var resourceLocks: Set<String> = []
    private var staticReady = false
    private var dynamicReady = false
    private var emitDynamicCatalog = false
    private var resourceVersion: Int64 = 1
    private var resourceOffset: Int64 = 0
    private var dynamicCount: Int64 = 3
    private var failDynamicRead = false
    private var resourceCollision = false

    private var resourceOwner: BackendFields { ["save": .string("fixture"), "revision": .integer(resourceVersion)] }

    private var resourceControls: [String: WorkbenchState.Control] {
        let observed = staticReady ? resourceCounts.mapValues {
            WorkbenchState.ResourceItem(value: .integer($0))
        } : [:]
        var items = observed
        for key in items.keys {
            items[key]!.locked = resourceLocks.contains(key)
            if resourceCollision && key == "other/201" { items[key]!.binding = ["item": .integer(201)] }
        }
        let group: BackendValue = .object(["id": .string("runtime"), "names": .object(["en": .string("Runtime"), "zh-CN": .string("运行时")])])
        let item: BackendValue = .object(["id": .string("runtime"), "group": .string("runtime"),
            "names": .object(["en": .string("Runtime Item"), "zh-CN": .string("运行时物品")]),
            "params": .object(["store": .string("runtime"), "item": .integer(300 + resourceVersion + resourceOffset)])])
        let dynamicCatalog: BackendValue = .object(["groups": .array([group]), "items": .array([item])])
        return [
            "resources": .init(binding: resourceOwner, resource: .init(items: items, refreshNeeded: !staticReady)),
            "dynamicResources": .init(binding: resourceOwner, resource: .init(catalogVersion: "v\\(resourceVersion)",
                catalog: emitDynamicCatalog ? dynamicCatalog : nil,
                items: dynamicReady ? ["runtime": .init(value: .integer(dynamicCount))] : [:], refreshNeeded: !dynamicReady)),
        ]
    }

    private var enabled = false"""),
        ("    init(dataDirectory: URL) throws {", """    init(dataDirectory: URL) throws {
        if let text = try? String(contentsOf: dataDirectory.appendingPathComponent("resource-replacement"), encoding: .utf8),
           let version = Int64(text) {
            resourceVersion = version
            resourceOffset = 1000
            dynamicReady = true
            failDynamicRead = true
        }"""),
        ("        for (id, value) in values {", "        controls.merge(resourceControls) { $1 }\n        for (id, value) in values {"),
        ("        switch command {\n", "        emitDynamicCatalog = false\n        switch command {\n"),
        ("        case .setEnabled:\n", """        case .readStatic: staticReady = true
        case .readDynamic:
            if failDynamicRead {
                failDynamicRead = false
                throw WorkerFailure.invalid("resource read failed")
            }
            dynamicReady = true
            emitDynamicCatalog = true
        case .advanceResource:
            resourceVersion += 1
            dynamicReady = false
            failDynamicRead = params["mode"] == .string("fail")
            resourceCollision = params["mode"] == .string("collision")
            dynamicCount = 3
        case .setResource, .lockResource:
            guard params["save"] == resourceOwner["save"], params["revision"] == resourceOwner["revision"],
                  case .string(let store)? = params["store"], case .integer(let item)? = params["item"] else {
                throw WorkerFailure.invalid("resource owner or address changed")
            }
            if store == "runtime" {
                guard dynamicReady, item == 300 + resourceVersion + resourceOffset, command == .setResource else {
                    throw WorkerFailure.invalid("wrong dynamic item")
                }
                dynamicCount = try integer(params["value"], in: 0...9999)
            } else {
                let address = "\\(store)/\\(item)"
                guard staticReady, resourceCounts[address] != nil else { throw WorkerFailure.invalid("wrong static item") }
                if command == .lockResource {
                    guard case .bool(let locked)? = params["locked"] else { throw WorkerFailure.invalid("lock must be boolean") }
                    if locked { resourceLocks.insert(address) } else { resourceLocks.remove(address) }
                } else { resourceCounts[address] = try integer(params["value"], in: 0...9999) }
            }
        case .setEnabled:
"""),
    ]:
        if code.count(old) != 1:
            raise AssertionError(f"resource fixture anchor not unique: {old}")
        code = code.replace(old, new)
    worker_path.write_text(code, encoding="utf-8")


HARNESS_SWIFT = r'''
import AppKit
import Foundation
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

@MainActor
private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

@main
struct CoreOnlyStandalonePackHarness {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else {
            fail("Expected <valid-pack-dir> <tampered-pack-dir>")
        }
        let validPackURL = URL(fileURLWithPath: args[1], isDirectory: true)
        let tamperedPackURL = URL(fileURLWithPath: args[2], isDirectory: true)

        // 1. Tampered standalone pack must fail closed before launching any Worker.
        do {
            _ = try GamePackLocation.loadStandalonePack(at: tamperedPackURL)
            fail("Tampered standalone pack unexpectedly validated")
        } catch let error as GamePackValidationError {
            switch error {
            case .fileHashMismatch, .fileSizeMismatch:
                break
            default:
                fail("Unexpected validation error for tampered pack: \(error)")
            }
        }

        // 2. Valid standalone pack loads location, strings, presentation icon, descriptor, and commands.
        let location = try GamePackLocation.loadStandalonePack(at: validPackURL)
        let descriptor = try location.makeDescriptor()
        let admissionTable = try location.makeCommandAdmissionTable()
        guard descriptor.id == "reference_fixture", descriptor.swiftWorker,
              admissionTable.rule(for: "set_gold")?.requiresTrustedTarget == true else {
            fail("Unexpected descriptor from standalone pack: \(descriptor)")
        }

        let strings = TrainerModuleStringTable(packLocation: location)
        guard strings.string("referenceFixture.metric.gold", language: .en) == "Gold",
              strings.string("referenceFixture.metric.gold", language: .zhCN) == "金币" else {
            fail("Standalone pack string table did not resolve expected entries")
        }

        let presentation = TrainerGamePresentation(packLocation: location)
        guard presentation.sidebarIcon(displayScale: 1) != nil else {
            fail("Standalone pack sidebar icon failed to load via GamePackLocation")
        }

        // 3. Start TrainerBackendSession directly from packLocation with no .app bundle.
        let session = try TrainerBackendSession(packLocation: location)
        guard session.hasTargetOwnership else {
            fail("Standalone session did not acquire its manifest target")
        }
        let nonOwner = try TrainerBackendSession(packLocation: location)
        guard !nonOwner.hasTargetOwnership else {
            fail("Second standalone session acquired the same manifest target")
        }
        var occupiedFailure: BackendFailure?
        var occupiedDone: Bool?
        nonOwner.send("set_enabled", params: ["value": true], connected: false,
                      operation: "occupied", requiresTrustedTarget: false, requiresTargetOwnership: false,
                      failed: { occupiedFailure = $0 }, completion: { occupiedDone = $0 })
        guard occupiedDone == false, occupiedFailure?.code == "target_ownership_unavailable" else {
            fail("Raw shared API bypassed manifest target ownership")
        }

        var logs: [String] = []
        let staleDescriptor = GameModuleDescriptor(
            id: descriptor.id, displayName: descriptor.displayName,
            targetProcessName: "Wrong Target", targetBundleIdentifier: "com.example.wrong-target",
            expectedHostProtocolRange: descriptor.expectedHostProtocolRange,
            expectedModuleProtocolVersion: descriptor.requiredModuleProtocolVersion,
            swiftWorker: true, supportsSaveManagement: true
        )
        do {
            try session.start(descriptor: staleDescriptor, applyPayload: { _ in }, resetGameState: {}, log: { _ in })
            fail("Wrong target descriptor for the same game ID was accepted")
        } catch let error as GamePackValidationError {
            guard case .invalidField = error, !session.isStarted else {
                fail("Unexpected mismatched descriptor failure: \(error)")
            }
        }
        try session.start(
            descriptor: descriptor,
            applyPayload: { _ in },
            resetGameState: {},
            log: { logs.append($0) }
        )

        var statusDone: Bool?
        session.send(
            commandName: "status",
            connected: false,
            operation: "status",
            completion: { statusDone = $0 }
        )
        guard waitUntil(6.0, { statusDone != nil }), statusDone == true else {
            fail("status command failed: logs=\(logs)")
        }

        // Undeclared command must fail closed without reaching the Worker.
        var undeclaredStarted = false
        var undeclaredFailure: BackendFailure?
        var undeclaredDone: Bool?
        session.send(
            commandName: "undeclared_pack_command",
            connected: true,
            operation: "undeclared",
            started: { undeclaredStarted = true },
            failed: { undeclaredFailure = $0 },
            completion: { undeclaredDone = $0 }
        )
        guard undeclaredDone == false, !undeclaredStarted, undeclaredFailure?.code == "invalid_request" else {
            fail("Undeclared command was not refused fail-closed")
        }

        // A caller may not replace the active pack's admission table with stale
        // or weaker rules for the same command name.
        let staleTable = try TrainerCommandAdmissionTable(packCommands: [
            TrainerCommandRule(name: "set_gold", timeoutSeconds: 6, requiresTrustedTarget: false,
                               requiresTargetOwnership: false, supportsOfflineIntent: false)
        ])
        var staleStarted = false
        var staleFailure: BackendFailure?
        var staleDone: Bool?
        session.send(commandName: "set_gold", using: staleTable, connected: true,
                     params: ["value": 55], operation: "stale admission",
                     started: { staleStarted = true }, failed: { staleFailure = $0 },
                     completion: { staleDone = $0 })
        guard staleDone == false, !staleStarted, staleFailure?.code == "invalid_request" else {
            fail("Stale external admission table replaced the manifest's rules")
        }

        var connectDone: Bool?
        session.send(
            commandName: "connect",
            connected: true,
            operation: "connect",
            completion: { connectDone = $0 }
        )
        guard waitUntil(6.0, { connectDone != nil }), connectDone == true else {
            fail("connect failed: logs=\(logs)")
        }

        var goldReply: BackendReply?
        var goldDone: Bool?
        session.send(
            commandName: "set_gold",
            connected: true,
            params: ["value": 99],
            operation: "set_gold",
            reply: { goldReply = $0 },
            completion: { goldDone = $0 }
        )
        guard waitUntil(6.0, { goldDone != nil }), goldDone == true else {
            fail("set_gold failed: logs=\(logs)")
        }
        let observedGold = (goldReply?.result?["gold"] as? Int) ?? (goldReply?.state?["gold"] as? Int)
        guard observedGold == 99 else {
            fail("Expected gold == 99, got \(String(describing: goldReply?.result)) / \(String(describing: goldReply?.state))")
        }

        var editorReply: BackendReply?
        var editorDone: Bool?
        session.send(
            commandName: "save_editor_open",
            connected: true,
            params: ["source": ["rootId": "main", "relativePath": "Slot1.json"], "language": "zh-CN"],
            operation: "save_editor_open",
            reply: { editorReply = $0 },
            completion: { editorDone = $0 }
        )
        guard waitUntil(6.0, { editorDone != nil }), editorDone == true else {
            fail("save_editor_open failed: logs=\(logs)")
        }
        let domains = editorReply?.result?["domains"] as? [[String: Any]]
        guard domains?.first?["id"] as? String == "inventory",
              domains?.first?["title"] as? String == "物品栏" else {
            fail("Worker did not resolve pack localization for save_editor_open: \(String(describing: editorReply?.result))")
        }

        // A trusted command can't bypass the restart fence by using the raw
        // shared Host API's weaker legacy flags. Pack admission stays bound.
        session.requireTargetRestart()
        var fencedFailure: BackendFailure?
        var fencedDone: Bool?
        session.send("set_enabled", params: ["value": true], operation: "fenced", requiresTrustedTarget: false,
                     failed: { fencedFailure = $0 }, completion: { fencedDone = $0 })
        guard fencedDone == false, fencedFailure?.code == "backend_cancelled" else {
            fail("Raw shared API bypassed the manifest's target trust")
        }
        session.stop()
        _ = waitUntil(2.0) { !session.isStarted }
        print("core_only_standalone_pack_resolution_ok")
    }
}
'''


CORE_MODULE = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)


class PackRootResolutionTests(unittest.TestCase):
    def test_packs_install_update_wait_and_roll_back_in_a_running_core(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-lifecycle-") as td:
            tmp = Path(td).resolve()
            tool = compile_build_tool(tmp / "mgt-build-tool")
            packs = tmp / "packs"
            # Found by path, like a Steam game without a bundle. Its name must fit the kernel's 15 characters.
            game = tmp / "game/mgt-refgame"
            game.parent.mkdir()
            subprocess.run(["xcrun", "clang", "-x", "c", "-", "-o", str(game)], check=True, text=True,
                           input="#include <unistd.h>\nint main(void) { return (int)sleep(120); }\n")
            launched = game.with_name("mgt-launched")
            shutil.copy2(game, launched)

            def source(name: str, version: str, changes: dict[str, str]) -> Path:
                module = tmp / "sources" / name
                shutil.copytree(ROOT / "ContractFixtures/reference_pack", module)
                (module / "resident.txt").write_text("in-game code 1", encoding="utf-8")
                raw = json.loads((module / "module.json").read_text(encoding="utf-8"))
                raw["packVersion"] = version
                raw["targetApplication"] = {"processName": game.name, "executablePathSuffix": "game/" + game.name}
                raw["appResources"].append({"source": "resident.txt", "destination": "resident.txt"})
                raw["hostCapabilities"]["residentResources"] = ["resident.txt"]
                (module / "module.json").write_text(json.dumps(raw), encoding="utf-8")
                for file in [path for path in module.rglob("*") if path.is_file()]:
                    text = file.read_text(encoding="utf-8")
                    for before, after in changes.items():
                        text = text.replace(before, after)
                    file.write_text(text, encoding="utf-8")
                    file.rename(file.with_name(file.name.replace("reference_pack", changes.get("reference_pack", "reference_pack"))))
                return module

            def run(*args: object) -> None:
                done = subprocess.run([str(tool), *map(str, args)], cwd=ROOT, capture_output=True, text=True)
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
            for text in (set_gold, opening, live_set, "connected: false", "gifts += 1"):
                self.assertEqual(worker.count(text), 1, text)
            observed = {
                "connected: false": "connected: enabled",
                live_set: 'case .liveSet: enabled = params["value"] == .bool(true)',
                set_gold: set_gold + "\n            if gold == 13 { exit(3) }\n            if gold == 14 { Thread.sleep(forTimeInterval: 1.5) }",
            }
            older = {opening: opening + """
                let settings = try? String(contentsOf: dataDirectory.appendingPathComponent("settings.json"), encoding: .utf8)
                if settings?.contains("\\"schemaVersion\\":2") == true { throw WorkerFailure("newer_settings", "referencePack.error.changed") }"""}
            second = {"gifts += 1": "gifts += 2", '"Add Gold"': '"Add More Gold"'}
            # Another game, which its Worker starts and connects to. It counts the starts as gifts and has no Save Editor.
            def rule(name: str, trusted: bool) -> str:
                return json.dumps({"name": name, "timeoutSeconds": 6.0, "requiresTrustedTarget": trusted,
                                   "supportsOfflineIntent": False, "requiresTargetOwnership": True})
            launching = {
                "private var gifts": "private let directory: URL\n    private var process: Process?\n    private var live = false\n    private var gifts",
                opening: opening + "\n        directory = dataDirectory",
                "        let params = request.params\n": """        let params = request.params
        let journal = directory.appendingPathComponent("commands.log")
        let earlier = (try? String(contentsOf: journal, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (earlier + request.command + "\\n").write(to: journal, atomically: true, encoding: .utf8)
""",
                "connected: false": "connected: live && process?.isRunning == true",
                "        case .disableAll:\n": f"""        case .launchGame:
            let started = Process()
            started.executableURL = URL(fileURLWithPath: {json.dumps(str(launched))})
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent("late").path) {{ try started.run() }}
            process = started
            live = false
            gifts += 1
        case .connect: live = true
        case .disconnect: live = false
        case .disableAll:\n""",
                '"disableAll": {"command": "disable_all"}': '"disableAll": {"command": "disable_all"}, "launch": {"command": "launch_game"}, '
                                                            '"connect": {"command": "connect"}, "disconnect": {"command": "disconnect"}',
                ',\n    "saveEditor": {"icons": {"purse": "coin"}}': "",
                '  {"name": "diagnostics"': f'  {rule("launch_game", False)},\n  {rule("connect", True)},\n'
                                           f'  {rule("disconnect", True)},\n  {{"name": "diagnostics"',
            }
            declared = "".join(path.read_text(encoding="utf-8") for path in (ROOT / "ContractFixtures/reference_pack").glob("*.json"))
            for text in launching:
                self.assertEqual((worker + declared).count(text), 1, text)
            builds = {
                "v1": source("v1", "1.0.0", observed | older),
                "v2": source("v2", "2.0.0", observed | second),
                "other": source("other", "1.0.0", launching | {"reference_pack": "other_pack", "referencePack.": "otherPack.",
                                                               game.name: "mgt-othergame"}),
            }
            with ThreadPoolExecutor(3) as pool:
                list(pool.map(lambda item: run("build-pack", "--module-dir", item[1], "--output", packs / item[0]), builds.items()))
            for name in ("damaged", "broken", "resident", "redeclared", "moved"):
                shutil.copytree(packs / "v2", packs / name)
            for name in ("taking", "launching", "relaunching"):
                shutil.copytree(packs / "other", packs / name)
            # The other journeys must not see the game that one of them starts.
            for name, version in (("launching", "1.0.0"), ("relaunching", "2.0.0")):
                variant(name, source(name, version, launching | {
                    "reference_pack": "other_pack", "referencePack.": "otherPack.", game.name: launched.name}))
            (packs / "damaged/workbench.json").unlink()
            (packs / "broken/worker/reference_pack-worker").write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            variant("broken", source("broken", "3.0.0", {'"Add Gold"': '"Add More Gold"'}))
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
            build_offline_fixture(
                "pack_lifecycle_core_only", modules=[CORE_MODULE],
                support_flags=("-parse-as-library", "-swift-version", "5"),
                harness_sources=[ROOT / "tests/fixtures/swift/PackLifecycleJourney.swift",
                                 ROOT / "tests/fixtures/swift/InMemoryDefaults.swift"],
                output=harness, swiftc=shutil.which("swiftc"), cwd=ROOT,
            )
            def journey(name: str) -> tuple[str, subprocess.CompletedProcess[str]]:
                home = tmp / name
                home.mkdir()
                env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
                env.pop("MGT_MODULE_RESOURCES_ROOT", None)
                return name, subprocess.run([str(harness), name, str(packs), str(game)], cwd=tmp, env=env, text=True,
                                            capture_output=True, timeout=120)

            with ThreadPoolExecutor(3) as pool:
                for name, done in pool.map(journey, ("changes", "recovery", "launch")):
                    with self.subTest(journey=name):
                        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
                        self.assertIn(f"pack_{name}_journey_ok", done.stdout)

    def test_core_opens_shows_and_drives_a_declared_pack(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-declared-pack-") as td:
            tmp = Path(td)
            build_tool = compile_build_tool(tmp / "mgt-build-tool")
            home = tmp / "home"
            modules = home / "Library/Application Support/MacGamingTrainer/Modules"
            pack = modules / "reference"

            def build(module: Path, output: Path) -> None:
                subprocess.run([str(build_tool), "build-pack", "--module-dir", str(module), "--output", str(output)],
                               cwd=ROOT, check=True, capture_output=True, text=True)

            # One deliberately defective reply comes from the real fixture
            # Worker, not a fabricated callback into the model.
            source = tmp / "reference_pack"
            shutil.copytree(ROOT / "ContractFixtures/reference_pack", source)
            worker = source / "worker/ReferencePackWorker.swift"
            original_worker = worker.read_text(encoding="utf-8")
            assignment = '            gold = try integer(params["value"], in: 0...Self.goldLimit)'
            self.assertEqual(original_worker.count(assignment), 1)
            instrumented = original_worker.replace(
                assignment, assignment + '\n            if gold == 9998 { return TypedWorkerReply(body: ["accepted": true], target: .independent) }'
            )
            # The ordinary pack remains minimal. This copy exercises the
            # declaration's supported editable-real path via a real receipt.
            for ordinary, real in [
                ("private var gifts: Int64 = 0", "private var gifts: Double = 0"),
                ('"gifts": .init(value: .integer(gifts))', '"gifts": .init(value: .real(gifts))'),
                ("        case .disableAll:\n", """        case .setGifts:
            switch request.params["value"] {
            case .integer(let value): gifts = Double(value)
            case .real(let value): gifts = value
            default: throw WorkerFailure.invalid("value must be numeric")
            }
        case .disableAll:\n"""),
            ]:
                self.assertEqual(instrumented.count(ordinary), 1)
                instrumented = instrumented.replace(ordinary, real)
            # A Worker can name a damaged save that its pack has no commands to replace.
            editor = "return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse"
            self.assertEqual(instrumented.count(editor), 1)
            instrumented = instrumented.replace(editor, """var reply = try saves.dispatch(request.command, params: request.moduleParameters())
            if request.command == "save_editor_inventory" { reply["recoveryTargets"] = [["rootId": "main", "relativePath": "Slot2.sav"]] }
            return WorkerReply(reply).wireResponse""")
            # Track commands that actually reached this Worker, not just the
            # Host's busy flag. The fixture lives in an isolated temporary home.
            for original, traced in [
                ("    private let profiles: ReferencePackProfiles",
                 "    private let commandTrace: URL\n    private let profiles: ReferencePackProfiles"),
                ("    init(dataDirectory: URL) throws {", """    init(dataDirectory: URL) throws {
        commandTrace = dataDirectory.appendingPathComponent("admission-commands.txt")
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: commandTrace.path) { try Data().write(to: commandTrace) }"""),
                ("    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {", """    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        let trace = try FileHandle(forWritingTo: commandTrace)
        defer { try? trace.close() }
        _ = try trace.seekToEnd()
        try trace.write(contentsOf: Data((request.command + "\\n").utf8))"""),
            ]:
                self.assertEqual(instrumented.count(original), 1)
                instrumented = instrumented.replace(original, traced)
            worker.write_text(instrumented, encoding="utf-8")
            declared_workbench = source / "workbench.json"
            plan = json.loads(declared_workbench.read_bytes())
            gifts = plan["sections"][0]["groups"][0]["metrics"][1]
            self.assertEqual(gifts["id"], "gifts")
            gifts["edit"] = {"count": {"minimum": 0, "maximum": 9999, "whole": False},
                             "action": {"command": "set_gifts", "valueParam": "value"}}
            declared_workbench.write_text(json.dumps(plan), encoding="utf-8")
            commands = source / "commands.json"
            rows = json.loads(commands.read_bytes())
            rows.append({**next(row for row in rows if row["name"] == "set_gold"), "name": "set_gifts"})
            # The shared profile and Save editor paths must use the same
            # detached intent as the pack page. A trusted-only stage remains refused.
            for row in rows:
                if row["name"] in ("list_profiles", "diagnostics", "manage_newer_profile", "save_editor_inventory",
                                   "save_editor_open", "save_editor_query", "save_editor_close"):
                    row.update(requiresTrustedTarget=True, supportsOfflineIntent=True, requiresTargetOwnership=True)
                if row["name"] in ("load_profile", "save_editor_stage"):
                    row.update(requiresTrustedTarget=True, supportsOfflineIntent=False, requiresTargetOwnership=True)
            # Offer the same bounded offline tool under another ID and vocabulary.
            for name in ["fixture_file_catalog", "fixture_file_export"]:
                rows.append({**next(row for row in rows if row["name"] == "status"), "name": name})
            commands.write_text(json.dumps(rows), encoding="utf-8")
            plan["management"]["fileTransform"] = {
                "labels": "referencePack.file.", "icon": "workshop", "catalog": "fixture_file_catalog", "export": "fixture_file_export",
                "categories": [{"id": "data", "title": "referencePack.section.equipment", "icon": "box"}], "ruleIcons": {"count": "chart"},
            }
            declared_workbench.write_text(json.dumps(plan), encoding="utf-8")
            worker.write_text(worker.read_text(encoding="utf-8").replace("case .status: break", """case .fixtureFileCatalog, .fixtureFileExport:
            guard case .string(let path)? = params["source"],
                  let value = Int(try String(contentsOfFile: path, encoding: .utf8)) else { throw WorkerFailure.invalid("unreadable source") }
            if command == .fixtureFileExport {
                guard case .string(let destination)? = params["destination"], case .object(let changes)? = params["changes"],
                      case .integer(let next)? = changes["count"] else { throw WorkerFailure.invalid("missing changes") }
                let out = URL(fileURLWithPath: destination).appendingPathComponent("fixture-export", isDirectory: true)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
                try String(next).write(to: out.appendingPathComponent("count"), atomically: true, encoding: .utf8)
                return WorkerReply(["sourcePath": path, "folder": out.path, "changed": ["count": 1]]).wireResponse
            }
            if case .object(let changes)? = params["preview"], case .integer(let next)? = changes["count"] {
                return WorkerReply(["sourcePath": path, "changed": ["count": 1],
                                   "examples": ["count": ["before": String(value), "after": String(next)]]]).wireResponse
            }
            let echoed = value == 91 ? path + "-other" : path
            return WorkerReply(["sourcePath": echoed, "rules": [["id": "count", "titleKey": "referencePack.gold", "category": "data",
                               "kind": "integer", "minimum": 0, "maximum": 100, "value": value]]]).wireResponse
        case .status: break"""), encoding="utf-8")
            configure_resource_fixture(source)
            build(source, pack)
            other = tmp / "second_pack"
            shutil.copytree(source, other)
            for file in [path for path in other.rglob("*") if path.is_file()]:
                file.write_text(file.read_text(encoding="utf-8").replace("reference_pack", "second_pack"), encoding="utf-8")
                file.rename(file.with_name(file.name.replace("reference_pack", "second_pack")))
            build(other, modules / "same-keys")
            shutil.copytree(pack, modules / "second-copy")
            shutil.copytree(pack, modules / "damaged")
            with (modules / "damaged/workbench.json").open("a") as declaration:
                declaration.write("\n")
            for folder, name, original, replacement in [
                ("invalid-workbench-version", "workbench.json", '"workbenchVersion": 1', '"workbenchVersion": 1e0'),
                ("invalid-locale-version", "reference_pack.en.json", '"schemaVersion": 1', '"schemaVersion": null'),
                ("duplicate-locale-key", "reference_pack.en.json", '"referencePack.gold": "Gold"',
                 r'"referencePack.gold": "Gold", "referencePack.\u0067old": "Wrong"'),
            ]:
                damaged = modules / folder
                shutil.copytree(pack, damaged)
                path = damaged / name
                payload = path.read_text(encoding="utf-8").replace(original, replacement, 1).encode("utf-8")
                self.assertNotEqual(payload, path.read_bytes())
                path.write_bytes(payload)
                manifest = damaged / "pack.json"
                plan = json.loads(manifest.read_bytes())
                record = next(file for file in plan["files"] if file["path"] == name)
                record.update(bytes=len(payload), sha256=hashlib.sha256(payload).hexdigest())
                manifest.write_text(json.dumps(plan), encoding="utf-8")
            harness = tmp / "DeclaredPackJourney"
            build_offline_fixture(
                "declared_pack_core_only",
                modules=[CORE_MODULE],
                support_flags=("-parse-as-library", "-swift-version", "5"),
                harness_sources=[ROOT / "tests/fixtures/swift/DeclaredPackJourney.swift",
                                 ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                                 ROOT / "tests/fixtures/swift/InMemoryDefaults.swift"],
                output=harness,
                swiftc=shutil.which("swiftc"),
                cwd=ROOT,
            )
            save = home / "ReferencePack/Saves/Slot1.sav"
            save.parent.mkdir(parents=True)
            save.write_text("name=Hero\ngold=100\n", encoding="utf-8")
            env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
            env.pop("MGT_MODULE_RESOURCES_ROOT", None)
            run = subprocess.run([str(harness)], cwd=tmp, env=env, text=True, capture_output=True, timeout=60)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("declared_pack_journey_ok", run.stdout)

    def test_build_and_load_standalone_reference_pack_in_core_only_host(self) -> None:
        if sys.platform != "darwin":
            self.skipTest("macOS-only standalone codesign and AppKit presentation check")

        swiftc = shutil.which("swiftc")
        if not swiftc:
            self.fail("swiftc required")

        with tempfile.TemporaryDirectory(prefix="mgt-f7-standalone-") as td:
            tmp = Path(td)
            build_tool = compile_build_tool(tmp / "mgt-build-tool")

            pack_dir = tmp / "packs/reference_fixture.pack"
            built = subprocess.run(
                [
                    str(build_tool),
                    "build-pack",
                    "--module-dir",
                    str(ROOT / "ContractFixtures/reference_module"),
                    "--output",
                    str(pack_dir),
                    "--compiler",
                    swiftc,
                ],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            summary = json.loads(built.stdout)
            self.assertEqual(summary["id"], "reference_fixture")
            self.assertEqual(summary["packSchemaVersion"], 1)

            verified = subprocess.run(
                [str(build_tool), "verify-pack", str(pack_dir)],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(json.loads(verified.stdout)["id"], "reference_fixture")

            worker = pack_dir / "worker/reference_fixture-worker"
            subprocess.run(
                ["codesign", "--verify", "--strict", "--all-architectures", str(worker)],
                check=True,
                capture_output=True,
                text=True,
            )
            display = subprocess.run(
                ["codesign", "--display", "--verbose=2", str(worker)],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn(
                "Identifier=com.gao.macgamingtrainer.reference-fixture.reference_fixture-worker",
                display.stderr,
            )

            # Stage a tampered copy to prove Core refuses it before starting any Worker.
            tampered_pack = tmp / "packs/tampered.pack"
            shutil.copytree(pack_dir, tampered_pack)
            (tampered_pack / "commands.json").write_bytes((tampered_pack / "commands.json").read_bytes() + b"\n")

            # Build a Core-only Swift host binary (zero game modules compiled in).
            harness_source = tmp / "CoreOnlyHarness.swift"
            harness_source.write_text(HARNESS_SWIFT, encoding="utf-8")
            harness_bin = tmp / "CoreOnlyHarness"
            build_offline_fixture(
                "pack_root_resolution_core_only",
                modules=[CORE_MODULE],
                support_flags=("-parse-as-library", "-swift-version", "5"),
                harness_sources=[harness_source],
                output=harness_bin,
                swiftc=swiftc,
                cwd=ROOT,
            )

            home = tmp / "isolated-home"
            save_dir = home / "ReferenceFixture/Saves"
            save_dir.mkdir(parents=True)
            (save_dir / "Slot1.json").write_text('{"formatVersion":1,"gold":99}\n', encoding="utf-8")

            env = os.environ.copy()
            env["HOME"] = str(home)
            env["CFFIXED_USER_HOME"] = str(home)
            env.pop("MGT_MODULE_RESOURCES_ROOT", None)

            run_proc = subprocess.run(
                [str(harness_bin), str(pack_dir), str(tampered_pack)],
                cwd=tmp,
                env=env,
                text=True,
                capture_output=True,
                timeout=30,
            )
            self.assertEqual(run_proc.returncode, 0, run_proc.stdout + run_proc.stderr)
            self.assertIn("core_only_standalone_pack_resolution_ok", run_proc.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
