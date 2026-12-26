# mgt-test: macos
"""End-to-end Core-only test building and loading a signed standalone pack outside any .app bundle."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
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
    private var resourceSaveOwner = "fixture"
    private var emitResourceRefusal = false
    private var independentResourceRefusal = false
    private var resourceUnbound = false
    private var resourceLocksReported = true
    private var unknownCompactResource = false

    private var resourceOwner: BackendFields { ["save": .string(resourceSaveOwner), "revision": .integer(resourceVersion)] }

    func stateForError() -> WorkerErrorObservation? {
        if let committedProfileFailure {
            self.committedProfileFailure = nil
            return committedProfileFailure
        }
        guard emitResourceRefusal else { return nil }
        emitResourceRefusal = false
        let value = try! JSONDecoder().decode(BackendFields.self, from: JSONEncoder().encode(workbench))
        let target: BackendTargetScope = independentResourceRefusal ? .independent : .observation
        independentResourceRefusal = false
        return WorkerErrorObservation(fields: ["workbench": .object(value)], target: target)
    }

    private var resourceControls: [String: WorkbenchState.Control] {
        let observed = staticReady ? resourceCounts.mapValues {
            WorkbenchState.ResourceItem(value: .integer($0))
        } : [:]
        var items = observed
        for key in items.keys {
            items[key]!.locked = resourceLocksReported ? resourceLocks.contains(key) : nil
            if resourceCollision && key == "other/201" { items[key]!.binding = ["item": .integer(201)] }
        }
        let group: BackendValue = .object(["id": .string("runtime"), "names": .object(["en": .string("Runtime"), "zh-CN": .string("运行时")])])
        let item: BackendValue = .object(["id": .string("runtime"), "group": .string("runtime"),
            "names": .object(["en": .string("Runtime Item"), "zh-CN": .string("运行时物品")]),
            "params": .object(["store": .string("runtime"), "item": .integer(300 + resourceVersion + resourceOffset)])])
        let dynamicCatalog: BackendValue = .object(["groups": .array([group]), "items": .array([item])])
        return [
            "resources": .init(binding: resourceOwner, resource: .init(items: items, refreshNeeded: !staticReady)),
            "dynamicResources": .init(binding: resourceUnbound ? nil : resourceOwner, resource: .init(catalogVersion: "v\\(resourceVersion)",
                catalog: emitDynamicCatalog ? dynamicCatalog : nil,
                items: dynamicReady ? [unknownCompactResource ? "unlisted" : "runtime": .init(value: .integer(dynamicCount))] : [:], refreshNeeded: !dynamicReady)),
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
                emitResourceRefusal = true
                throw WorkerFailure.invalid("resource read failed")
            }
            dynamicReady = true
            unknownCompactResource = false
            emitDynamicCatalog = true
        case .advanceResource:
            switch params["mode"] {
            case .string("precision"):
                resourceCounts["other/201"] = Int64.max
            case .string("restoreAmount"):
                resourceCounts["other/201"] = 12
            case .string("sameVersion"):
                resourceOffset += 100
                dynamicReady = true
                emitDynamicCatalog = true
            case .string("unknownCompact"):
                resourceOffset += 100
                dynamicReady = true
                unknownCompactResource = true
            case .string("visitNextVersion"):
                resourceVersion += 1
                dynamicReady = true
                emitDynamicCatalog = true
            case .string("reuseOldVersion"):
                resourceVersion -= 1
                resourceOffset += 100
                dynamicReady = true
                emitDynamicCatalog = true
            case .string("sameVersionRestore"):
                resourceOffset -= 100
                dynamicReady = true
                unknownCompactResource = false
                emitDynamicCatalog = true
            case .string("unbind"):
                resourceUnbound = true
            case .string("hideLocks"):
                resourceLocksReported = false
            case .string("showLocks"):
                resourceLocksReported = true
            case .string("staleFailure"):
                emitResourceRefusal = true
                independentResourceRefusal = true
                Thread.sleep(forTimeInterval: 0.15)
                throw WorkerFailure("resource_refused", "referencePack.error.changed")
            default:
                Thread.sleep(forTimeInterval: 0.15)
                resourceVersion += 1
                dynamicReady = false
                failDynamicRead = params["mode"] == .string("fail")
                resourceCollision = params["mode"] == .string("collision")
                dynamicCount = 3
            }
        case .setResource, .lockResource:
            guard case .string(let store)? = params["store"], case .integer(let item)? = params["item"] else {
                throw WorkerFailure.invalid("resource address missing")
            }
            if store != "runtime" || !resourceUnbound {
                guard params["save"] == resourceOwner["save"], params["revision"] == resourceOwner["revision"] else {
                    throw WorkerFailure.invalid("resource owner changed")
                }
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
                } else {
                    let requested = try integer(params["value"], in: 0...9999)
                    if requested == 13 {
                        resourceSaveOwner = "replacement"
                        resourceCounts[address] = 17
                        staticReady = false
                        dynamicReady = false
                        emitResourceRefusal = true
                        throw WorkerFailure("resource_refused", "referencePack.error.changed")
                    }
                    resourceCounts[address] = requested
                }
            }
        case .setEnabled:
"""),
    ]:
        if code.count(old) != 1:
            raise AssertionError(f"resource fixture anchor not unique: {old}")
        code = code.replace(old, new)
    worker_path.write_text(code, encoding="utf-8")


