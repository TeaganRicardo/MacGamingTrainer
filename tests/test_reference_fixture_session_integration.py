# mgt-test: macos native.reference_fixture_session_integration reference_fixture_session_integration_ok

from macos_fixture_policy import launch_fixture, FixtureWorker, native_numeric_contract
from cheat_catalog_contract import catalog_rows_contract
from core_journey_budgets import JOURNEY_BUDGETS
from swift_fixture_layout import main_actor_entrypoint
from swiftpm_offline_fixture import build_offline_fixture
from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project, stage_project, swift_source
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


ROOT = Path(__file__).resolve().parents[1]

# Linux contracts discover every portable test automatically. This integration
# intentionally compiles SwiftUI/AppKit and runs a real Host backend process.
if sys.platform != "darwin":
    print("reference_fixture_session_integration_macos_only")
    raise SystemExit(0)

SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

harness = r"""
import AppKit
import Foundation
import SwiftUI

@MainActor
enum ReferenceFixtureLocalizationProbe {
    static func hostGameLibrary(using localization: TrainerLocalizationStore) -> String {
        localization.localized("host.gameLibrary")
    }

    static func hostConnectionStatus(
        connected: Bool,
        using localization: TrainerLocalizationStore
    ) -> String {
        localization.presentation(connected ? "host.connected" : "host.disconnected")
    }
}

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

"""

