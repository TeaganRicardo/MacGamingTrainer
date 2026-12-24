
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

// The copyable template must demonstrate real, independently observable
// section owners rather than merely gathering all state in its coordinator.
do {
    @MainActor final class Invalidation { var occurred = false }
    func track<Value>(_ read: () -> Value) -> Invalidation {
        let probe = Invalidation()
        _ = withObservationTracking(read) {
            MainActor.assumeIsolated { probe.occurred = true }
        }
        return probe
    }
    let values = ReferenceFixtureValues()
    let feature = ReferenceFixtureFeatureState()
    let management = ReferenceFixtureManagementState()
    let numeric = track { values.gold }
    let desired = track { feature.visible }
    let profiles = track { management.profiles }
    feature.observe(true)
    guard desired.occurred, !numeric.occurred, !profiles.occurred else {
        fail("Reference desired intent invalidated independent owners")
    }
    values.applyObservation(["gold": 12], connected: true)
    guard numeric.occurred, !profiles.occurred, values.gold == 12 else {
        fail("Reference observation did not reach only its numeric owner")
    }
    management.setProfiles([.init(id: "one", name: "One", updatedAt: "")])
    let generation = values.editGeneration
    values.retireObservation()
    guard profiles.occurred, values.editGeneration != generation, values.gold == nil,
          management.profiles.map(\.id) == ["one"], feature.visible else {
        fail("Reference retired observation erased durable/management state")
    }
    print("reference_section_ownership_ok")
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
model.applyBackendPayload(["enabled": false, "active": false])
if toggleState().isOn || model.featureEnabled {
    fail("a settled request stayed queued over the observed value")
}
model.applyBackendPayload(["enabled": true, "active": model.connected])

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
          localization.string("host.section.values") == "Values",
          localization.string("host.section.common") == "Common Controls",
          localization.string("host.section.management") == "Game Management" else {
        return false
    }
    guard model.connectionMode == .attachable, model.primaryConnectionAction == nil else {
        return false
    }
    model.searchQuery = " "
    guard let searchCatalog = context.resolvedWorkbenchSearch(localization: localization) else {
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
        "referenceFixture.search.manage.refreshStatus",
        "referenceFixture.search.saveEditor",
        "referenceFixture.search.manage.saveManagement",
        "referenceFixture.search.manage.disableAll",
        "referenceFixture.search.manage.profiles",
        "referenceFixture.search.manage.shortcuts",
        "referenceFixture.search.manage.log",
        "referenceFixture.search.diagnostics",
        "referenceFixture.search.manage.logHistory",
        "referenceFixture.search.manage.clearLogs",
    ],
          items.map(\.sectionID) == Array(repeating: sections[0].id, count: 4)
            + Array(repeating: sections[1].id, count: 2) + Array(repeating: sections[2].id, count: 10),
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
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
        let actions = context.managementGroups(localization: localization).flatMap(\.actions)
        let projected = searchCatalog.search("", localization).filter { $0.sectionID == sections[2].id }
        guard actions.count == projected.count else { return false }
        for (result, action) in zip(projected, actions) {
            guard result.title == action.title, result.icon == action.icon, result.isAvailable == action.isEnabled,
                  result.canNavigate, action.isEnabled || result.unavailableReason?.isEmpty == false, result.unavailableReason == (action.isEnabled ? nil : action.searchUnavailableReason.map { localization.string($0) }),
                  let key = action.searchTitleKey,
                  searchCatalog.search(localization.string(key, language: alternate), localization).contains(where: { $0.id == result.id }) else {
                return false
            }
        }
    }
    localization.language = .en
    for result in items where result.sectionID == sections[2].id {
        searchCatalog.query.wrappedValue = result.title
        searchCatalog.reveal(result, navigate: { precondition($0 == sections[2].id) })
        guard searchCatalog.query.wrappedValue.isEmpty else { return false }
    }
    guard !model.busy && !model.profilesPresented && !model.diagnosticsPresented && !model.shortcutSettingsPresented else { return false }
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

// An observation can disappear without a target-generation barrier. Reference's
// current Worker doesn't emit that sparse invalidation, so exercise the shared
// Core modifier in a mounted synthetic metric whose generation does not change.
final class LostObservationDraftProbe: ObservableObject {
    @Published var readings: [String: String] = ["gold": "12", "other": "5"]
    @Published var drafts = TrainerObservedDrafts<String>()
    @Published var focused: String?
    var writes = 0
}

struct LostObservationDraftView: View {
    @ObservedObject var probe: LostObservationDraftProbe
    let optIn: Bool

    private var metric: some View {
        TrainerCounterMetricCard(title: "Lost Observation Gold", icon: .spark, tint: .blue,
            text: $probe.drafts.binding("gold"), focus: $probe.focused, focusValue: "gold", detail: nil,
            onCommit: { input in
                let observed = probe.readings["gold"] ?? ""
                if !observed.isEmpty && input.changed { probe.writes += 1 }
                return observed
            }, editable: !(probe.readings["gold"] ?? "").isEmpty,
            observed: !(probe.readings["gold"] ?? "").isEmpty)
    }