def configure_readiness_fixture(source: Path) -> None:
    """Actual offline Worker reports when its declared session may be invoked."""
    declaration = source / "workbench.json"
    plan = json.loads(declaration.read_bytes())
    plan["session"].update(observedReadiness=True,
                           connect={"command": "fixture_connect"}, disconnect={"command": "fixture_disconnect"},
                           launch={"command": "fixture_launch"}, reacquire={"command": "fixture_reacquire"})
    plan["session"]["deferAutomaticConnectUntilReady"] = {
        "ready": ["bootReady", "mainMenu", "roomLoaded"],
        "reset": ["runtimeReset", "roomTransitionStarted"],
    }
    plan["session"]["refreshAfterSaveRestore"] = True
    plan["session"]["passiveRefresh"] = {"command": "fixture_observe"}
    plan["management"]["diagnostics"]["passive"] = {"command": "fixture_observe", "params": {"diagnostics": True}}
    declaration.write_text(json.dumps(plan), encoding="utf-8")
    commands = source / "commands.json"
    rows = json.loads(commands.read_bytes())
    for name in ["fixture_connect", "fixture_disconnect", "fixture_launch", "fixture_readiness", "fixture_reacquire", "fixture_observe", "fixture_lifecycle_signal", "fixture_runtime_reset"]:
        rows.append({**next(row for row in rows if row["name"] == "status"), "name": name})
        if name == "fixture_reacquire":
            rows[-1]["requiresTargetOwnership"] = True
        if name == "fixture_observe":
            rows[-1].update(requiresTargetOwnership=False, requiresTrustedTarget=False)

    commands.write_text(json.dumps(rows), encoding="utf-8")
    for language, label in [("en", "The observed game is ready."), ("zh-CN", "游戏状态已就绪。")]:
        table = source / f"reference_pack.{language}.json"
        strings = json.loads(table.read_bytes())
        strings["entries"]["referencePack.readinessChanged"] = label
        strings["entries"]["referencePack.status.hostSessionPassiveRead"] = (
            "The replacement Worker replied to the held refresh." if language == "en" else "替换的 Worker 已返回延迟刷新回执。"
        )
        table.write_text(json.dumps(strings), encoding="utf-8")
    worker = source / "worker/ReferencePackWorker.swift"
    code = worker.read_text(encoding="utf-8")
    for old, new in [
        ("    private var enabled = false", """    private var fixtureMode = WorkbenchState.ConnectionMode.offlineOnly
    private var fixtureHideLock = false
    private var fixtureConnected = false
    private var fixtureScene: WorkbenchState.Scene?
    private var fixtureBlocker = true
    private var fixtureNotice: WorkbenchState.ReceiptNotice?
    private var fixtureLifecycle: FixtureReadyLifecycle?
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        let observer = FixtureReadyLifecycle(emit: emit)
        fixtureLifecycle = observer
        return observer
    }
    private var fixtureSessionIssues: [String: WorkbenchState.Text] {
        let refusal = WorkbenchState.Text("referencePack.error.notRunning")
        var result = ["disconnect": refusal]
        if fixtureMode != .attachable { result["connect"] = refusal }
        if fixtureMode != .launchOwned { result["launch"] = refusal }
        return result
    }
    private var enabled = false"""),
        ("        return WorkbenchState(\n", '        controls["gold"]?.lockVisible = !fixtureHideLock\n        return WorkbenchState(\n'),
        ("connected: false, status: .init(\"referencePack.status.offline\")", "connected: fixtureConnected, status: .init(\"referencePack.status.offline\")"),
        ('settings: ["opaque": .object(Self.opaque), "enabled": .bool(enabled), "values": .object(values.mapValues(BackendValue.init(number:)))]\n',
         '''settings: ["opaque": .object(Self.opaque), "enabled": .bool(enabled), "values": .object(values.mapValues(BackendValue.init(number:)))],
            connectionMode: fixtureMode, sessionIssues: fixtureSessionIssues,
            currentIssues: fixtureBlocker ? [.init(id: "reference.ready", text: .init("referencePack.error.notRunning"), title: .init("referencePack.health"))] : [],
            notice: fixtureNotice, scene: fixtureScene
'''),
        ("        switch command {\n", "        fixtureNotice = nil\n        switch command {\n"),
        ("        case .diagnostics:\n", """        case .fixtureObserve:
            if params["diagnostics"] != .bool(true) {
                // Only the held manual read carries this notice. Later automatic observations do not.
                if FileManager.default.fileExists(atPath: commandTrace.deletingLastPathComponent().appendingPathComponent("hostsession-hold-fixture_observe").path) {
                    fixtureNotice = .init(text: .init("referencePack.status.hostSessionPassiveRead"), tone: .information)
                }
                break
            }
            fallthrough
        case .diagnostics:
"""),
        ("        case .status: break", """        case .fixtureReadiness:
            guard case .string(let mode)? = params["mode"], let state = WorkbenchState.ConnectionMode(rawValue: mode),
                  case .bool(let hide)? = params["hide"] else { throw WorkerFailure.invalid("readiness") }
            fixtureMode = state
            fixtureHideLock = hide
            if case .bool(let connected)? = params["connected"] { fixtureConnected = connected }
            fixtureScene = try params["scene"].map { try JSONDecoder().decode(WorkbenchState.Scene.self, from: JSONEncoder().encode($0)) }
            fixtureBlocker = false
            if state == .attachable {
                fixtureNotice = .init(text: .init("referencePack.readinessChanged"), tone: .information)
            }
            if params["warning"] == .bool(true) {
                fixtureNotice = .init(text: .init("referencePack.readinessChanged"), tone: .warning)
                if params["refuse"] == .bool(true) {
                    let report = WorkbenchReport(workbench: workbench)
                    let fields = try JSONDecoder().decode(BackendFields.self, from: JSONEncoder().encode(report))
                    committedProfileFailure = WorkerErrorObservation(fields: fields, target: .independent)
                    throw WorkerFailure("fixture_native_refused", "referencePack.error.notRunning")
                }
            }
        case .fixtureReacquire:
            fixtureNotice = .init(text: .init("referencePack.readinessChanged"), tone: .information)
        case .fixtureLifecycleSignal:
            guard let fixtureLifecycle, case .array(let inputs)? = params["signals"] else { throw WorkerFailure.invalid("lifecycle") }
            for input in inputs {
                guard case .string(let name) = input, let signal = BackendLifecycleSignal(rawValue: name) else { throw WorkerFailure.invalid("signal") }
                fixtureLifecycle.signal(signal)
            }
        case .fixtureRuntimeReset:
            guard fixtureConnected else { throw WorkerFailure.invalid("unexpected runtime reset") }
        case .fixtureConnect:
            guard fixtureMode == .attachable else { throw WorkerFailure.invalid("unexpected connect") }
        case .fixtureDisconnect:
            throw WorkerFailure.invalid("unexpected disconnect")
        case .fixtureLaunch:
            // Prove actual admission, without launching any real game.
            guard fixtureMode == .launchOwned else { throw WorkerFailure.invalid("unexpected launch") }
            throw WorkerFailure("fixture_launch_refused", "referencePack.error.notRunning")
        case .status: break"""),
    ]:
        if code.count(old) != 1:
            raise AssertionError(f"session fixture anchor not unique: {old}")
        code = code.replace(old, new)
    code += """
private final class FixtureReadyLifecycle: WorkerLifecycleObserver {
    private let lock = NSLock()
    private let emit: (UUID, UInt64, BackendLifecycleSignal) -> Void
    private var subscription: BackendLifecycleRequest?
    private var sequence: UInt64 = 0
    private var available = true

    init(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) { self.emit = emit }

    func observe(_ request: BackendLifecycleRequest) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard subscription != request else { return available }
        subscription = request
        sequence = 0
        publish(available ? .observationAvailable : .observationUnavailable)
        if request.running, available { publish(.initialLoading) }
        return available
    }

    func signal(_ value: BackendLifecycleSignal) {
        lock.lock()
        defer { lock.unlock() }
        if value == .observationUnavailable { available = false }
        if value == .observationAvailable { available = true }
        publish(value)
    }

    private func publish(_ value: BackendLifecycleSignal) {
        guard let subscription, subscription.running || value == .observationAvailable || value == .observationUnavailable else { return }
        sequence &+= 1
        emit(subscription.subscription, sequence, value)
    }

    func stop() {
        lock.lock()
        subscription = nil
        lock.unlock()
    }
}
"""
    worker.write_text(code, encoding="utf-8")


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
            shutil.copy2(game, game.with_name("mgt-othergame"))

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
            set_enabled = "            enabled = value\n"
            settings = "    private let profiles: ReferencePackProfiles\n"
            for text in (set_gold, opening, live_set, set_enabled, "private var gifts", "connected: false", "gifts += 1", settings):
                self.assertEqual(worker.count(text), 1, text)
            observed = {
                # A new Worker gets the setting back, but not the connection.
                "private var gifts": "private var live = false\n    private var gifts",
                "connected: false": "connected: live",
                set_enabled: set_enabled + "            live = value\n",
                live_set: 'case .liveSet:\n            enabled = params["value"] == .bool(true)\n            live = enabled',
                set_gold: set_gold + "\n            if gold == 13 { exit(3) }\n            if gold == 14 { Thread.sleep(forTimeInterval: 1.5) }",
            }
            older = {opening: opening + """
                try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
                try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: dataDirectory.appendingPathComponent("worker.pid"), options: .atomic)
                let settings = try? String(contentsOf: dataDirectory.appendingPathComponent("settings.json"), encoding: .utf8)
                if settings?.contains("\\"schemaVersion\\":2") == true { throw WorkerFailure("newer_settings", "referencePack.error.changed") }"""}
            # The dormant-quit regression uses a fixture-only persisted setting.
            older.update({
                "        let params = request.params\n": """        let params = request.params
        let journal = BackendDataLayout.directory(gameID: "reference_pack").appendingPathComponent("commands.log")
        let earlier = (try? String(contentsOf: journal, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (earlier + request.command + "\\n").write(to: journal, atomically: true, encoding: .utf8)
""",
                "        case .disableAll:\n": """        case .disableAll:
            let reset = BackendDataLayout.directory(gameID: "reference_pack").appendingPathComponent("quit-reset")
            if FileManager.default.fileExists(atPath: reset.path) {
                try Data("disabled".utf8).write(to: reset)
            }
            let hold = reset.deletingLastPathComponent().appendingPathComponent("quit-hold")
            let held = reset.deletingLastPathComponent().appendingPathComponent("quit-held")
            if (try? FileManager.default.moveItem(at: hold, to: held)) != nil {
                while FileManager.default.fileExists(atPath: held.path) { Thread.sleep(forTimeInterval: 0.01) }
            }
""",
                "        return TypedWorkerReply(body: WorkbenchReport(workbench: workbench), target: .independent)\n":
                    """        let report = workbench
        let marker = BackendDataLayout.directory(gameID: "reference_pack").appendingPathComponent("external.pid")
        let pid = (try? String(contentsOf: marker, encoding: .utf8)).flatMap(Int.init)
        return TypedWorkerReply(body: WorkbenchReport(workbench: report),
                                target: report.connected && pid != nil ? .process(pid!) : .independent)
""",
            })
            # Version 2 keeps its gifts in settings of a newer format, and reads them back.
            second = {'"Add Gold"': '"Add More Gold"', settings: "    private let settings: URL\n" + settings,
                      opening: opening + """
        settings = dataDirectory.appendingPathComponent("settings.json")
        gifts = (try? JSONDecoder().decode([String: Int64].self, from: Data(contentsOf: settings)))?["gifts"] ?? 0""",
                      "gifts += 1": r"""gifts += 2
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{\"schemaVersion\":2,\"gifts\":\(gifts)}".utf8).write(to: settings, options: .atomic)"""}
            # Another game, which its Worker starts and connects to. It counts the starts as gifts and has no Save Editor.
            def rule(name: str, trusted: bool) -> str:
                return json.dumps({"name": name, "timeoutSeconds": 6.0, "requiresTrustedTarget": trusted,
                                   "supportsOfflineIntent": False, "requiresTargetOwnership": True})
            launching = {
                "private var learned: Set<String> = []": 'private var learned: Set<String> = ["strike"]',
                "private var gifts": """private let directory: URL
    private var process: Process?
    private var targetPID: Int32? {
        if let process, process.isRunning { return process.processIdentifier }
        return (try? String(contentsOf: directory.appendingPathComponent("external.pid"), encoding: .utf8)).flatMap(Int32.init)
    }
    private var live = false, wanted = false
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        WorkerLogLifecycle<BackendLifecycleSignal>(emit: emit, signal: { $0 }) { [weak self] enqueue, event in
            Thread.detachNewThread {
                var loading = false
                while let self {
                    let now = self.exists("loading"), file = self.directory.appendingPathComponent("signal")
                    if loading, !now { enqueue { event(.runtimeReady) } }
                    loading = now
                    if let name = try? String(contentsOf: file, encoding: .utf8), let signal = BackendLifecycleSignal(rawValue: name) {
                        try? FileManager.default.removeItem(at: file)
                        enqueue { event(signal) }
                    }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            return .init(available: { true }, update: { _, _ in [] }, stop: {})
        }
    }
    /// Answers with what it read before it had to wait. Each `hold` file delays one report.
    private func waitIfHeld() {
        let held = directory.appendingPathComponent("held")
        guard (try? FileManager.default.moveItem(at: directory.appendingPathComponent("hold"), to: held)) != nil else { return }
        while FileManager.default.fileExists(atPath: held.path) { Thread.sleep(forTimeInterval: 0.01) }
    }
    private var gifts""",
                opening: opening + """
        directory = dataDirectory
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: dataDirectory.appendingPathComponent("worker.pid"), options: .atomic)
""",
                "        let params = request.params\n": """        let params = request.params
        let journal = directory.appendingPathComponent("commands.log")
        let earlier = (try? String(contentsOf: journal, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (earlier + request.command + "\\n").write(to: journal, atomically: true, encoding: .utf8)
""",
                "connected: false": 'connected: live && targetPID != nil, '
                                    'waiting: (wanted || exists("unapplied")) && targetPID != nil',
                "        case .disableAll:\n": f"""        case .launchGame:
            let started = Process()
            started.executableURL = URL(fileURLWithPath: {json.dumps(str(launched))})
            if !exists("late") {{ try started.run() }}
            process = started
            live = false
            wanted = exists("loading")
            gifts += 1
        case .connect:
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("unapplied"))
            wanted = exists("loading")
            live = !wanted
        case .disconnect:
            if exists("refuse") {{ throw WorkerFailure("busy", "referencePack.error.changed") }}
            if exists("lost") {{ exit(3) }}
            if exists("unsure") {{
                live = false
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            }}
            // This game goes on loading without the App.
            wanted = exists("loading")
            live = false
        case .disableAll:\n""",
                "        return TypedWorkerReply(body: WorkbenchReport(workbench: workbench), target: .independent)\n":
                    "        let pid = targetPID.map(Int.init)\n"
                    "        let report = workbench\n"
                    "        let target: BackendTargetScope = report.connected ? .process(pid) : .independent\n"
                    "        if command == .status { waitIfHeld() }\n"
                    "        return TypedWorkerReply(body: WorkbenchReport(workbench: report), target: target)\n",
                '"disableAll": {"command": "disable_all"}': '"disableAll": {"command": "disable_all"}, "quit": {"command": "disable_all"}, "launch": {"command": "launch_game"}, '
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
                # WorkerBinding embeds backendVersion. Build the changed code
                # at the same declared version, rather than relabel a v2 binary.
                # A development replacement keeps v1's settings format. Only
                # the actual executable behavior changes at the same version.
                "dev-same": source("dev-same", "1.0.0", observed | older | {
                    "gifts += 1": "gifts += 2", '"Add Gold"': '"Add More Gold"'}),
                "other": source("other", "1.0.0", launching | {"reference_pack": "other_pack", "referencePack.": "otherPack.",
                                                               game.name: "mgt-othergame"}),
            }
            with ThreadPoolExecutor(3) as pool:
                list(pool.map(lambda item: run("build-pack", "--module-dir", item[1], "--output", packs / item[0]), builds.items()))
            # The multi-game lifecycle exercises connect and dormant quit with the same v1
            # executable, not by changing baseline v1/dev-same's declared quit behavior.
            shutil.copytree(packs / "v1", packs / "multi-game-v1")
            lifecycle_module = source("multi-game-v1", "1.0.0", {
                '"quitResetSettingsPaths": []': '"quitResetSettingsPaths": ["reference_pack/quit-reset"]',
                '"disableAll": {"command": "disable_all"}': '"disableAll": {"command": "disable_all"}, "quit": {"command": "disable_all"}, '
                    '"connect": {"command": "set_enabled", "params": {"value": true}}, '
                    '"disconnect": {"command": "set_enabled", "params": {"value": false}}',
            })
            shutil.copy2(lifecycle_module / "workbench.json", packs / "multi-game-v1/workbench.json")
            variant("multi-game-v1", lifecycle_module)
            for name in ("damaged", "incompatible", "broken", "resident", "redeclared", "moved"):
                shutil.copytree(packs / "v2", packs / name)
            for name in ("taking", "launching", "relaunching"):
                shutil.copytree(packs / "other", packs / name)
            # The other journeys must not see the game that one of them starts.
            for name, version in (("launching", "1.0.0"), ("relaunching", "2.0.0")):
                variant(name, source(name, version, launching | {
                    "reference_pack": "other_pack", "referencePack.": "otherPack.", game.name: launched.name}))
            (packs / "damaged/workbench.json").unlink()
            newer = json.loads((packs / "incompatible/pack.json").read_text(encoding="utf-8"))
            newer["requiredCoreCapabilities"].append("workbench_v99")
            (packs / "incompatible/pack.json").write_text(json.dumps(newer), encoding="utf-8")
            (packs / "broken/worker/reference_pack-worker").write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            variant("broken", source("broken", "3.0.0", {'"Add Gold"': '"Add More Gold"'}))
            # Development uses the ordinary verified pack replacement.
            # The freshly built same-version Worker has different bytes;
            # reuse the existing broken peer for the failed same-version offer.
            self.assertNotEqual((packs / "v1/worker/reference_pack-worker").read_bytes(),
                                (packs / "dev-same/worker/reference_pack-worker").read_bytes())
            shutil.copytree(packs / "broken", packs / "dev-broken")
            variant("dev-broken", source("dev-broken", "1.0.0", {'"Add Gold"': '"Add More Gold"'}))
            for name in ("dev-same", "dev-broken"):
                run("verify-pack", packs / name)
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
                try:
                    return name, subprocess.run([str(harness), name, str(packs), str(game)], cwd=tmp, env=env, text=True,
                                                capture_output=True, timeout=120)
                finally:
                    if name == "multi-game":
                        # An assertion trap bypasses Swift's defers. Stop only targets
                        # in this test's unique temporary directory, not another game's
                        # identically named processes or an unrelated worktree.
                        owned = {str(game), str(launched), str(game.with_name("mgt-othergame"))}
                        processes = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True)
                        for row in processes.splitlines():
                            fields = row.split(None, 1)
                            if len(fields) == 2 and fields[1] in owned:
                                try:
                                    os.kill(int(fields[0]), signal.SIGKILL)
                                except ProcessLookupError:
                                    pass

            # Cold discovery and the multi-game lifecycle use the same target fixtures as the
            # other journeys. Run them before "changes" and "launch" start those processes.
            startup = journey("startup")
            multi_game = journey("multi-game")
            with ThreadPoolExecutor(3) as pool:
                for name, done in (startup, multi_game, *pool.map(journey, ("changes", "recovery", "launch"))):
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
            speed_assignment = "            values[field] = value"
            self.assertEqual(instrumented.count(speed_assignment), 1)
            instrumented = instrumented.replace(speed_assignment, speed_assignment +
                '\n            if field == "speed" && value == 1.7 { return TypedWorkerReply(body: ["accepted": true], target: .independent) }'
                '\n            if field == "speed" && fixtureConnected { return TypedWorkerReply(body: WorkbenchReport(workbench: workbench), target: .observation) }'
                '\n            if field == "power" && value == 1.6 { return TypedWorkerReply(body: ["accepted": true], target: .independent) }'
                '\n            if field == "power" && fixtureConnected {'
                '\n                return TypedWorkerReply(body: WorkbenchReport(workbench: workbench), target: value == 1.75 ? .independent : .observation)'
                '\n            }'
                '\n            if field == "power" && value == 1.5 {'
                '\n                let gate = commandTrace.deletingLastPathComponent().appendingPathComponent("hold-power-receipt")'
                '\n                let deadline = Date().addingTimeInterval(8)'
                '\n                while FileManager.default.fileExists(atPath: gate.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }'
                '\n                guard !FileManager.default.fileExists(atPath: gate.path) else { throw WorkerFailure.invalid("held power receipt was not released") }'
                '\n            }')
            enabled_assignment = "            enabled = value"
            self.assertEqual(instrumented.count(enabled_assignment), 1)
            instrumented = instrumented.replace(enabled_assignment, enabled_assignment +
                '\n            if fixtureConnected {'
                '\n                var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(workbench)) as! [String: Any]'
                '\n                payload["shortcutFeedback"] = "completed"'
                '\n                return WorkerReply(["workbench": payload], scope: .observation).wireResponse'
                '\n            }')
            # The ordinary pack remains minimal. This copy exercises the
            # declaration's supported editable-real path via a real receipt.
            for ordinary, real in [
                ("private var enabled = false", 'private var enabled = false\n    private var optionFlags = ["rarityEnabled": false, "forceOne": false, "forceTwo": false]\n    private var rarity = "plain"'),
                ('        controls["health"]?.maximum =', '        for (id, value) in optionFlags { controls[id] = .init(value: .bool(value), active: value) }\n        controls["rarityChoice"] = .init(value: .string(rarity), list: "qualities")\n        controls["health"]?.maximum ='),
                ('        case .setEnabled:\n', '        case .setInline:\n'
                 '            guard case .string(let field)? = params["field"] else { throw WorkerFailure.invalid("missing option") }\n'
                 '            if field == "rarityChoice" { rarity = try option(params["value"], of: Self.qualities) }\n'
                 '            else if optionFlags[field] != nil, case .bool(let value)? = params["value"] { optionFlags[field] = value }\n'
                 '            else { throw WorkerFailure.invalid("unknown option") }\n'
                 '        case .setEnabled:\n'),
                ('"speed": 0.25...3', '"speed": 0...10, "gain": 1...100, "clock": 0...999999, "relative": 0...1000, "luckOther": 0...100'),
                ('"luck": nativeLuck]', '"luck": nativeLuck, "gain": 2, "clock": 65.25, "relative": 100, "luckOther": 20]'),
                ('        for (id, value) in values { controls[id] = .init(value: BackendValue(number: value)) }',
                 '        for (id, value) in values { controls[id] = .init(value: BackendValue(number: value)) }\n'
                 '        if values["luck"] == Self.nativeLuck { controls["luck"]?.value = .null }\n'
                 '        controls["relative"]?.readback = .init(kind: .configured, value: .integer(85))\n'
                 '        controls["clearRelative"] = .init()\n        controls["confirmFixture"] = .init()\n'
                 '        controls["generateLuck"] = .init(value: .integer(Int64(generated)))\n        controls["generateOther"] = .init()'),
                ('        case .setValue:\n', '        case .clearRelative: values["relative"] = 100\n'
                 '        case .generateLuck: generated += 1\n'
                 '            if values["luck"] == 19 {\n'
                 '                var corrupt = workbench\n'
                 '                corrupt.lists!["qualities"]!.append(corrupt.lists!["qualities"]!.first!)\n'
                 '                var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(corrupt)) as! [String: Any]\n'
                 '                payload["shortcutFeedback"] = "completed"\n'
                 '                return WorkerReply(["workbench": payload], scope: .observation).wireResponse\n'
                 '            }\n'
                 '        case .setValue:\n'
                 '            if params["field"] == .string("luck"), params["value"] == .null {\n'
                 '                values["luck"] = Self.nativeLuck; break\n'
                 '            }\n'
                 '            if params["field"] == .string("luck"), params["value"] == .integer(13) { throw WorkerFailure.invalid("refused probability") }\n'
                 '            if params["field"] == .string("luck"), params["value"] == .integer(15) { values["luck"] = 14; break }\n'
                 '            if params["field"] == .string("luck"), params["value"] == .integer(22) {\n'
                 '                values["luck"] = 22\n'
                 '                return TypedWorkerReply(body: WorkbenchReport(workbench: workbench, shortcuts: savedShortcuts), target: .independent)\n'
                 '            }\n'),
                ('        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:\n',
                 '        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:\n'
                 '            if command == .saveProfile { savedShortcuts = params["shortcuts"] }\n'),
                ('        controls["health"]?.maximum =', '        controls["speed"]?.readback = fixtureConnected ? .init(kind: .coefficient) : .init(kind: .configured, value: .real(0.75))\n        controls["health"]?.maximum ='),
                ("private var gifts: Int64 = 0", "private var gifts: Double = 0\n    private var itemMaximum = 20\n    private var itemLocked = false\n    private var generated = 0\n    private var savedShortcuts: BackendValue?"),
                ('"gifts": .init(value: .integer(gifts))', '"gifts": .init(value: .real(gifts), ceiling: .real(100.25), detail: .init("referencePack.level.detail", arguments: ["100.25"]))'),
                ('"slot": .init(value:', '"itemVital": .init(value: .integer(5)), "itemMaximum": .init(value: .integer(Int64(itemMaximum)), binding: ["slot": .string(slot)], minimum: .real(5.5)), "itemLock": .init(value: .bool(itemLocked), active: false, binding: ["slot": .string(slot)]), "slot": .init(value:'),
                ("        case .disableAll:\n", """        case .setItemMaximum:
            _ = try equippedSlot(params)
            itemMaximum = Int(try integer(params["value"], in: 6...100))
        case .setItemLock:
            _ = try equippedSlot(params)
            guard case .bool(let value)? = params["value"] else { throw WorkerFailure.invalid("expected lock") }
            itemLocked = value
        case .setGifts:
            switch request.params["value"] {
            case .integer(let value): gifts = Double(value)
            case .real(let value): gifts = value
            default: throw WorkerFailure.invalid("value must be numeric")
            }
        case .disableAll:\n"""),
            ]:
                self.assertEqual(instrumented.count(ordinary), 1)
                instrumented = instrumented.replace(ordinary, real)
            # Core hands settings on as they came, whatever they hold. One value ends the Worker before it answers.
            opaque = '["deep": .array([.unsigned(.max), .integer(.min), .real(-0.0), .real(0.1), .bool(true), .null, .string("\\u{e9}/\\n"), .object([:])])]'
            for ordinary, observed in [
                ("    private var enabled = false\n", f"    private var enabled = false\n    private static let opaque: BackendFields = {opaque}\n"),
                ("settings: [", 'settings: ["opaque": .object(Self.opaque), '),
                ("            guard let settings = profiles.settings(request.moduleParameters()) else",
                 '''            guard params["opaque"].map(String.init(describing:)) == String(describing: BackendValue.object(Self.opaque)) else {
                throw WorkerFailure.invalid("the settings changed on their way: \\(String(describing: params["opaque"]))")
            }
            guard let settings = profiles.settings(request.moduleParameters().filter { $0.key != "opaque" }) else'''),
                ("            values[field] = value\n", "            values[field] = value\n            if value == 77 { exit(3) }\n"),
            ]:
                self.assertEqual(instrumented.count(ordinary), 1, ordinary)
                instrumented = instrumented.replace(ordinary, observed)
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
            # An installed plan has an immutable selection until cancellation.
            # Drive the real Worker through both paths; no fake callback claims a receipt.
            for original, lease in [
                ("    private var learned: Set<String> = []", """    private var learned: Set<String> = []
    private var leaseEpoch: Int64 = 0
    private var lease: (choice: String, amount: Int64)?
    private var targetCount: Int64 = 0
    private var lastTarget: String?
    private var lastGroup: String?
    private var groupLocked = true"""),
                ("        controls[\"health\"]?.maximum", """        controls["leaseAction"] = .init(binding: ["epoch": .integer(leaseEpoch)],
            button: lease == nil ? nil : .init("referencePack.lease.cancel"),
            latched: lease?.choice == "alpha" ? true : nil)
        controls["leaseChoice"] = .init(value: lease.map { .string($0.choice) },
            choices: [
                .init(id: "alpha", names: ["en": "Alpha", "zh-CN": "甲"]),
                .init(id: "beta", names: ["en": "Beta", "zh-CN": "乙"], latched: lease?.choice == "beta"),
                .init(id: "refused", names: ["en": "Unavailable", "zh-CN": "不可用"], enabled: false)
            ], selected: .string(lease?.choice ?? "alpha"), inputEnabled: lease == nil)
        controls["leaseAmount"] = .init(value: lease.map { .integer($0.amount) },
            selected: .integer(lease?.amount ?? 1), inputEnabled: lease == nil)
        controls["repeatTarget"] = .init(value: .integer(targetCount), binding: ["owner": .integer(42)])
        controls["repeatGroup"] = .init(value: lastGroup.map { .string($0) }, choices: [
            .init(id: "alpha", names: ["en": "Alpha", "zh-CN": "甲"]),
            .init(id: "beta", names: ["en": "Beta", "zh-CN": "乙"]),
            .init(id: "locked", names: ["en": "Locked", "zh-CN": "锁定"])
        ], selected: .string("alpha"))
        controls["repeatChoice"] = .init(value: lastTarget.map { .string($0) }, choices: [
            .init(id: "a1", names: ["en": "Alpha 1", "zh-CN": "甲一"], group: "alpha", selected: true, repeatable: true),
            .init(id: "a2", names: ["en": "Alpha 2", "zh-CN": "甲二"], group: "alpha", repeatable: true),
            .init(id: "b1", names: ["en": "Alpha Shared", "zh-CN": "甲共享"], group: "alpha"),
            .init(id: "b1", names: ["en": "Beta 1", "zh-CN": "乙一"], group: "beta"),
            .init(id: "b2", names: ["en": "Beta 2", "zh-CN": "乙二"], group: "beta", selected: true),
            .init(id: "b3", names: ["en": "Blocked", "zh-CN": "不可用"], group: "beta", enabled: false),
            .init(id: "c1", names: ["en": "Locked 1", "zh-CN": "锁一"], group: "locked", selected: true),
            .init(id: "c2", names: ["en": "Locked 2", "zh-CN": "锁二"], group: "locked",
                  button: groupLocked ? .init("referencePack.lease.cancel") : nil, latched: groupLocked,
                  inputEnabled: groupLocked ? false : nil)
        ], selected: .string("a1"))
        controls["health"]?.maximum"""),
                ("        case .disableAll:\n", """        case .changeLease:
            guard params["epoch"] == .integer(leaseEpoch) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            let choice = try option(params["choice"], of: ["alpha", "beta"])
            let amount = try integer(params["amount"], in: 1...10)
            if let installed = lease {
                guard installed.choice == choice, installed.amount == amount else {
                    throw WorkerFailure("stale_action", "referencePack.error.choice")
                }
                lease = nil
            } else {
                lease = (choice, amount)
            }
            leaseEpoch += 1
        case .repeatTarget:
            guard params["owner"] == .integer(42) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            let group = try option(params["group"], of: ["alpha", "beta", "locked"])
            let options = group == "alpha" ? ["a1", "a2", "b1"] : group == "beta" ? ["b1", "b2"] : groupLocked ? ["c2"] : ["c1", "c2"]
            lastTarget = try option(params["target"], of: options)
            lastGroup = group
            if fixtureConnected {
                let output = try FileHandle(forWritingTo: commandTrace)
                defer { try? output.close() }
                _ = try output.seekToEnd()
                try output.write(contentsOf: Data(("repeat:" + group + ":" + lastTarget! + "\\n").utf8))
                Thread.sleep(forTimeInterval: 0.45)
            }
            if group == "locked" { groupLocked = false }
            targetCount += 1
        case .disableAll:\n"""),
            ]:
                self.assertEqual(instrumented.count(original), 1)
                instrumented = instrumented.replace(original, lease)
            from fixtures.pack_choice_editor import declaration as choice_editor, worker_instrument as editor_instrument
            instrumented = editor_instrument(instrumented)
            # Profiles can commit their durable settings and shortcuts before
            # the game's resident replay fails. Exercise the actual failed receipt.
            profile_anchor = "    func close() { saves.editor.close() }"
            self.assertEqual(instrumented.count(profile_anchor), 1)
            instrumented = instrumented.replace(profile_anchor, profile_anchor + """
    private var committedProfileFailure: WorkerErrorObservation?""")
            profile_anchor = "            guard command == .loadProfile else { return WorkerReply(result).wireResponse }"
            self.assertEqual(instrumented.count(profile_anchor), 1)
            instrumented = instrumented.replace(profile_anchor, profile_anchor + """
            if params["name"] == .string("Partial") {
                let report = WorkbenchReport(workbench: workbench, shortcuts: try result["shortcuts"].map(BackendValue.init))
                let fields = try JSONDecoder().decode(BackendFields.self, from: JSONEncoder().encode(report))
                committedProfileFailure = WorkerErrorObservation(fields: fields, target: .independent)
                throw WorkerFailure("fixture_profile_replay_failed", "referencePack.error.notRunning")
            }""")
            # Hold actual replies after the Worker commits/reads them, as the old HostSession
            # fixture did. A target change is delivered by the mounted Host while the receipt waits.
            response_anchor = "    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {"
            self.assertEqual(instrumented.count(response_anchor), 1)
            instrumented = instrumented.replace(response_anchor, """    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        let response = try hostSessionFixtureResponse(request)
        let directory = commandTrace.deletingLastPathComponent()
        let gate = directory.appendingPathComponent("hostsession-hold-" + request.command)
        if FileManager.default.fileExists(atPath: gate.path) {
            try Data().write(to: directory.appendingPathComponent("hostsession-ready-" + request.command))
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            while FileManager.default.fileExists(atPath: gate.path), ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            precondition(!FileManager.default.fileExists(atPath: gate.path), "Host did not release held receipt")
            if request.command == "load_profile" { return RetiredProfileReceipt(original: response) }
        }
        if request.command == "set_gold", FileManager.default.fileExists(atPath: directory.appendingPathComponent("hostsession-unknown-gold").path) {
            // The real adapter changed Gold before losing the outcome; a status can still read its new value.
            throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
        }
        return response
    }

    private struct RetiredProfileReceipt: WorkerResponse {
        let original: any WorkerResponse
        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            var envelope = try JSONDecoder().decode(BackendFields.self, from: original.encode(id: id, identity: identity))
            guard case .object(var result) = envelope["result"], case .object(var report) = result["workbench"],
                  case .object(var controls) = report["controls"], case .object(var gold) = controls["gold"] else {
                throw WorkerFailure.invalid("Fixture expected a typed Profile reply")
            }
            report["connected"] = .bool(false)
            gold["value"] = .integer(9998)
            gold["binding"] = .object(["expectedGold": .integer(9998)])
            controls["gold"] = .object(gold)
            report["controls"] = .object(controls)
            result["workbench"] = .object(report)
            envelope["result"] = .object(result)
            return try JSONEncoder().encode(envelope)
        }
    }

    private func hostSessionFixtureResponse(_ request: WorkerInvocation) throws -> any WorkerResponse {""")
            worker.write_text(instrumented, encoding="utf-8")
            declared_workbench = source / "workbench.json"
            plan = json.loads(declared_workbench.read_bytes())
            speed, = (row for section in plan["sections"] for group in section["groups"]
                      for row in group.get("rows", []) if row["kind"] == "speed")
            speed["percent"] = {"minimum": 0, "maximum": 1000, "step": None, "factor": True, "reset": 1}
            gifts = plan["sections"][0]["groups"][0]["metrics"][1]
            self.assertEqual(gifts["id"], "gifts")
            gifts["edit"] = {"count": {"minimum": 0, "maximum": 9999, "whole": False},
                             "action": {"command": "set_gifts", "valueParam": "value"}}
            equipment = next(section for section in plan["sections"] if section["id"] == "equipment")
            equipment["groups"][0]["rows"].append({
                "kind": "action", "id": "leaseAction", "title": "referencePack.lease.title", "icon": "unlock",
                "button": "referencePack.lease.apply", "action": {"command": "change_lease"},
                "inputs": [
                    {"id": "leaseChoice", "kind": "choice", "title": "referencePack.lease.choice", "param": "choice"},
                    {"id": "leaseAmount", "kind": "number", "title": "referencePack.lease.amount", "param": "amount",
                     "count": {"minimum": 1, "maximum": 10}},
                ],
            })
            equipment["groups"][0]["rows"].append({
                "kind": "action", "id": "repeatTarget", "title": "referencePack.repeat.title", "icon": "gift",
                "button": "referencePack.repeat.button", "action": {"command": "repeat_target"}, "retainsSelection": True,
                "repeatableChoice": "repeatChoice",
                "inputs": [
                    {"id": "repeatGroup", "kind": "choice", "title": "referencePack.repeat.group", "param": "group"},
                    {"id": "repeatChoice", "kind": "choice", "title": "referencePack.repeat.target", "param": "target"},
                ],
            })

            toggle, = (row for section in plan["sections"] for group in section["groups"]
                       for row in group.get("rows", []) if row["id"] == "enabled")
            toggle["multiplier"] = {"id": "gain", "preset": 2, "title": "referencePack.power",
                "searchTerms": ["referencePack.gifts"], "help": "referencePack.power.help",
                "percent": {"minimum": 100, "maximum": 10000, "factor": True, "step": None},
                "action": {"command": "set_value", "params": {"field": "gain"}, "valueParam": "value"}}
            luck, = (row for section in plan["sections"] for group in section["groups"]
                    for row in group.get("rows", []) if row["id"] == "luck")
            luck["percent"]["reset"] = None
            luck["pairedAction"] = {"id": "generateLuck", "button": "referencePack.gold", "shortcut": True,
                                    "shortcutTitle": "referencePack.health", "action": {"command": "generate_luck"}}
            chance_group = next(group for section in plan["sections"] for group in section["groups"]
                                if luck in group.get("rows", []))
            chance_group["rows"].append({
                **luck, "id": "luckOther", "title": "referencePack.arrows",
                # At its reset value the row offers no second reset button.
                "percent": {**luck["percent"], "reset": 20},
                "action": {"command": "set_value", "params": {"field": "luckOther"}, "valueParam": "value"},
                "pairedAction": {"id": "generateOther", "button": "referencePack.gold", "shortcut": True,
                                 "shortcutTitle": "referencePack.power", "action": {"command": "clear_relative"}},
            })
            editor = choice_editor()["editor"]
            editor["actions"][0]["action"]["command"] = "editor_acquire"
            editor["actions"][0]["repeatable"] = True
            editor["actions"][1]["action"]["command"] = "editor_remove"
            plan["sections"][1]["groups"].append({"kind": "editor", "editor": editor})
            plan["sections"][0]["groups"][0]["columns"] = 5
            def inline_control(identity, kind, title):
                return {"id": identity, "kind": kind, "title": title, "icon": "chart",
                        "action": {"command": "set_inline", "params": {"field": identity}, "valueParam": "value"}}
            common = next(section for section in plan["sections"] if section["id"] == "common")
            common["groups"][0]["rows"].append({
                **inline_control("rarityEnabled", "toggle", "referencePack.enabled"), "shortcut": True,
                "options": [inline_control("forceOne", "toggle", "referencePack.health"),
                            inline_control("forceTwo", "toggle", "referencePack.arrows"),
                            inline_control("rarityChoice", "select", "referencePack.quality")],
            })
            plan["sections"][1]["groups"][0]["rows"].append({
                "id": "confirmFixture", "kind": "action", "title": "referencePack.health", "icon": "shield",
                "button": "referencePack.gold", "action": {"command": "clear_relative"},
                "confirmation": {"title": "referencePack.health", "message": "referencePack.power.help"}})
            metrics = plan["sections"][0]["groups"][0]["metrics"]
            metrics.extend([
                {"id": "clock", "style": "clock", "title": "referencePack.gifts", "icon": "timer",
                 "edit": {"count": {"minimum": 0, "maximum": 999999},
                          "action": {"command": "set_value", "params": {"field": "clock"}, "valueParam": "value"}}},
                {"id": "relative", "style": "stat", "title": "referencePack.speed", "icon": "chart",
                 "edit": {"percent": {"minimum": 0, "maximum": 1000, "step": None, "reset": 100},
                          "action": {"command": "set_value", "params": {"field": "relative"}, "valueParam": "value"}},
                 "relative": {"measurement": "referencePack.level.detail", "resetTitle": "referencePack.gold",
                              "clearTitle": "referencePack.health",
                              "clear": {"id": "clearRelative", "action": {"command": "clear_relative"}}}},
            ])
            power = next(card for card in metrics if card["id"] == "power")
            power["feature"] = "enabled"
            power["edit"]["receiptFeedback"] = {
                "waiting": "referencePack.power.waiting", "saved": "referencePack.power.saved", "applied": "referencePack.power.applied"}
            metrics.append({
                "id": "itemVital", "style": "vital", "title": "referencePack.slot", "icon": "heart",
                "maximumEdit": {"id": "itemMaximum", "title": "referencePack.health",
                                "searchTerms": ["referencePack.arrows"], "count": {"minimum": 0, "maximum": 100.9},
                                "action": {"command": "set_item_maximum", "valueParam": "value"}},
                "lock": {"id": "itemLock", "action": {"command": "set_item_lock", "valueParam": "value"}},
            })
            declared_workbench.write_text(json.dumps(plan), encoding="utf-8")
            for language, texts in {
                "en": ["Plan", "Apply plan", "Cancel plan", "Target", "Amount", "Repeat", "Generate", "Group", "Reward"],
                "zh-CN": ["方案", "应用方案", "取消方案", "目标", "数量", "重复", "生成", "类别", "奖励"],
            }.items():
                strings = source / f"reference_pack.{language}.json"
                table = json.loads(strings.read_bytes())
                table["entries"].update(dict(zip(
                    ["referencePack.lease." + part for part in ("title", "apply", "cancel", "choice", "amount")]
                    + ["referencePack.repeat." + part for part in ("title", "button", "group", "target")], texts)))
                table["entries"].update({f"referencePack.power.{kind}": value for kind, value in zip(
                    ("waiting", "saved", "applied"), (
                        ("Waiting for {0}: {1}", "{0} target saved: {1}", "{0} applied: {1}") if language == "en"
                        else ("等待确认{0}：{1}", "{0}目标已保存：{1}", "{0}已生效：{1}")))})
                strings.write_text(json.dumps(table), encoding="utf-8")
            commands = source / "commands.json"
            rows = json.loads(commands.read_bytes())
            template = next(row for row in rows if row["name"] == "set_gold")
            rows.extend({**template, "name": name} for name in ["set_gifts", "set_item_maximum", "set_item_lock", "change_lease", "clear_relative", "generate_luck", "repeat_target", "set_inline"])
            rows.extend({**template, "name": name} for name in ["editor_acquire", "editor_remove", "editor_advance", "editor_narrow"])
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
            configure_readiness_fixture(source)
            # Exercise the actual independently built and extracted candidate
            # rather than a second compilation just to verify delivery.
            candidates = tmp / "candidates"
            env = {**os.environ, "MGT_BUILD_TOOL": str(build_tool)}
            # The standalone route, unlike build.sh, cannot assume its
            # caller has exported the correct linker SDK environment.
            env.pop("SDKROOT", None)
            prepared = subprocess.run(["bash", str(ROOT / "Tools/prepare_release_artifact.sh"),
                                       "pack", str(source), str(candidates)], cwd=ROOT, env=env,
                                      check=False, capture_output=True, text=True)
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
            other = tmp / "second_pack"
            shutil.copytree(source, other)
            for file in [path for path in other.rglob("*") if path.is_file()]:
                file.write_text(file.read_text(encoding="utf-8").replace("reference_pack", "second_pack"), encoding="utf-8")
                file.rename(file.with_name(file.name.replace("reference_pack", "second_pack")))
            # The existing second genuine independently built pack declares
            # different ready/reset signals. No extra build or Core process.
            otherPlan = other / "workbench.json"
            policy = json.loads(otherPlan.read_bytes())
            policy["session"]["deferAutomaticConnectUntilReady"] = {
                "ready": ["runtimeReady"], "reset": ["mainMenu", "runtimeReset"],
            }
            policy["session"]["runtimeReset"] = {"command": "fixture_runtime_reset"}
            otherPlan.write_text(json.dumps(policy), encoding="utf-8")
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
            # Over 400 short steps take about 80 seconds on an idle Mac.
            run = subprocess.run([str(harness)], cwd=tmp, env=env, text=True, capture_output=True, timeout=180)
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

            # A nested native build must leave stdout to the pack's JSON summary.
            module = tmp / "reference_module"
            shutil.copytree(ROOT / "ContractFixtures/reference_module", module)
            (module / "native").mkdir(exist_ok=True)
            (module / "native/probe.c").write_text("int probe(void) { return 1; }\n")
            manifest = module / "module.json"
            raw = json.loads(manifest.read_bytes())
            raw["nativeLibraries"] = [{"source": "native/probe.c", "filename": "libProbe.dylib"}]
            manifest.write_text(json.dumps(raw))

            pack_dir = tmp / "packs/reference_fixture.pack"
            built = subprocess.run(
                [
                    str(build_tool),
                    "build-pack",
                    "--module-dir",
                    str(module),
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

            library = pack_dir / "native/libProbe.dylib"
            subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", str(library)], check=True)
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