journey = r"""
let args = CommandLine.arguments
if args.count != 6 { fail("expected manifest, Swift worker, target PID, journey mode and Python test driver") }
let descriptor = ReferenceFixtureGameModule.descriptor
if !descriptor.targetBundleIdentifier.isEmpty { fail("suffix-only variant gained a Bundle ID") }
let monitor = TrainerTargetProcessMonitor(processName: descriptor.targetProcessName,
    bundleIdentifier: descriptor.targetBundleIdentifier,
    executablePathSuffix: descriptor.targetExecutablePathSuffix)
if args[3] == "absent" {
    if monitor.isRunning { fail("same-name unrelated executable was recognized as the reference target") }
} else if monitor.targetObservation.processIdentifier != pid_t(Int32(args[3])!) {
    fail("generated suffix-only descriptor did not recognize its exact target process")
}
if args[4] == "identity-only" { print("reference_suffix_identity_ok"); exit(0) }
if !descriptor.supportsSaveManagement || ReferenceFixtureGameModule.managedBackupEditor == nil {
    fail("The reference module must expose both save management and its backup editor")
}

// Exercise the actual connection card's callbacks without launching a game.
// The Host chooses placement and state; an optional module launch action is
// used only when the target is absent and the backend is available.
var selectedActions: [String] = []
func connectionCard(backend: Bool = true, connected: Bool = false,
                    running: Bool = false, supportsLaunch: Bool = true) -> TrainerConnectionStatusCard {
    TrainerConnectionStatusCard(
        connected: connected,
        backendAvailable: backend, actionsEnabled: true, restartEnabled: true,
        onRefresh: { selectedActions.append("refresh") },
        onPrimary: { selectedActions.append(connected ? "disconnect" : "connect") },
        onRestart: { selectedActions.append("restart") }, targetRunning: running,
        onLaunch: supportsLaunch ? { @MainActor in selectedActions.append("launch") } : nil
    )
}
for (card, title) in [
    (connectionCard(), "host.launchGame"),
    (connectionCard(running: true), "host.connectGame"),
    (connectionCard(connected: true, running: true), "host.disconnectGame"),
    (connectionCard(backend: false), "host.restartBackend"),
    (connectionCard(supportsLaunch: false), "host.connectGame"),
] {
    if card.primaryActionTitleKey != title { fail("connection action label does not match target state") }
    card.performPrimaryAction()
}
if selectedActions != ["launch", "connect", "disconnect", "restart", "connect"] {
    fail("connection card routed to the wrong module/Host action: \(selectedActions)")
}

// Exercise universal connectionMode + primaryActionOverride + !backendAvailable precedence
// plus TrainerProfileEntry decoding.
let decodedProfiles = try JSONDecoder().decode(
    [TrainerProfileEntry].self,
    from: Data(#"[{"name":"Alpha","updatedAt":"Now"},{"id":"explicit","name":"Beta"}]"#.utf8)
)
if decodedProfiles != [
    TrainerProfileEntry(id: "Alpha", name: "Alpha", updatedAt: "Now"),
    TrainerProfileEntry(id: "explicit", name: "Beta", updatedAt: ""),
] {
    fail("TrainerProfileEntry decoding mismatch: \(decodedProfiles)")
}

var overrides: [String] = []
let overrideActionCard = TrainerConnectionStatusCard(
    connected: false,
    backendAvailable: true,
    actionsEnabled: true,
    restartEnabled: true,
    onRefresh: {},
    onPrimary: { overrides.append("primary") },
    onRestart: { overrides.append("restart") },
    targetRunning: false,
    onLaunch: nil,
    connectionMode: .launchOwned,
    primaryActionOverride: .action(title: TrainerTextToken(key: "host.connectGame"), enabled: true),
    onPrimaryOverride: { overrides.append("override") }
)
overrideActionCard.performPrimaryAction()

let backendDownOverridesOverride = TrainerConnectionStatusCard(
    connected: false,
    backendAvailable: false,
    actionsEnabled: false,
    restartEnabled: true,
    onRefresh: {},
    onPrimary: { overrides.append("primary") },
    onRestart: { overrides.append("restart") },
    targetRunning: false,
    onLaunch: nil,
    connectionMode: .offlineOnly,
    primaryActionOverride: .unavailable(
        title: TrainerTextToken(key: "host.connectGame"),
        reason: TrainerTextToken(key: "host.gameLibrary")
    ),
    onPrimaryOverride: { overrides.append("override") }
)
if backendDownOverridesOverride.primaryActionTitleKey != "host.restartBackend" {
    fail("!backendAvailable did not keep host.restartBackend title precedence")
}
backendDownOverridesOverride.performPrimaryAction()
if overrides != ["override", "restart"] {
    fail("unexpected override/restart dispatch order: \(overrides)")
}
let backendWorkerURL = URL(fileURLWithPath: args[2])
let testPythonURL = URL(fileURLWithPath: args[5])

guard let temporaryHome = ProcessInfo.processInfo.environment["HOME"] else { fail("HOME is not set") }
func testLog(_ name: String) -> TrainerLogSink {
    TrainerLogSink(url: URL(fileURLWithPath: temporaryHome).appendingPathComponent(name))
}
func logContents(_ sink: TrainerLogSink) -> String {
    sink.flush()
    return (try? String(contentsOf: sink.currentLogURL(), encoding: .utf8)) ?? ""
}

let missingSession = TrainerBackendSession(
    client: BackendClient(process: BackendProcess(executableURL: testPythonURL, argumentsPrefix: ["-u"]))
)
let missingLog = testLog("missing.log")
let missingContext = TrainerGameContext<ReferenceFixtureGameModule>(
    session: missingSession, backendScriptURL: URL(fileURLWithPath: "/definitely/missing/mgt-backend.py"),
    logSink: missingLog
)
let missingModel = missingContext.model
guard waitUntil(1.0, { missingModel.backendStatus.errorCode != nil }) else {
    fail("missing backend startup failure was not surfaced")
}
if missingModel.backendStatus.errorCode != "backend_start_failed" {
    fail("missing backend startup failure identity changed")
}
if missingModel.backendStatus.error.contains("/definitely/missing") {
    fail("startup diagnostic path leaked into user presentation")
}
if !logContents(missingLog).contains("/definitely/missing") {
    fail("startup diagnostic detail did not reach logging")
}

// A session whose startup failed before recording a configuration cannot
// restart, so the Host must not offer an action that would do nothing.
if missingContext.backendRestartAllowed || missingContext.connectionStatusCard(onLaunch: nil).primaryActionEnabled {
    fail("Host offered a restart that a never-configured session cannot perform")
}

// A worker that keeps exiting exhausts the session's bounded recovery. That
// unavailable state is exactly when the Host must keep restart reachable. The
// first worker drops the startup status reply. Keep automatic Connect out
// of this read-only case; the unconfirmed Gold write is exercised below.
let exitingScript = URL(fileURLWithPath: temporaryHome).appendingPathComponent("mgt-exiting-backend.py")
let exhaustedSession = TrainerBackendSession(
    client: BackendClient(process: BackendProcess(executableURL: testPythonURL, argumentsPrefix: ["-u"]))
)
let exhaustedContext = TrainerGameContext<ReferenceFixtureGameModule>(
    session: exhaustedSession, backendScriptURL: exitingScript, logSink: testLog("exhausted.log"),
    targetMonitor: TrainerTargetProcessMonitor(snapshot: {
        TrainerTargetObservation(isRunning: false, launchGeneration: 0)
    })
)
let exhaustedModel = exhaustedContext.model
func waitForExhaustedBackend(_ stage: String) {
    guard waitUntil(15.0, {
        let status = exhaustedModel.backendStatus
        return !status.backendAvailable && !status.busy && status.errorCode != nil
    }) else {
        fail("exiting backend did not exhaust recovery (\(stage)): \(exhaustedModel.backendStatus)")
    }
}
// `TrainerBackendSession.restart()` synchronously marks the session busy with
// the restart operation and clears any earlier notice, so a new request is
// distinguishable from a previous cycle's "restarted" notice.
func requireRestartRequested(_ stage: String) {
    let status = exhaustedSession.currentStatus
    guard status.busy, status.operation.key == "host.restartBackend", status.notice.isEmpty else {
        fail("\(stage) did not reach the backend session: \(status)")
    }
}
waitForExhaustedBackend("startup")
let interrupted = try String(contentsOf: exitingScript.appendingPathExtension("command"), encoding: .utf8)
guard interrupted == "status", !exhaustedSession.currentStatus.requiresTargetRestart
else { fail("interrupted startup read unexpectedly locked the target: \(interrupted)") }
// The module request gate is false exactly while the backend is down; it must
// not disable either Host recovery path.
if exhaustedModel.hostActionsEnabled {
    fail("an unavailable backend unexpectedly accepts module requests")
}
let manualRestart = MainActor.assumeIsolated { () -> (title: String, enabled: Bool) in
    let card = exhaustedContext.connectionStatusCard(onLaunch: nil)
    let result = (card.primaryActionTitleKey, card.primaryActionEnabled)
    if result.1 {
        card.performPrimaryAction()
        requireRestartRequested("restart action")
    }
    return result
}
if manualRestart.title != "host.restartBackend" || !manualRestart.enabled {
    fail("Host restart action is unreachable for an unavailable backend: \(manualRestart)")
}
if exhaustedSession.currentStatus.requiresTargetRestart {
    fail("worker restart turned a lost status reply into a target write")
}

// InMemoryDefaults (tests/fixtures/swift) keeps this harness off the real
// preferences directory; a real suite there cannot be cleaned up afterwards.
let localizationDefaults = InMemoryDefaults()

let session = TrainerBackendSession(
    client: BackendClient(process: BackendProcess(executableURL: backendWorkerURL, argumentsPrefix: []))
)
let capturedLog = testLog("reference.log")
var fixtureTarget = monitor.targetObservation
let fixtureMonitor = TrainerTargetProcessMonitor(snapshot: { fixtureTarget })
let context = TrainerGameContext<ReferenceFixtureGameModule>(
    session: session, backendScriptURL: URL(fileURLWithPath: args[1]), logSink: capturedLog,
    targetMonitor: fixtureMonitor,
    makeModel: { ReferenceFixtureModel(services: $0, defaults: localizationDefaults) }
)
let model = context.model

// This wait measures a subprocess round trip -- spawn the backend script,
// complete the JSONL hello, receive the protocol versions -- unlike every other
// wait in this harness, which observes a state flip. A 3s budget failed roughly
// one run in three on a loaded machine, and on a CI runner that has just
// compiled Swift for the preceding tests, which is the same 1-in-3 failure. The
// predicate is unchanged and still exact: a backend that never reports 6 and 1
// still fails, only later.
let handshakeBudget: TimeInterval = 30.0
guard waitUntil(handshakeBudget, {
    session.isStarted
        && model.backendAvailable
        && model.backendStatus.backendProtocolVersion == 6
        && model.backendStatus.backendModuleProtocolVersion == 1
}) else {
    // A slow runner and a wedged backend must not produce the same message, or
    // this cannot be triaged without a local reproduction.
    let lastLog = logContents(capturedLog).split(separator: "\n").last ?? "<none>"
    let detail = "within \(handshakeBudget)s status=\(model.backendStatus)"
        + " sessionStarted=\(session.isStarted) sessionRunning=\(session.isRunning)"
        + " lastLog=\(lastLog)"
    fail("reference model did not start the injected Host backend session \(detail)")
}

if model.connected { fail("fixture must start disconnected") }
if model.enabled { fail("fixture must start disabled") }

var failureDone: Bool? = nil
session.send(
    "fail",
    operation: "Reference failure",
    completion: { failureDone = $0 }
)
guard waitUntil(2.0, { failureDone != nil && !model.backendStatus.busy }) else {
    fail("reference failure did not complete")
}
if failureDone != false { fail("reference failure unexpectedly succeeded") }
if model.backendStatus.errorCode != "reference_failure" { fail("reference error identity was not preserved") }
if model.backendStatus.error != "referenceFixture.error.failed" { fail("reference presentation key did not reach Host status") }
if model.backendStatus.errorArguments != ["Fixture Game", "42"] { fail("reference presentation arguments did not reach Host status") }
if model.backendStatus.error.contains("reference fixture diagnostic detail") {
    fail("diagnostic detail leaked into user presentation")
}
if !logContents(capturedLog).split(separator: "\n").contains(where: {
    $0.contains("reference_failure") && $0.contains("reference fixture diagnostic detail")
}) {
    fail("reference diagnostic detail did not reach Host logging")
}

context.performConnectionAction()
guard waitUntil(2.0, { model.connected && !model.busy }) else {
    fail("connect did not round-trip through the real session")
}
model.connectFromHost(reason: .manual)
if model.busy { fail("an explicit connect on an existing connection dispatched work") }

model.setEnabled(true)
guard waitUntil(2.0, { model.enabled && !model.busy }) else {
    fail("set_enabled did not update model from backend reply")
}

// Prove the model observes the same Host-owned session even when the request
// originates outside the model helper.
var directCompletion: Bool? = nil
session.send(
    "set_enabled",
    params: ["value": false],
    operation: "direct session mutation",
    completion: { directCompletion = $0 }
)
guard waitUntil(2.0, { directCompletion != nil && model.enabled == false }) else {
    fail("model is not projecting replies from the injected session")
}
if directCompletion != true { fail("direct session request failed") }

// A desired edit queues behind the request in flight. The toggle shows the
// newest queued value as pending, never as observed, until its own request settles.
let queuedTheme = TrainerTheme.standard
let queuedLocalization = TrainerLocalizationStore(defaults: localizationDefaults)
func toggleState() -> TrainerFeatureControlState {
    model.featurePresentation(ReferenceFixtureCheats.sampleFeature)
        .trainerControlState(using: queuedTheme, localization: queuedLocalization)
}
model.setEnabled(true)
if !model.busy || model.featureUnavailableReason != nil || !toggleState().isInteractive {
    fail("a desired edit waited for the request in flight")
}
model.setEnabled(false)
model.setEnabled(true)
let queuedToggle = toggleState()
if model.enabled || !queuedToggle.isOn || queuedToggle.indicatorColor != queuedTheme.accent
    || !queuedToggle.helpText.isEmpty {
    fail("the toggle did not show its newest queued value as pending")
}
guard waitUntil(2.0, { model.enabled && !model.busy }) else {
    fail("fixture could not re-enable through session")
}
// Nothing stays queued: the toggle follows the next observed value, then the
// fixture is put back to what the backend holds.
model.applyBackendPayload(["enabled": false])
if toggleState().isOn || model.featureEnabled {
    fail("a settled request stayed queued over the observed value")
}
model.applyBackendPayload(["enabled": true])

let protocolBeforeLanguageChange = model.backendStatus.backendProtocolVersion
let localizationContractPassed = MainActor.assumeIsolated {
    let localization = TrainerLocalizationStore(defaults: localizationDefaults)
    guard ReferenceFixtureLocalizationProbe.hostGameLibrary(using: localization) == "游戏库" else {
        return false
    }
    guard ReferenceFixtureLocalizationProbe.hostConnectionStatus(connected: false, using: localization) == "未连接" else {
        return false
    }
    localization.language = .en
    guard ReferenceFixtureLocalizationProbe.hostGameLibrary(using: localization) == "Game Library" else {
        return false
    }
    guard ReferenceFixtureLocalizationProbe.hostConnectionStatus(connected: true, using: localization) == "Connected" else {
        return false
    }
    guard localizationDefaults.string(forKey: TrainerLocalizationStore.userDefaultsKey) == "en" else {
        return false
    }
    // A module-owned namespace resolves through the same store, proving Core
    // needs no game-specific table. The fixture module supplies its own prefix
    // and resolver, so register exactly what a real module would.
    localization.registerModulePresentation(
        prefix: ReferenceFixtureGameModule.presentationKeyPrefix
    ) { key, arguments, language in
        ReferenceFixtureGameModule.presentationText(key: key, arguments: arguments, language: language)
    }
    guard localization.string(TrainerTextToken(key: "referenceFixture.connected")) == "Fixture Connected" else {
        return false
    }
    guard localization.presentation("referenceFixture.operable") == "Fixture Ready" else {
        return false
    }
    // The key the backend emits on a typed failure must resolve in the
    // fixture's OWN table, with its arguments filled. A key that only travels
    // the wire proves the envelope, not the seam.
    let rendered = localization.string(TrainerTextToken(
        key: "referenceFixture.error.failed", arguments: ["Fixture Game", "42"]))
    guard rendered == "Fixture request failed (Fixture Game, 42)." else {
        return false
    }
    guard localization.string(TrainerTextToken(key: "host.gameLibrary")) == "Game Library" else {
        return false
    }
    let sections = ReferenceFixtureGameModule.workbenchSections(model: model)
    guard sections.map(\.id) == [
        "reference_fixture-workbench-values",
        "reference_fixture-workbench-common",
        "reference_fixture-workbench-management",
    ],
          localization.string("referenceFixture.section.values") == "Values",
          localization.string("referenceFixture.section.common") == "Common Controls",
          localization.string("referenceFixture.section.management") == "Game Management" else {
        return false
    }
    guard model.connectionMode == .attachable, model.primaryConnectionAction == nil else {
        return false
    }
    model.searchQuery = " "
    guard let searchCatalog = ReferenceFixtureGameModule.workbenchSearch(model: model) else {
        return false
    }
    let items = searchCatalog.search("", localization)
    verifyCheatCatalog(searchIDs: items.map(\.id))
    guard items.map(\.id) == [
        "referenceFixture.search.gold",
        "referenceFixture.search.profiles",
        "referenceFixture.search.sampleScale",
        "referenceFixture.search.sampleChance",
        "referenceFixture.search.sampleFeature",
        "referenceFixture.search.goldPreset",
        "referenceFixture.search.saveEditor",
        "referenceFixture.search.diagnostics",
    ],
          items.map(\.sectionID) == Array(repeating: sections[0].id, count: 4) + sections.dropFirst().flatMap({ [$0.id, $0.id] }),
          searchCatalog.search("feature reference", localization).map(\.id) == ["referenceFixture.search.sampleFeature"],
          items.allSatisfy({ $0.isAvailable && $0.unavailableReason == nil }) else {
        return false
    }
    model.searchQuery = ""
    let groups = context.managementGroups(localization: localization)
    guard groups.map(\.id) == ["daily", "settings", "maintenance"],
          groups.flatMap(\.actions).map(\.id) == [
              "refreshStatus",
              "saveEditor",
              "saveManagement",
              "disableAll",
              "profiles",
              "shortcuts",
              "log",
              "diagnostics",
              "logHistory",
              "clearLogs",
          ],
          groups.map(\.title) == [
              localization.localized("host.manage.daily"),
              localization.localized("host.manage.settings"),
              localization.localized("host.manage.maintenance"),
          ] else {
        return false
    }
    return TrainerLocalizationStore(defaults: localizationDefaults).language == .en
}
if !localizationContractPassed {
    fail("reference fixture did not preserve the Host live/persisted localization contract")
}
if !model.connected || !model.enabled {
    fail("presentation language changed fixture runtime state")
}
if model.backendStatus.backendProtocolVersion != protocolBeforeLanguageChange || protocolBeforeLanguageChange != 6 {
    fail("presentation language changed protocol identity")
}

// Drive the same AppKit field and popup as a copied workbench, against the staged worker.
do {
    _ = NSApplication.shared.setActivationPolicy(.prohibited)
    let localization = TrainerLocalizationStore(defaults: localizationDefaults)
    context.registerPresentation(localization)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 720),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: ReferenceFixtureContent(model: model)
        .environmentObject(localization).trainerTheme(.standard))
    window.contentView = host
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    func controls() -> [NSView] {
        host.layoutSubtreeIfNeeded()
        return views(host)
    }
    func field(_ label: String) -> NSTextField? {
        controls().compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == label }
    }
    func picker() -> NSPopUpButton? {
        controls().compactMap { $0 as? NSPopUpButton }.first { $0.identifier?.rawValue == "referenceFixture.goldPreset" }
    }
    func option(_ id: String) -> NSMenuItem? {
        picker()?.itemArray.first { ($0.representedObject as? String) == id }
    }
    guard let catalog = ReferenceFixtureGameModule.workbenchSearch(model: model) else { fail("missing search") }
    for (language, caption, preset) in [(TrainerPresentationLanguage.zhCN, "金币", "设置金币"), (.en, "Gold", "Set Gold")] {
        localization.language = language
        guard waitUntil(3, { field(caption)?.stringValue == "0" && picker()?.accessibilityLabel() == preset }) else {
            fail("the field and preset did not render in \(language)")
        }
        let items = catalog.search("", localization).filter { $0.title == caption || $0.title == preset }
        guard items.count == 2, items.allSatisfy({ $0.isAvailable }) else { fail("missing gold destinations") }
        items.forEach { $0.onNavigate() }
        if model.busy || model.gold != 0 { fail("navigating dispatched a gold command") }
    }
    guard waitUntil(3, {
        guard let badge = FixtureBadgeProbe.widths[model.shortcutText(.toggleFeature)],
              let reserved = FixtureBadgeProbe.widths[""] else { return false }
        return badge > 0 && abs(badge - reserved) < 0.5
    }) else { fail("shortcut and unbound picker lanes differ: \(FixtureBadgeProbe.widths)") }
    // Exercise the same visible controls in both languages, not just their transport values.
    for (language, scale, chance) in [(TrainerPresentationLanguage.zhCN, "示例缩放", "示例概率"), (.en, "Sample scaling", "Sample probability")] {
        localization.language = language
        let scaleLabel = localization.string("host.percent.accessibility", arguments: [scale])
        let chanceLabel = localization.string("host.percent.accessibility", arguments: [chance])
        guard waitUntil(3, { field(scaleLabel) != nil && field(chanceLabel) != nil }) else { fail("percent fields missing") }
        func editPercent(_ label: String, _ draft: String) {
            guard let input = field(label) else { fail("missing percent control: " + label) }
            input.selectText(nil)
            guard let editor = input.currentEditor() as? NSTextView else { fail("no active percent editor") }
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            guard window.makeFirstResponder(nil) else { fail("percent editor did not resign") }
        }
        editPercent(scaleLabel, "１５０％")
        guard waitUntil(3, { !model.busy && model.percentObservations[.scale] == 1.5 && field(scaleLabel)?.stringValue == "150" })
            else { fail("percent edit did not round trip") }
        editPercent(chanceLabel, "150%")
        guard !model.busy && model.percentObservations[.chance] == 25 else { fail("invalid absolute probability changed state") }
        editPercent(scaleLabel, language == .en ? "100%" : " ")
        guard waitUntil(3, { !model.busy && model.percentObservations[.scale] == 1 }) else { fail("neutral reset not confirmed") }
    }
    func typeGold(_ text: String) {
        guard let input = field("Gold") else { fail("missing Gold") }
        input.selectText(nil)
        guard let editor = input.currentEditor() as? NSTextView else { fail("missing Gold editor") }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    }
    func edit(_ text: String) {
        typeGold(text)
        guard window.makeFirstResponder(nil) else { fail("Gold editor did not resign") }
    }
    edit("10000")
    guard !model.busy, model.gold == 0, field("Gold")?.stringValue == "0",
          field("Gold")?.accessibilityHelp() == localization.string("referenceFixture.error.goldRange", arguments: ["0", "9999"])
    else { fail("invalid Gold was dispatched or not explained") }
    edit("100")
    guard waitUntil(3, { model.gold == 100 && !model.busy && option("100")?.isEnabled == false
        && option("500")?.isEnabled == true && field("Gold")?.stringValue == "100" })
    else { fail("the numeric edit did not update the observed preset") }
    guard let item = option("500"), let action = item.action,
          NSApp.sendAction(action, to: item.target, from: item),
          waitUntil(3, { model.gold == 500 && !model.busy && field("Gold")?.stringValue == "500"
              && option("500")?.isEnabled == false })
    else { fail("a native preset selection did not round-trip to the numeric field") }
    let goldFolder = URL(fileURLWithPath: temporaryHome)
    let readGate = goldFolder.appendingPathComponent("hold-gold-refresh")
    let writeGate = goldFolder.appendingPathComponent("hold-gold-write")
    func percentWrites() -> [String] {
        let log = try? String(contentsOf: goldFolder.appendingPathComponent("percent-writes"), encoding: .utf8)
        return (log ?? "").split(separator: "\n").map(String.init)
    }
    let scaleWrites = Array(repeating: "set_sample_scale", count: 4)
    guard percentWrites() == scaleWrites else { fail("invalid or duplicate percent write") }
    let scaleLabel = localization.string("host.percent.accessibility", arguments: ["Sample scaling"])
    guard let scaleInput = field(scaleLabel) else { fail("missing scale field") }
    for composition in [false, true] {
        scaleInput.selectText(nil)
        guard let cancelled = scaleInput.currentEditor() as? NSTextView else { fail("missing percent editor") }
        let range = NSRange(location: 0, length: (cancelled.string as NSString).length)
        if composition {
            cancelled.setMarkedText("75", selectedRange: NSRange(location: 2, length: 0), replacementRange: range)
            guard cancelled.hasMarkedText() else { fail("missing percent composition") }
        } else {
            cancelled.insertText("75", replacementRange: range)
        }
        // An IME owns Escape until composition ends. The first Escape
        // must not dispatch an edit or require the field to lose focus.
        cancelled.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        if composition, scaleInput.currentEditor() != nil {
            guard !model.busy, percentWrites() == scaleWrites else { fail("dispatch during composition") }
            cancelled.unmarkText()
            cancelled.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        }
        guard waitUntil(2, { scaleInput.currentEditor() == nil }) else { fail("percent editor retained focus after cancel") }
        guard percentWrites() == scaleWrites, model.percentObservations[.scale] == 1 else {
            fail("cancelled percent draft was applied")
        }
    }
    scaleInput.selectText(nil)
    guard let editor = scaleInput.currentEditor() as? NSTextView else { fail("no scale editor") }
    editor.insertText("125%", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    try Data().write(to: readGate)
    model.refreshFromHost()
    guard waitUntil(3, { model.busy && FileManager.default.fileExists(atPath: goldFolder.appendingPathComponent("gold-refresh-started").path) }),
          scaleInput.currentEditor()?.string == "125%", window.makeFirstResponder(nil),
          percentWrites() == scaleWrites, model.percentObservations[.scale] == 1 else { fail("refresh replaced the percent draft") }
    try FileManager.default.removeItem(at: readGate)
    guard waitUntil(3, { !model.busy && model.percentObservations[.scale] == 1.25 }),
          percentWrites() == scaleWrites + ["set_sample_scale"] else { fail("lost or duplicated percent commit") }
    model.editPercent(.scale, encoded: 1, generation: model.editGeneration)
    guard waitUntil(3, { !model.busy && model.percentObservations[.scale] == 1 }) else { fail("scale reset failed") }
    func goldWrites() -> [Int] {
        let url = goldFolder.appendingPathComponent("gold-writes")
        let log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return log.split(separator: "\n").compactMap { Int($0) }
    }
    func holdGoldRead(_ draft: String) throws {
        guard waitUntil(3, { !model.busy && field("Gold")?.isEnabled == true }) else { fail("Gold not editable") }
        let started = goldFolder.appendingPathComponent("gold-refresh-started")
        try? FileManager.default.removeItem(at: started)
        try Data().write(to: readGate)
        typeGold(draft)
        model.refreshFromHost()
        guard waitUntil(3, {
            model.busy && picker()?.isEnabled == false && FileManager.default.fileExists(atPath: started.path)
        }), field("Gold")?.currentEditor()?.string == draft else { fail("status read retired Gold") }
    }
    try holdGoldRead("77")
    try FileManager.default.removeItem(at: readGate)
    guard waitUntil(3, { !model.busy && picker()?.isEnabled == true }),
          model.gold == 500, field("Gold")?.currentEditor()?.string == "77"
    else { fail("refresh lost the preset or replaced the same-owner draft") }
    (field("Gold")?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    guard !model.busy && field("Gold")?.stringValue == "500" else { fail("cancel did not restore Gold") }

    var expectedWrites = [100, 500]
    guard goldWrites() == expectedWrites else { fail("invalid or cancelled input wrote to the worker") }
    for (value, useReturn) in [(77, false), (500, true)] {
        let observed = model.gold!
        try Data().write(to: writeGate)
        try holdGoldRead(String(value))
        if useReturn {
            (field("Gold")?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        } else if !window.makeFirstResponder(nil) { fail("Gold could not resign during a read") }
        guard field("Gold")?.currentEditor() == nil, field("Gold")?.stringValue == String(observed),
              model.gold == observed, goldWrites() == expectedWrites else { fail("Gold changed during the read") }
        try FileManager.default.removeItem(at: readGate)
        expectedWrites.append(value)
        guard waitUntil(3, { goldWrites() == expectedWrites }),
              model.busy, model.gold == observed, field("Gold")?.stringValue == String(observed)
        else { fail("Gold edit was lost, duplicated or shown before the receipt") }
        try FileManager.default.removeItem(at: writeGate)
        guard waitUntil(3, {
            !model.busy && model.gold == value && field("Gold")?.stringValue == String(value)
                && field("Gold")?.isEnabled == true && picker()?.isEnabled == true
        }), goldWrites() == expectedWrites else { fail("Gold did not round-trip once") }
    }
    for action in ["unchanged", "escape", "replace", "composition"] {
        try holdGoldRead(action == "unchanged" ? "500" : "98")
        guard let editor = field("Gold")?.currentEditor() as? NSTextView else { fail("missing editor") }
        if action == "escape" {
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        } else if action == "composition" {
            editor.setMarkedText("55", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            guard editor.hasMarkedText() else { fail("missing marked Gold draft") }
        } else if !window.makeFirstResponder(nil) { fail("Gold did not resign") }
        if action == "replace" || action == "composition" {
            model.hostTargetLifetimeChanged(observation: fixtureTarget)
            model.applyBackendPayload(["connected": true, "gold": 500])
        }
        guard waitUntil(3, { field("Gold")?.currentEditor() == nil }) else { fail("retired editor survived") }
        try FileManager.default.removeItem(at: readGate)
        guard waitUntil(3, {
            !model.busy && model.gold == 500 && field("Gold")?.stringValue == "500"
                && field("Gold")?.isEnabled == true && picker()?.isEnabled == true
        }), goldWrites() == expectedWrites else { fail("Gold write after \(action)") }
    }

    // Two owners can return the same value in one render pass.
    guard let oldMenu = picker(), let previousOption = option("100"), previousOption.isEnabled,
          let retainedTarget = previousOption.target, let oldAction = previousOption.action
    else { fail("missing old preset action") }
    typeGold("88")
    model.hostTargetLifetimeChanged(observation: fixtureTarget)
    model.applyBackendPayload(["connected": true, "gold": 500])
    guard !model.busy, waitUntil(3, {
        field("Gold")?.currentEditor() == nil && field("Gold")?.stringValue == "500"
            && picker().map { $0 !== oldMenu } == true
    }) else { fail("a replacement target inherited the abandoned draft or menu") }
    guard NSApp.sendAction(oldAction, to: retainedTarget, from: previousOption),
          !model.busy && model.gold == 500 else { fail("old menu action reached a new target") }
}

// Exercise remaining Host services: typed command binding, shortcuts, profile store, feedback, diagnostics.
if !ReferenceFixtureCommand.setEnabled.offlineIntent(connected: false)
    || ReferenceFixtureCommand.setEnabled.requiresTrustedTarget(connected: false)
    || !ReferenceFixtureCommand.setEnabled.requiresTrustedTarget(connected: true)
    || ReferenceFixtureCommand.diagnostics.requiresTrustedTarget(connected: true)
{
    fail("typed ReferenceFixtureCommand binding flags regressed")
}

model.reportSampleFeedback(argument: "42")
if context.feedback.currentIssues.first?.text != TrainerTextToken(key: "referenceFixture.issue.sample", arguments: ["42"])
    || context.feedback.notice?.text != TrainerTextToken(key: "referenceFixture.issue.sample", arguments: ["42"])
{
    fail("reference fixture feedback center integration failed")
}
model.clearSampleFeedback()
if !context.feedback.currentIssues.isEmpty || context.feedback.notice != nil {
    fail("reference fixture feedback center cleanup failed")
}

let defaultChord = model.shortcutText(.toggleFeature)
let customChord = HotkeyChord(keyCode: 23, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "5")
let versionKey = "reference_fixture.shortcut.layoutVersion"
guard localizationDefaults.integer(forKey: versionKey) == 1 else { fail("missing local shortcut version") }
localizationDefaults.set(true, forKey: versionKey)
model.applyBackendPayload(["shortcuts": ["_layoutVersion": 1, "toggleFeature": customChord.payload]])
guard model.shortcutEditingUnavailableKey == "host.hotkeys.layoutUnavailable",
      model.profileShortcutWarning?.key == "host.hotkeys.layoutUnavailable",
      model.setShortcut(.toggleFeature, chord: customChord) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
      model.shortcutText(.toggleFeature) == defaultChord
else { fail("Reference accepted an unreadable local layout") }
localizationDefaults.set(1, forKey: versionKey)
model.clearProfileShortcutWarning()
if model.setShortcut(.toggleFeature, chord: customChord) != .applied
    || model.shortcutText(.toggleFeature) != "⌃⌥5"
    || model.setShortcut(.toggleFeature, chord: TrainerHotkeyLayout.disableAllChord) != .conflict(actionID: ReferenceFixtureShortcutAction.disableAll.rawValue)
{
    fail("reference fixture shortcut store integration failed")
}

var decodedManagement: [String] = []
model.testDecodedManagementDidApply = { command, current in decodedManagement.append("\(command):\(current)") }
var savedProfileOK: Bool? = nil
model.saveProfile("fixture-preset") { savedProfileOK = $0 }
guard waitUntil(2.0, { savedProfileOK == true && model.profiles.map(\.name) == ["fixture-preset"] }) else {
    fail("reference fixture profile save failed")
}
model.resetShortcuts()
if model.shortcutText(.toggleFeature) != defaultChord {
    fail("reference fixture shortcut reset failed")
}
let oldEditGeneration = model.editGeneration
model.loadProfile("fixture-preset")
guard waitUntil(2.0, { !model.busy && model.shortcutText(.toggleFeature) == "⌃⌥5" }) else {
    fail("reference fixture profile load did not restore shortcuts")
}

model.editPercent(.scale, encoded: 2, generation: oldEditGeneration)
guard !model.busy, model.percentObservations[.scale] == 1 else { fail("stale percent edit after profile load") }

// Hold a real load reply across target replacement. The profile inventory and
// shortcuts remain independent; its deliberately old connection state must be rejected.
model.resetShortcuts()
model.applyBackendPayload(["profiles": [[String: Any]]()])
let profileGate = URL(fileURLWithPath: temporaryHome).appendingPathComponent("hold-reference-profile")
let profileReady = URL(fileURLWithPath: temporaryHome).appendingPathComponent("reference-profile-ready")
do { try Data().write(to: profileGate) } catch { fail("could not hold reference profile reply") }
var staleConnectionApplied = false
model.testConnectionDidSet = { if !$0 { staleConnectionApplied = true } }
model.loadProfile("fixture-preset")
guard waitUntil(2.0, { FileManager.default.fileExists(atPath: profileReady.path) }) else {
    fail("reference profile reply was not held")
}
fixtureTarget = TrainerTargetObservation(isRunning: true,
    launchGeneration: fixtureTarget.launchGeneration + 1,
    processIdentifier: (fixtureTarget.processIdentifier ?? 1000) + 1)
fixtureMonitor.refresh()
do { try FileManager.default.removeItem(at: profileGate) } catch { fail("could not release reference profile reply") }
guard waitUntil(2.0, { !model.busy && model.shortcutText(.toggleFeature) == "⌃⌥5"
    && model.profiles.map(\.name) == ["fixture-preset"] }) else {
    fail("target replacement discarded independent Profile metadata")
}
model.testConnectionDidSet = nil
if staleConnectionApplied || !model.connected || !model.enabled {
    fail("stale Profile connection state reached the current target")
}
model.deleteProfile("fixture-preset")
guard waitUntil(2.0, { !model.busy && model.profiles.isEmpty }) else {
    fail("reference fixture profile delete failed")
}
guard decodedManagement == ["save_profile:true", "load_profile:true", "load_profile:false", "delete_profile:true"] else {
    fail("Profile replies did not use typed decoding with current/stale classifications: \(decodedManagement)")
}

var exportedBundleData: Data? = nil
var exportedFilename: String? = nil
let searchLocalization = TrainerLocalizationStore(defaults: localizationDefaults)
context.registerPresentation(searchLocalization)
func rejectStaleDiagnosticsExport(_ stage: String) {
    let gate = URL(fileURLWithPath: temporaryHome).appendingPathComponent("hold-reference-diagnostics")
    let ready = URL(fileURLWithPath: temporaryHome).appendingPathComponent("reference-diagnostics-ready")
    try? FileManager.default.removeItem(at: ready)
    do { try Data().write(to: gate) } catch { fail("could not hold diagnostics reply") }
    model.refreshFromHost()
    guard waitUntil(2.0, { !model.busy && model.gold != nil }) else { fail("missing current gold observation") }
    context.feedback.clearNotice()
    var savedStaleReport = false
    model.exportDiagnostics { _, _, done in savedStaleReport = true; done(.saved) }
    guard waitUntil(2.0, { FileManager.default.fileExists(atPath: ready.path) }) else {
        fail("diagnostics export reply was not held (\(stage))")
    }
    guard let catalog = ReferenceFixtureGameModule.workbenchSearch(model: model),
          context.resolvedManagementCatalog(localization: searchLocalization)?.diagnostics?.isEnabled == false else {
        fail("busy diagnostics control could not be resolved (\(stage))")
    }
    for (language, reason) in [
        (TrainerPresentationLanguage.en, "Wait for the backend to finish the current operation."),
        (.zhCN, "请等待后端完成当前操作。"),
    ] {
        searchLocalization.language = language
        let items = catalog.search("", searchLocalization)
        // The profile count, the queueable toggle and the independent Save
        // Editor entry stay reachable.
        let availableIDs = ["referenceFixture.search.profiles", "referenceFixture.search.sampleFeature",
                            "referenceFixture.search.saveEditor"]
        let controls = items.filter { !availableIDs.contains($0.id) }
        let toggle = model.featurePresentation(ReferenceFixtureCheats.sampleFeature)
            .trainerControlState(using: .standard, localization: searchLocalization)
        guard toggle.isInteractive, toggle.helpText != reason,
              items.count == 8, controls.count == 5,
              items.filter({ availableIDs.contains($0.id) }).allSatisfy({ $0.isAvailable && $0.unavailableReason == nil }),
              controls.allSatisfy({ !$0.isAvailable && $0.unavailableReason == reason }) else {
            fail("busy search availability or reason differs from the controls (\(stage))")
        }
    }
    searchLocalization.language = .en
    fixtureTarget = TrainerTargetObservation(isRunning: true,
        launchGeneration: fixtureTarget.launchGeneration + 1,
        processIdentifier: (fixtureTarget.processIdentifier ?? 1000) + 1)
    fixtureMonitor.refresh()
    do { try FileManager.default.removeItem(at: gate) } catch { fail("could not release diagnostics reply") }
    guard waitUntil(2.0, { !model.busy
        && context.feedback.notice?.text.key == "host.diagnostics.targetChanged" }) else {
        fail("rejected diagnostics export did not report failure (\(stage))")
    }
    if savedStaleReport || !model.diagnostics.isEmpty { fail("rejected diagnostics export reused an earlier report (\(stage))") }
}
rejectStaleDiagnosticsExport("before any report")
model.runDiagnostics()
guard waitUntil(2.0, { !model.busy && model.diagnostics.map(\.id) == ["backend_session", "profile_store"] }) else {
    fail("reference fixture diagnostics refresh failed")
}
model.exportDiagnostics { data, filename, done in
    exportedBundleData = data
    exportedFilename = filename
    done(.saved)
}
guard waitUntil(2.0, { !model.busy && exportedBundleData != nil }),
      let exportedFilename,
      exportedFilename.hasSuffix("-Diagnostics.json"),
      let bundleData = exportedBundleData,
      let bundleJSON = try? JSONSerialization.jsonObject(with: bundleData) as? [String: Any],
      bundleJSON["gameID"] as? String == "reference_fixture",
      let bundleChecks = bundleJSON["checks"] as? [[String: Any]],
      bundleChecks.count == 2
else {
    fail("reference fixture diagnostics export failed")
}
rejectStaleDiagnosticsExport("after an accepted report")

model.setEnabled(false)
guard waitUntil(2.0, { !model.enabled && !model.busy }) else {
    fail("explicit fixture disable did not round-trip through session")
}

context.performConnectionAction()
guard waitUntil(2.0, { !model.connected && !model.busy }) else {
    fail("disconnect did not round-trip through session")
}

model.refreshFromHost()
guard waitUntil(2.0, { !model.connected && !model.enabled && !model.busy }) else {
    fail("status refresh did not preserve backend truth")
}

// Both the offline toggle and read-only diagnostics remain available
// while the backend is idle and the fixture target is disconnected.
let disconnectedSearchPassed = MainActor.assumeIsolated { () -> Bool in
    guard let catalog = ReferenceFixtureGameModule.workbenchSearch(model: model) else { return false }
    let results = catalog.search("", searchLocalization)
    guard let profilesItem = results.first(where: { $0.id == "referenceFixture.search.profiles" }),
          let toggleItem = results.first(where: { $0.id == "referenceFixture.search.sampleFeature" }),
          let diagItem = results.first(where: { $0.id == "referenceFixture.search.diagnostics" }),
          let diagnostics = context.resolvedManagementCatalog(localization: searchLocalization)?.diagnostics else {
        return false
    }
    guard profilesItem.isAvailable, profilesItem.unavailableReason == nil,
          toggleItem.isAvailable, toggleItem.unavailableReason == nil,
          diagnostics.isEnabled, diagItem.isAvailable, diagItem.unavailableReason == nil,
          diagItem.title == diagnostics.title else {
        return false
    }
    let offlinePercents = results.filter { ["referenceFixture.search.sampleScale", "referenceFixture.search.sampleChance"].contains($0.id) }
    guard offlinePercents.count == 2, offlinePercents.allSatisfy({ $0.isAvailable && $0.unavailableReason == nil }) else { return false }
    let edits = results.filter { ["referenceFixture.search.gold", "referenceFixture.search.goldPreset"].contains($0.id) }
    guard edits.count == 2, let reason = model.goldUnavailableReason,
          edits.allSatisfy({ !$0.isAvailable && $0.unavailableReason == searchLocalization.string(reason) })
    else { return false }
    edits.forEach { $0.onNavigate() }
    profilesItem.onNavigate()
    toggleItem.onNavigate()
    guard !model.busy, !model.enabled else { return false }
    diagItem.onNavigate()
    return !model.diagnosticsPresented && !model.busy
}
guard disconnectedSearchPassed, waitUntil(2.0, { !model.busy && !model.connected }) else {
    fail("workbench search disagreed with offline controls or opened a sheet")
}

model.setEnabled(true)
guard waitUntil(2.0, { model.enabled && !model.connected && !model.busy }) else {
    fail("offline fixture enable did not round-trip through session")
}
let detachedPresentationPassed = MainActor.assumeIsolated {
    let theme = TrainerTheme.standard
    let state = model.featurePresentation(ReferenceFixtureCheats.sampleFeature)
        .trainerControlState(using: theme, localization: searchLocalization)
    return state.isOn && state.isInteractive && state.indicatorColor == theme.warning
        && state.helpText == searchLocalization.string("host.feature.phase.detached")
}
if !detachedPresentationPassed {
    fail("offline fixture toggle did not use the shared detached presentation")
}

// Lose the receipt after the adapter changes Gold. Refresh must read the
// current value, not reconnect, replay settings or restore trust in this PID.
context.performConnectionAction()
guard waitUntil(2, { model.connected && !model.busy && model.gold != nil }),
      model.goldUnavailableReason == nil, model.diagnostics.isEmpty
else { fail("missing connected baseline for the unknown-outcome journey") }
let trace = URL(fileURLWithPath: temporaryHome).appendingPathComponent("unknown-gold-commands")
try Data().write(to: trace)
let changedGold = model.gold == 737 ? 738 : 737
model.setGold(changedGold, generation: model.editGeneration)
guard waitUntil(2, { !model.busy && model.backendStatus.requiresTargetRestart }),
      model.gold != changedGold, model.backendStatus.errorCode == "outcome_unknown"
else { fail("missing unconfirmed Gold write") }
let refreshCard = context.connectionStatusCard(onLaunch: nil)
guard refreshCard.refreshEnabled, model.unavailableReason(.status) == nil
else { fail("a read-only refresh was refused after an unknown outcome") }
refreshCard.onRefresh()
guard waitUntil(2, { !model.busy && model.gold == changedGold }),
      model.connected, model.enabled, model.backendStatus.requiresTargetRestart,
      model.backendStatus.errorCode == "outcome_unknown",
      model.goldUnavailableReason?.key == "host.backend.admission.targetRestartRequired"
else { fail("refresh did not update Gold while preserving the trust gate") }
func requireGoldRefused() {
    var writeAccepted: Bool?
    model.send(.setGold(740), operation: "referenceFixture.metric.gold", completion: { writeAccepted = $0 })
    guard writeAccepted == false, !model.busy else { fail("the session admitted a second Gold write") }
}
guard model.percentUnavailableReason(.scale)?.key == "host.backend.admission.targetRestartRequired" else {
    fail("unknown mutation did not block percentage edits")
}
model.editPercent(.scale, encoded: 2, generation: model.editGeneration)
model.setGold(739, generation: model.editGeneration)
requireGoldRefused()
model.runDiagnostics()
guard waitUntil(2, { !model.busy && model.diagnostics.map(\.id) == ["backend_session", "profile_store"] }),
      model.backendStatus.requiresTargetRestart, model.backendStatus.errorCode == "outcome_unknown",
      model.gold == changedGold, model.goldUnavailableReason != nil
else { fail("diagnostics failed or cleared the unknown outcome") }
guard decodedManagement.contains("diagnostics:true") && decodedManagement.contains("diagnostics:false") else {
    fail("Diagnostics replies did not use typed decoding for current and stale receipts")
}

// A new worker can answer reads but cannot vouch for the affected process.
let previousWorker = session.lifecycleID
context.restartBackend()
guard waitUntil(handshakeBudget, { session.lifecycleID != previousWorker && model.backendAvailable && !model.busy }),
      model.backendStatus.requiresTargetRestart, model.backendStatus.errorCode == "outcome_unknown"
else { fail("worker replacement did not preserve the unknown Gold outcome") }
var replacementRead = false
model.testConnectionDidSet = { replacementRead = !$0 }
context.connectionStatusCard(onLaunch: nil).onRefresh()
guard waitUntil(handshakeBudget, { replacementRead && !model.busy && model.backendAvailable }),
      !model.connected, model.gold == nil, model.backendStatus.requiresTargetRestart,
      model.backendStatus.errorCode == "outcome_unknown"
else { fail("replacement worker failed to refresh without reconnecting or clearing the trust gate") }
model.testConnectionDidSet = nil
requireGoldRefused()
let recorded = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n")
guard recorded == ["set_gold", "status", "diagnostics", "status"]
else { fail("unexpected commands after an unknown outcome: \(recorded)") }

var canTerminate: Bool? = nil
context.beginTermination()
context.prepareForTermination { canTerminate = true }
guard waitUntil(2.0, { canTerminate == true && !session.isStarted }) else {
    fail("Context did not stop the session after the optional termination hook")
}
// A request refused before it is sent leaves nothing queued.
model.setEnabled(!model.enabled)
if model.featureEnabled != model.enabled { fail("a refused desired edit stayed queued") }

print("reference_fixture_session_integration_ok")
"""