    var body: some View {
        if optIn {
            metric.trainerObservedDrafts($probe.drafts, observed: probe.readings, releasingLostFocus: $probe.focused)
        } else {
            metric.trainerObservedDrafts($probe.drafts, observed: probe.readings, focused: probe.focused)
        }
    }
}

do {
    let probe = LostObservationDraftProbe()
    let localization = TrainerLocalizationStore(defaults: localizationDefaults)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
                         styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: LostObservationDraftView(probe: probe, optIn: true)
        .environmentObject(localization).trainerTheme(.standard))
    window.contentView = host
    defer { window.close() }
    func ready(_ predicate: @escaping () -> Bool) -> Bool {
        waitUntil(3) { host.layoutSubtreeIfNeeded(); return predicate() }
    }
    func findGold(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.identifier?.rawValue == "Lost Observation Gold" { return field }
        return view.subviews.lazy.compactMap(findGold).first
    }
    guard ready({ probe.drafts["gold"] == "12" && probe.drafts["other"] == "5" }) else { fail("draft-loss fixture did not observe initial readings") }
    probe.focused = "gold"
    probe.drafts["gold"] = "99"
    probe.readings = ["gold": "13", "other": "6"]
    guard ready({ probe.drafts["other"] == "6" }), probe.focused == "gold", probe.drafts["gold"] == "99"
    else { fail("valid same-owner refresh did not preserve focused draft") }
    probe.readings = ["gold": "", "other": "7"]
    guard ready({ probe.focused == nil && probe.drafts["gold"] == "" && probe.drafts["other"] == "7" }), probe.writes == 0
    else { fail("empty observation preserved stale focused draft or dispatched a write") }
    probe.readings = ["gold": "42", "other": "8"]
    guard ready({ probe.drafts["gold"] == "42" && probe.drafts["other"] == "8" }), probe.focused == nil
    else { fail("returning observation inherited lost draft") }
    probe.focused = "gold"
    probe.drafts["gold"] = "88"
    probe.readings = ["other": "9"]
    guard ready({ probe.focused == nil && probe.drafts.values["gold"] == nil && probe.drafts["other"] == "9" }), probe.writes == 0
    else { fail("missing observation preserved stale focused draft or dispatched a write") }
    probe.readings = ["gold": "43", "other": "10"]
    guard ready({ probe.drafts["gold"] == "43" && findGold(host)?.stringValue == "43" }), let input = findGold(host)
    else { fail("restored observation did not appear in native field") }
    input.selectText(nil)
    guard let editor = input.currentEditor() as? NSTextView else { fail("draft-loss native editor did not focus") }
    editor.insertText("77", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    guard probe.focused == "gold" else { fail("draft-loss native focus did not reach binding") }
    probe.readings = ["gold": "", "other": "11"]
    guard ready({ input.currentEditor() == nil && probe.focused == nil && probe.drafts["gold"] == "" }), probe.writes == 0
    else { fail("lost observation left native editor/draft or dispatched a write") }
    probe.readings["gold"] = "44"
    guard ready({ findGold(host)?.stringValue == "44" && probe.drafts["gold"] == "44" }), probe.focused == nil, probe.writes == 0
    else { fail("fresh observation restored retired text or wrote") }

    // A native editor may suspend focus during disclosure or retire before
    // SwiftUI delivers the complete snapshot. An unchanged reading preserves
    // that suspended draft; the key disappearing retires it even without focus.
    probe.drafts["gold"] = "77"
    probe.readings["other"] = "12"
    guard ready({ probe.drafts["other"] == "12" }), probe.focused == nil, probe.drafts["gold"] == "77"
    else { fail("unrelated observation erased suspended draft") }
    probe.readings = ["other": "13"]
    guard ready({ probe.drafts["other"] == "13" }), probe.focused == nil, probe.drafts.values["gold"] == nil
    else { fail("absent unfocused key retained retired draft") }
    probe.readings["gold"] = "45"
    guard ready({ probe.drafts["gold"] == "45" && findGold(host)?.stringValue == "45" }), probe.writes == 0
    else { fail("returning retired key inherited old draft or wrote") }

    // The existing overload remains non-opted-in: a caller passing a partial
    // snapshot can preserve the currently focused draft across absent readings.
    let legacy = LostObservationDraftProbe()
    host.rootView = LostObservationDraftView(probe: legacy, optIn: false)
        .environmentObject(localization).trainerTheme(.standard)
    guard ready({ legacy.drafts["gold"] == "12" }) else { fail("legacy draft fixture did not populate") }
    legacy.focused = "gold"
    legacy.drafts["gold"] = "55"
    legacy.readings = ["other": "20"]
    guard ready({ legacy.drafts["other"] == "20" }), legacy.focused == "gold", legacy.drafts["gold"] == "55", legacy.writes == 0
    else { fail("existing non-opted-in focused draft semantics changed") }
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
    func field(_ identifier: String) -> NSTextField? {
        controls().compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == identifier }
    }
    func picker() -> NSPopUpButton? {
        controls().compactMap { $0 as? NSPopUpButton }.first { $0.identifier?.rawValue == "referenceFixture.goldPreset" }
    }
    func option(_ id: String) -> NSMenuItem? {
        picker()?.itemArray.first { ($0.representedObject as? String) == id }
    }
    guard let catalog = context.resolvedWorkbenchSearch(localization: localization) else { fail("missing search") }
    for (language, caption, preset) in [(TrainerPresentationLanguage.zhCN, "金币", "设置金币"), (.en, "Gold", "Set Gold")] {
        localization.language = language
        guard waitUntil(3, { field(caption)?.stringValue == "0" && picker()?.menu?.title == preset }) else {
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
        let scaleLabel = ReferenceFixtureCommand.SampleScale.id
        let chanceLabel = ReferenceFixtureCommand.SampleChance.id
        let visibleTitles = Set(catalog.search("", localization).map(\.title))
        guard visibleTitles.contains(scale), visibleTitles.contains(chance),
              waitUntil(3, { field(scaleLabel) != nil && field(chanceLabel) != nil })
        else { fail("percent fields missing in \(language)") }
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
    for invalid in ["１００００", "1.0", "1e2", "inf"] {
        edit(invalid)
        guard !model.busy, model.gold == 0, field("Gold")?.stringValue == "0",
              field("Gold")?.toolTip == localization.string("host.count.range", arguments: ["0", "9999"])
        else { fail("invalid Gold was dispatched or not explained: \(invalid)") }
    }
    edit(" １００ ")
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
    let scaleLabel = ReferenceFixtureCommand.SampleScale.id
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
model.applyBackendPayload(["shortcuts": ["_layoutVersion": 99, "toggleFeature": customChord.payload]])
guard model.profileShortcutWarning == TrainerTextToken(key: "host.hotkeys.profileLayoutUnsupported", arguments: ["99"]),
      model.shortcutText(.toggleFeature) == defaultChord else { fail("Reference accepted a newer shortcut layout or did not use the Host warning") }
model.applyBackendPayload(["shortcuts": ["_layoutVersion": "invalid", "toggleFeature": customChord.payload]])
guard model.profileShortcutWarning?.key == "host.hotkeys.profileLayoutInvalid",
      model.shortcutText(.toggleFeature) == defaultChord else { fail("Reference accepted invalid shortcut layout") }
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
    guard let catalog = context.resolvedWorkbenchSearch(localization: searchLocalization),
          context.resolvedManagementCatalog(localization: searchLocalization)?.diagnostics?.isEnabled == false else {
        fail("busy diagnostics control could not be resolved (\(stage))")
    }
    for (language, reason) in [
        (TrainerPresentationLanguage.en, "Wait for the backend to finish the current operation."),
        (.zhCN, "请等待后端完成当前操作。"),
    ] {
        searchLocalization.language = language
        let allItems = catalog.search("", searchLocalization)
        let actions = context.managementGroups(localization: searchLocalization).flatMap(\.actions)
        let management = allItems.filter { $0.sectionID == ReferenceFixtureWorkbenchSection.management.id }
        guard management.count == 10, actions.count == management.count,
              zip(management, actions).allSatisfy({ row, action in
                  row.isAvailable == action.isEnabled && row.canNavigate
                      && (action.isEnabled || row.unavailableReason?.isEmpty == false)
                      && row.unavailableReason == (action.isEnabled ? nil : action.searchUnavailableReason.map { searchLocalization.string($0) })
              }) else { fail("busy projected management differs from controls") }
        let items = allItems.filter { !$0.id.hasPrefix("referenceFixture.search.manage.") }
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
    guard let catalog = context.resolvedWorkbenchSearch(localization: searchLocalization) else { return false }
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
    // Disabled destinations stay navigable and bilingual without changing the
    // displayed locale or issuing a game operation.
    let originalLanguage = searchLocalization.language
    for language in TrainerPresentationLanguage.allCases {
        searchLocalization.language = language
        let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
        let key = ReferenceFixtureCheats.gold.label.rawKey
        let query = searchLocalization.string(key, language: alternate) + " " + searchLocalization.string("host.section.values")
        guard let gold = catalog.search(query, searchLocalization).first(where: { $0.id == "referenceFixture.search.gold" }),
              gold.title == searchLocalization.string(key), !gold.isAvailable, gold.canNavigate,
              gold.unavailableReason == model.goldUnavailableReason.map({ searchLocalization.string($0) }),
              catalog.search("", searchLocalization).allSatisfy(\.canNavigate) else { return false }
    }
    searchLocalization.language = originalLanguage
    let edits = results.filter { ["referenceFixture.search.gold", "referenceFixture.search.goldPreset"].contains($0.id) }
    guard edits.count == 2, let reason = model.goldUnavailableReason,
          edits.allSatisfy({ !$0.isAvailable && $0.canNavigate && $0.unavailableReason == searchLocalization.string(reason) })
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