assert not (ROOT / "Backend/games/reference_fixture").exists()
assert not (ROOT / "Modules/reference_fixture").exists()

with tempfile.TemporaryDirectory(prefix="mgt-reference-fixture-session-") as td:
    temp = Path(td)
    project = temp / "project"
    module = create_swift_project(project)
    # Measure the two actual sibling slots without adding probes to the template.
    badge_path = project / "Sources/Core/UI/Primitives/TrainerBadge.swift"
    badge = badge_path.read_text()
    anchor = "    package var body: some View {\n        if siblingShortcuts"
    assert badge.count(anchor) == 1
    badge_path.write_text(badge.replace(anchor, '''    package var body: some View {
        measuredSlot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            FixtureBadgeProbe.widths[text ?? ""] = width
        }
    }

    @ViewBuilder private var measuredSlot: some View {
        if siblingShortcuts''') + '''
@MainActor enum FixtureBadgeProbe { static var widths: [String: CGFloat] = [:] }
''')
    adapter_path = module / "worker/ReferenceWorker.swift"
    adapter = adapter_path.read_text()
    signature = "    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {"
    assert adapter.count(signature) == 1
    probes = (ROOT / "tests/fixtures/reference_fixture/HostProbe.swift").read_text()
    adapter_path.write_text(adapter.replace(signature, probes + "\n" + signature.replace("func response", "private func fixtureResponse")))
    variant_path = module / "module.json"
    variant = json.loads(variant_path.read_text())
    variant["targetApplication"] = {"processName": "ReferenceTarget",
        "executablePathSuffix": "Expected/ReferenceTarget"}
    variant_path.write_text(json.dumps(variant))
    resources = temp / "Reference.app/Contents/Resources"
    assert not stage_project(project, resources).exists()
    packaged_manifest = resources / "Modules" / MODULE_ID / "module.json"
    worker = temp / "SwiftWorker"
    # This worker uses the patched Host probe, not the shipped adapter.
    # Keep the shipping-style optimized build in the separate Worker gate.
    build_reference_worker(project, worker)

    # Catch even a transient stale write before a refresh restores the state.
    # Observation invalidates before the write and can coalesce multiple writes.
    model_path = swift_source(module, "class ReferenceFixtureModel:")
    model_source = model_path.read_text()
    connected = "    private(set) var connected = false"
    assert model_source.count(connected) == 1
    typed = "        if reply.isForCurrentTarget { applyBackendObservation(payload) }"
    assert model_source.count(typed) == 1
    model_source = model_source.replace(typed, (
        "        testDecodedManagementDidApply?(reply.command, reply.isForCurrentTarget)\n" + typed))
    model_path.write_text(model_source.replace(connected, '''    @ObservationIgnored var testDecodedManagementDidApply: ((String, Bool) -> Void)?
    @ObservationIgnored var testConnectionDidSet: ((Bool) -> Void)?
    private(set) var connected = false {
        didSet { testConnectionDidSet?(connected) }
    }'''))
    for language in ("zh-CN", "en"):
        shutil.copytree(
            ROOT / f"Resources/Localization/{language}.lproj",
            project / f"{language}.lproj",
        )

    main_swift = project / "main.swift"
    contract = catalog_rows_contract([
        ["sampleFeature", "toggle", "set_enabled", "value", "toggleFeature"],
        ["gold", "value", "set_gold", "value", ""],
        ["sampleScale", "value", "set_sample_scale", "value", ""],
        ["sampleChance", "value", "set_sample_chance", "value", ""],
    ], "ReferenceFixture", "referenceFixture", ["disableAll"])
    main_swift.write_text(harness + contract + main_actor_entrypoint(journey), encoding="utf-8")
    binary = project / "reference_fixture_session_test"

    build_offline_fixture(
        "reference_fixture_session_integration",
        games=("reference_fixture",),
        checkout=project,
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main_swift],
        output=binary,
        swiftc=SWIFTC,
        cwd=project,
    )

    home = temp / "home"
    home.mkdir()
    (home / "mgt-exiting-backend.py").write_text(r'''
import json, pathlib, sys
record = pathlib.Path(__file__ + ".command")
if not record.exists():
    record.write_text(json.loads(sys.stdin.readline())["command"])
sys.exit(3)
''', encoding="utf-8")
    env = os.environ.copy()
    env["HOME"] = str(home)
    env["PYTHONDONTWRITEBYTECODE"] = "1"

    native_source = temp / "target.c"
    native_source.write_text("#include <unistd.h>\nint main(void) { for (;;) sleep(1); }\n")
    target = temp / "Expected/ReferenceTarget"
    unrelated = temp / "Unrelated/ReferenceTarget"
    for executable in (target, unrelated):
        executable.parent.mkdir()
        subprocess.run(["clang", str(native_source), "-o", str(executable)], check=True)
    with subprocess.Popen([str(target)]) as target_process, subprocess.Popen([str(unrelated)]) as unrelated_process:
        try:
            proc = launch_fixture(
                [str(binary), str(packaged_manifest), FixtureWorker(str(worker)), str(target_process.pid), "session", FixtureWorker(PYTHON)],
                cwd=project, env=env, text=True, capture_output=True,
                journey="native.reference_fixture_session_integration", budgets=JOURNEY_BUDGETS,
                native_completion=NATIVE_NUMERIC_COVERAGE[1],
            )
            target_process.terminate()
            target_process.wait(timeout=5)
            launch_fixture([str(binary), str(packaged_manifest), FixtureWorker(str(worker)), "absent", "identity-only", FixtureWorker(PYTHON)],
                           cwd=project, env=env, check=True, journey="reference_fixture.suffix_identity", budgets=JOURNEY_BUDGETS)
        finally:
            for process in (target_process, unrelated_process):
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    assert "reference_fixture_session_integration_ok" in proc.stdout

    log_path = home / "Library/Application Support/MacGamingTrainer/reference_fixture/trainer.log"
    assert not log_path.exists(), (
        "generic Backend process must not own a persistent trainer.log; "
        "the Host module owns persistence and retention"
    )

assert not (ROOT / "Backend/games/reference_fixture").exists()
assert not (ROOT / "Modules/reference_fixture").exists()

print("reference_fixture_session_integration_test_ok")
