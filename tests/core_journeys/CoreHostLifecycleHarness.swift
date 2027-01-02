
import AppKit
import Combine
import Darwin
import Foundation
import Observation
import SwiftUI
import Synchronization

func fail(_ message: String, file: StaticString = #fileID, line: UInt = #line) -> Never {
    fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
    exit(1)
}

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { fail(message, file: file, line: line) }
}

func pump(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func waitUntil(_ timeout: TimeInterval = 3.0, message: String, _ condition: () -> Bool) {
    recordPhase("wait: \(message)")
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        pump(0.01)
    }
    if !condition() { fail("Timed out waiting for: \(message)") }
}

func waitWindow(_ host: NSView, _ timeout: TimeInterval = 3.0, message: String, _ condition: () -> Bool) {
    recordPhase("waitWindow: \(message)")
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        host.layoutSubtreeIfNeeded()
        if condition() { return }
        pump(0.02)
    }
    host.layoutSubtreeIfNeeded()
    if !condition() { fail("Timed out waiting for UI: \(message)") }
}

func hasAXText(_ text: String, in root: Any) -> Bool {
    nativeAccessibilityControls(root).contains {
        ($0.role == "AXStaticText" && $0.text == text) || $0.label == text || $0.valueText == text
    }
}

@MainActor
private func verifyDiagnosticControls() {
    final class Report: ObservableObject {
        @Published var checks: [TrainerDiagnosticEntry] = []
        @Published var busy = false
        @Published var canRefresh = true
        @Published var canExport = false
        @Published var error = ""
        @Published var visible = true
        var events: [String] = []
    }
    struct Panel: View {
        @ObservedObject var report: Report
        @EnvironmentObject var localization: TrainerLocalizationStore
        var body: some View {
            if report.visible {
                TrainerDiagnosticsView(
                    labels: .init(localization: localization, explanation: "Fixture explanation"),
                    checks: report.checks, busy: report.busy,
                    canRefresh: report.canRefresh, canExport: report.canExport, error: report.error,
                    actions: .init(refresh: { report.events.append("refresh") },
                                   export: { report.events.append("export") },
                                   dismiss: { report.events.append("dismiss") })
                )
            }
        }
    }
    let report = Report()
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(report: report).environmentObject(strings))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 730, height: 520),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    let rerun = "host.diagnostics.rerun", export = "host.diagnostics.export", done = "host.done"
    func button(_ key: String) -> NativeAccessibilityControl? {
        namedNativeControl(host, role: "AXButton", name: strings.localized(key))
    }
    func ready(_ refresh: Bool, _ share: Bool, _ close: Bool) -> Bool {
        button(rerun)?.enabled == refresh && button(export)?.enabled == share && button(done)?.enabled == close
    }
    waitWindow(host, message: "empty diagnostics can be run") {
        ready(true, false, true) && hasAXText("0/0", in: host)
            && hasAXText(strings.localized("host.diagnostics.empty"), in: host)
    }
    check(button(rerun)?.press() == true, "missing Diagnostics refresh")
    report.busy = true
    report.canExport = true
    waitWindow(host, message: "busy diagnostics disable all actions") {
        ready(false, false, false) && !hasAXText(strings.localized("host.diagnostics.empty"), in: host)
    }
    _ = button(export)?.press()
    _ = button(rerun)?.press()
    _ = button(done)?.press()
    check(report.events == ["refresh"], "disabled Diagnostics actions fired")
    func entry(_ id: String, _ status: TrainerDiagnosticStatus, _ detail: String) -> TrainerDiagnosticEntry {
        .init(id: id, name: "Check " + id, detail: detail, status: status, replacesNativeDetailOnChange: true)
    }
    report.checks = [entry("A", .passed, "First result"), entry("B", .warning, "Check settings"),
                     entry("C", .failed, "Unavailable"), entry("D", .unknown, "No sample")]
    report.busy = false
    report.canRefresh = false
    report.error = "Fixture warning"
    waitWindow(host, message: "diagnostics distinguish passed checks and expose the result") {
        ready(false, true, true) && hasAXText("1/4", in: host) && hasAXText("First result", in: host)
            && hasAXText("Fixture warning", in: host)
    }
    check(button(export)?.press() == true, "missing Diagnostics export")
    strings.language = .zhCN
    report.checks = [entry("A", .passed, "Second result"), entry("B", .passed, "Corrected")]
    report.error = ""
    report.canRefresh = true
    waitWindow(host, message: "localized actions and same-ID diagnostics refresh") {
        ready(true, true, true) && hasAXText("2/2", in: host) && hasAXText("Second result", in: host)
            && !hasAXText("First result", in: host) && !hasAXText("Fixture warning", in: host)
    }
    // Older Workers can omit IDs. Two checks with the same synthesized
    // identity must still show both outcomes after a refresh.
    report.checks = [entry("A", .passed, "Current success"), entry("A", .failed, "Current failure")]
    waitWindow(host, message: "diagnostics display both checks with one legacy identity") {
        hasAXText("1/2", in: host) && hasAXText("Current success", in: host)
            && hasAXText("Current failure", in: host) && !hasAXText("Corrected", in: host)
    }
    report.checks = []
    report.error = strings.localized("host.diagnostics.unreadable")
    waitWindow(host, message: "unreadable diagnostics do not advertise an empty result") {
        hasAXText(report.error, in: host) && !hasAXText(strings.localized("host.diagnostics.empty"), in: host)
            && !hasAXText("Current success", in: host) && !hasAXText("0/0", in: host)
    }
    report.error = ""
    waitWindow(host, message: "a valid empty report restores its count") {
        hasAXText("0/0", in: host) && hasAXText(strings.localized("host.diagnostics.empty"), in: host)
    }
    // Dismissal can leave native controls alive until the sheet closes.
    // Their callbacks must belong to the retired presentation only.
    let stale = [button(rerun), button(export), button(done)]
    check(button(done)?.press() == true, "missing Diagnostics Done")
    for control in stale { _ = control?.press() }
    waitWindow(host, message: "retired diagnostics controls") {
        button(rerun)?.enabled == false && button(export)?.enabled == false
    }
    check(report.events == ["refresh", "export", "dismiss"], "retired diagnostics dispatched another action")
    report.visible = false
    waitWindow(host, message: "diagnostics removed") { button(done) == nil }
    report.visible = true
    waitWindow(host, message: "diagnostics reopened") { ready(true, true, true) }
    for control in stale { _ = control?.press() }
    check(button(rerun)?.press() == true && report.events == ["refresh", "export", "dismiss", "refresh"],
          "old controls reached the reopened report or new actions did not work")
}

// These are shared Core ownership mechanisms; no fixture game or Worker is required.
@MainActor
private func verifyNavigationAndSaveReplyOwnership() {
    recordPhase("navigation-save-reply-ownership")
    let navigation = TrainerSectionNavigation()
    navigation.navigate(to: "first")
    let superseded = navigation.request!
    navigation.navigate(to: "second")
    precondition(!navigation.consume(superseded), "obsolete navigation was applied")
    precondition(navigation.consume(navigation.request!) && navigation.selection == "second")
    navigation.navigate(to: "second")
    precondition(navigation.request != nil, "repeated section selection cannot return to its destination")
    navigation.setVisible(false)
    navigation.navigate(to: "hidden")
    precondition(navigation.request == nil && navigation.selection == "second")
    navigation.setVisible(true)
    precondition(navigation.request == nil, "returning page replayed an old navigation request")
    navigation.navigate(to: "cancelled-wait")
    let cancelledWait = navigation.request!
    navigation.navigate(to: "current-wait")
    let currentWait = navigation.request!
    navigation.cancelRequest(cancelledWait)
    precondition(navigation.request == currentWait, "obsolete cancellation retired a newer navigation")
    navigation.cancelRequest(currentWait)
    precondition(navigation.request == nil && navigation.selection == "second")
    var finishedScrolls: [String] = []
    navigation.navigate(to: "third")
    let third = navigation.request!
    precondition(navigation.consume(third, finishScroll: { finishedScrolls.append("third") }))
    navigation.navigate(to: "fourth")
    let fourth = navigation.request!
    precondition(navigation.consume(fourth, finishScroll: { finishedScrolls.append("fourth") }))
    navigation.didFinishScroll(third)
    navigation.setVisible(false)
    navigation.setVisible(false)
    precondition(finishedScrolls == ["fourth"], "hiding a page finished an obsolete jump or finished twice")
    navigation.setVisible(true)
    navigation.navigate(to: "fifth")
    let fifth = navigation.request!
    precondition(navigation.consume(fifth, finishScroll: { finishedScrolls.append("fifth") }))
    navigation.didFinishScroll(fifth)
    navigation.setVisible(false)
    precondition(finishedScrolls == ["fourth"], "a completed jump replaced a later manual scroll position")

    // Out-of-order fixture replies must not adopt retired source/target
    // baselines, replace focused drafts, or replay an old Apply into a new window.
    func verifySaveEditorReplies(_ game: String) {
        let owner = TrainerSaveEditorReplyCoordinator()
        let inventory = owner.capture(.inventory, bindsDocument: false)
        let firstRead = owner.beginNewDocumentRead()
        let secondRead = owner.beginNewDocumentRead()
        precondition(!owner.accepts(inventory) && !owner.accepts(firstRead) && owner.accepts(secondRead),
                     "\(game): rapid source reads accepted an obsolete result")

        owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:1")
        precondition(owner.owns(workspaceID: "workspace:A", baselineGeneration: "baseline:1"))
        let oldQuery = owner.capture(.query)
        let oldDetail = owner.capture(.detail)
        let oldReview = owner.capture(.review)
        let recentQuery = owner.capture(.query)
        var visible = "authoritative"
        var focusedDraft = "unfinished typed correction"
        func receive(_ ticket: TrainerSaveEditorReplyCoordinator.Ticket, _ value: String) {
            if owner.accepts(ticket) { visible = value }
        }
        receive(oldQuery, "stale search")
        receive(recentQuery, "latest search")
        precondition(visible == "latest search" && focusedDraft == "unfinished typed correction",
                     "\(game): overlapping search overwrote latest result or focused draft")
        owner.invalidate(.detail)
        precondition(!owner.accepts(oldDetail) && owner.accepts(oldReview),
                     "\(game): detail cancellation invalidated an unrelated request")

        owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:1")
        precondition(!owner.accepts(recentQuery) && !owner.accepts(oldReview),
                     "\(game): target switch adopted an old response")
        let capturedRow = ("workspace:A", "baseline:1")
        let pendingApply = owner.capture()
        let pendingQuery = owner.capture(.query)
        owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:2")
        precondition(!owner.accepts(pendingApply) && !owner.accepts(pendingQuery)
                     && !owner.owns(workspaceID: capturedRow.0, baselineGeneration: capturedRow.1),
                     "\(game): stale row/Apply crossed an installed document baseline")
        let committedQuery = owner.capture(.query)
        owner.invalidate(.query)
        receive(committedQuery, "cancelled query")
        precondition(visible == "latest search", "\(game): cancelled search repainted the editor")

        let readBeforeClose = owner.beginNewDocumentRead()
        owner.retire()
        precondition(!owner.accepts(readBeforeClose) && !owner.owns(
            workspaceID: "workspace:A", baselineGeneration: "baseline:2"),
                     "\(game): closing retained pending read authority")
        owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:2")
        receive(pendingApply, "replayed Apply")
        precondition(visible == "latest search" && focusedDraft == "unfinished typed correction",
                     "\(game): close/reopen accepted a reply from the retired tool window")
        focusedDraft = "new document draft"
        precondition(owner.accepts(owner.capture(.query)) && focusedDraft == "new document draft",
                     "\(game): new document cannot issue a fresh request")
    }
    verifySaveEditorReplies("Alpha Game")
    verifySaveEditorReplies("Beta Game")
}

final class FakeRunningApp: NSRunningApplication, @unchecked Sendable {
    private let _pid: pid_t
    private let _bundle: String?
    private let _url: URL?
    private let _name: String?
    private(set) var executableQueries = 0

    init(pid: pid_t, bundle: String?, url: URL?, name: String?) {
        self._pid = pid
        self._bundle = bundle
        self._url = url
        self._name = name
        super.init()
    }

    override var processIdentifier: pid_t { _pid }
    override var bundleIdentifier: String? { _bundle }
    override var executableURL: URL? { executableQueries += 1; return _url }
    override var localizedName: String? { _name }
}

/// Something a management action depends on, of which it shows only a part.
@MainActor @Observable
final class ManagementDependency {
    var keys = ["first"]
    var busy = 0
}

final class LifecycleStubModel: TrainerHostModel {
    var connected: Bool = false
    var connectionStatus: TrainerConnectionStatus = .disconnected
    var connectionDetailText = TrainerTextToken(key: "lifecycleFixture.detail")
    var hostActionsEnabled: Bool = true
    var launchActionFromHost: (@MainActor () -> Void)? = nil
    var primaryConnectionAction: TrainerHostPrimaryActionState? = nil
    var connectionMode: TrainerHostConnectionMode = .attachable

    var manualConnectCount = 0
    var manualDisconnectCount = 0
    var connectAutomaticallyCalls: [Bool] = []
    var refreshCount = 0
    var didBecomeActiveCount = 0
    var targetLifetimeObservations: [TrainerTargetObservation] = []
    var restartBackendCount = 0
    var staleReplyCount = 0
    var searchEnabled = false
    var searchQuery = ""
    var sidebarSelectCount = 0
    var revealedSearchIDs: [String] = []

    func notifyChanged() {
        objectWillChange.send()
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        switch reason {
        case .manual: manualConnectCount += 1
        case .automatic(let targetJustLaunched): connectAutomaticallyCalls.append(targetJustLaunched)
        }
    }
    func disconnectFromHost() { manualDisconnectCount += 1 }
    func refreshFromHost() { refreshCount += 1 }
    func hostDidBecomeActive() { didBecomeActiveCount += 1 }
    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        targetLifetimeObservations.append(observation)
    }
    func applyStaleBackendPayload(_ payload: [String: Any]) { staleReplyCount += 1 }
    func backendWillRestart() { restartBackendCount += 1 }
    func prepareForTermination(completion: @escaping () -> Void) { completion() }
}

final class DefaultBehaviorStubModel: TrainerHostModel {
    var connected: Bool = false
    var connectionStatus: TrainerConnectionStatus = .disconnected
    var connectionDetailText = TrainerTextToken(key: "")
    var hostActionsEnabled: Bool = true

    var refreshCount = 0
    var restartBackendCount = 0

    var automaticConnectCount = 0
    func connectFromHost(reason: TrainerHostConnectReason) {
        if case .automatic = reason { automaticConnectCount += 1 }
    }
    func disconnectFromHost() {}
    func refreshFromHost() { refreshCount += 1 }
    func backendWillRestart() { restartBackendCount += 1 }
    func prepareForTermination(completion: @escaping () -> Void) { completion() }
}

enum LifecycleModuleSpec {
    static let bundleID = "test.host.lifecycle.fixture"
    static let processName = "mgt_host_tgt"
    // The launcher places this probe and HostFixture in one unique temp
    // folder. Scope native discovery to that run, even in parallel checkouts.
    private static let run = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().lastPathComponent
    static let suffix = "\(run)/HostFixture/\(processName)"
    static let fakeAppURL = URL(fileURLWithPath: "/synthetic/\(suffix)")
}

enum LifecycleStubModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "lifecycle_stub",
        displayName: "Lifecycle Stub",
        targetProcessName: LifecycleModuleSpec.processName,
        targetBundleIdentifier: LifecycleModuleSpec.bundleID,
        targetExecutablePathSuffix: LifecycleModuleSpec.suffix,
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 1,
        supportsSaveManagement: false
    )
    static let recoversLostOutcomes = true
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> LifecycleStubModel { LifecycleStubModel() }
    static func makeContent(model: LifecycleStubModel) -> some View {
        Text("Lifecycle Content")
            .accessibilityIdentifier("lifecycleFixture.content")
    }
    static func workbenchSections(model: LifecycleStubModel) -> [TrainerWorkbenchSectionItem] {
        [
            TrainerWorkbenchSectionItem(
                id: "extra",
                titleKey: "lifecycleFixture.hello",
                icon: .spark,
                onSelect: { model.sidebarSelectCount += 1 }
            )
        ]
    }
    static func workbenchSearch(model: LifecycleStubModel) -> TrainerWorkbenchSearchCatalog? {
        guard model.searchEnabled else { return nil }
        return TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            placeholderKey: "lifecycleFixture.hello", emptyLabelKey: "lifecycleFixture.detail"
        ) { query, _ in
            guard query == "matching" else { return [] }
            return [("available", true, true), ("reveal-only", false, true), ("blocked", false, false)].map { id, available, navigable in
                TrainerWorkbenchSearchCatalog.Result(id: id, title: id, detail: "", icon: .spark,
                    sectionID: "extra", isAvailable: available, canNavigate: navigable,
                    onNavigate: { model.revealedSearchIDs.append(id) })
            }
        }
    }
    static var presentationKeyPrefix: String { "lifecycleFixture." }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
        switch (key, language) {
        case ("lifecycleFixture.hello", .en): return "Hello Fixture"
        case ("lifecycleFixture.hello", .zhCN): return "你好夹具"
        case ("lifecycleFixture.detail", .en): return "Fixture Detail"
        case ("lifecycleFixture.detail", .zhCN): return "夹具详情"
        default: return key
        }
    }
}

enum DefaultBehaviorStubModule: FixtureWorkbench {
    static let descriptor = LifecycleStubModule.descriptor
    static let presentation = LifecycleStubModule.presentation
    static func makeModel(services: TrainerModuleServices) -> DefaultBehaviorStubModel { DefaultBehaviorStubModel() }
    static func makeContent(model: DefaultBehaviorStubModel) -> some View { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

func waitForTargetExecutable(_ process: Process, at url: URL) {
    let expected = url.resolvingSymlinksInPath().standardizedFileURL.path
    waitUntil(message: "native target executable at \(expected)") {
        guard process.isRunning else {
            fail("target launcher exited before native exec (status \(process.terminationStatus))")
        }
        var buffer = [CChar](repeating: 0, count: 1024)
        guard proc_pidpath(process.processIdentifier, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let actual = URL(fileURLWithPath: String(cString: buffer))
            .resolvingSymlinksInPath().standardizedFileURL.path
        return actual == expected
    }
}

func spawnTargetProcess(at url: URL) throws -> Process {
    let process = Process()
    // Use the declared fixture worker launcher while preserving the target's
    // real executable URL for the identity and copied-App assertions below.
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[3])
    process.arguments = ["-c", "import os, sys; os.execv(sys.argv[1], sys.argv[1:])", url.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    // Process.run starts the registered launcher; discovery requires the
    // requested native image to have replaced it at this exact child PID.
    waitForTargetExecutable(process, at: url)
    return process
}

func terminateTarget(_ process: Process?) {
    guard let process else { return }
    if process.isRunning {
        process.terminate()
    }
    process.waitUntilExit()
    pump(0.05)
}

func postWorkspace(_ name: Notification.Name, pid: pid_t) {
    let fake = FakeRunningApp(
        pid: pid,
        bundle: LifecycleModuleSpec.bundleID,
        url: LifecycleModuleSpec.fakeAppURL,
        name: LifecycleModuleSpec.processName
    )
    NSWorkspace.shared.notificationCenter.post(
        name: name,
        object: NSWorkspace.shared,
        userInfo: [NSWorkspace.applicationUserInfoKey: fake]
    )
    pump(0.05)
}

final class TestHostApplication: NSApplication {
    var fakeActive = false
    override var isActive: Bool { fakeActive }
}

@MainActor
private func drainMainQueue() {
    var drained = false
    DispatchQueue.main.async { drained = true }
    while !drained {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
}

@MainActor
private func verifyProfileManager(_ localization: TrainerLocalizationStore) {
    // Partial-load warnings remain discoverable even when there is no row to hover.
    let warning = localization.localized("host.hotkeys.profileLayoutInvalid")
    var calls: [String] = []
    var sentRevisions: [String] = []
    var completedReads = 0
    var supported = true
    var exportReply: ((String?, Bool) -> Void)?
    /// What is stored, which the shown list can lag behind. Nothing when it cannot be read.
    var stored: [TrainerProfileEntry]? = []
    func row(id: String, name: String, updatedAt: String, newerPayloadVersion: String? = nil,
             revision: String? = nil) -> TrainerProfileEntry {
        .init(id: id, name: name, updatedAt: updatedAt, newerPayloadVersion: newerPayloadVersion,
              revision: revision ?? String(repeating: updatedAt, count: 64))
    }
    func sheet(_ entries: [TrainerProfileEntry] = [], advertised: Bool? = true, dismiss: @escaping () -> Void = {}) -> some View {
        TrainerProfileManagerView(
            labels: TrainerProfileManagerLabels(localization: localization, explanation: "Instructions"),
            entries: entries, busy: false, enabled: true, revisionProtection: advertised, warning: warning,
            actions: TrainerProfileManagerActions(
                refresh: {}, read: { done in
                    DispatchQueue.main.async {
                        done(stored.map { TrainerProfileInventory(entries: $0, revisionProtection: supported) })
                        completedReads += 1
                    }
                }, save: { name, revision, done in
                    calls.append("save " + name); sentRevisions.append(revision); done(true)
                },
                load: { calls.append("load " + $0) }, delete: { name, revision in calls.append("delete " + name); sentRevisions.append(revision) },
                manageNewer: { action, id, _, revision, done in
                    calls.append(action.rawValue + " " + id)
                    if let revision { sentRevisions.append(revision) }
                    if action == .export { exportReply = done } else { done(nil, false) }
                },
                dismiss: dismiss
            )
        ).environmentObject(localization).trainerTheme(.standard)
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: sheet())
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "partial profile-load warning") { hasAXText(warning, in: host) }
    guard localization.language == .en else { return }

    func button(_ key: String, in root: Any? = nil) -> NativeAccessibilityControl {
        guard let control = namedNativeControl(root ?? host, role: "AXButton", name: localization.localized(key)),
              control.enabled else { fail("Missing enabled profile control: \(key)") }
        return control
    }
    func show(_ entry: TrainerProfileEntry, additional: [TrainerProfileEntry] = []) {
        stored = [entry] + additional
        host.rootView = sheet([entry] + additional)
        waitWindow(host, message: "profile row \(entry.name)") {
            nativeAccessibilityControls(host).contains {
                $0.role == "AXPopUpButton" && $0.valueText?.hasPrefix(entry.title(in: localization.language)) == true
            }
        }
        drainMainQueue()
    }
    func question(_ entry: TrainerProfileEntry, pressing key: String = "host.delete") -> NSWindow {
        _ = button(key).press()
        waitUntil(message: "profile confirmation for \(entry.name)") {
            window.attachedSheet.map { hasAXText(entry.name, in: $0) } ?? false
        }
        return window.attachedSheet!
    }
    func editName(_ name: String) {
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        guard let field = field(in: host) else { fail("Missing profile name field") }
        field.delegate?.controlTextDidBeginEditing?(.init(name: NSControl.textDidBeginEditingNotification, object: field))
        field.stringValue = name
        field.delegate?.controlTextDidChange?(.init(name: NSControl.textDidChangeNotification, object: field))
        field.delegate?.controlTextDidEndEditing?(.init(name: NSControl.textDidEndEditingNotification, object: field))
        drainMainQueue()
    }

    show(row(id: "slot", name: "Original", updatedAt: "1"))
    let oldDelete = button("host.delete"), oldLoad = button("host.profile.load")
    show(row(id: "slot", name: "Replacement", updatedAt: "2"))
    _ = oldDelete.press()
    _ = oldLoad.press()
    drainMainQueue()
    check(calls.isEmpty, "A retained profile control targeted a different record")
    _ = button("host.profile.load").press()
    waitUntil(message: "current profile load") { calls == ["load Replacement"] }

    let first = row(id: "slot", name: "Future", updatedAt: "3", newerPayloadVersion: "8")
    let second = row(id: "slot", name: "Future", updatedAt: "4", newerPayloadVersion: "8")
    show(first)
    let oldExport = button("host.profile.exportOriginal")
    _ = oldExport.press()
    waitUntil(message: "current profile export request") { exportReply != nil }
    check(calls.popLast() == "export slot", "Export did not use the selected newer profile")
    let obsolete = button("host.delete", in: question(first))
    show(second)
    waitUntil(message: "retiring obsolete profile confirmation") { window.attachedSheet == nil }
    _ = oldExport.press()
    _ = obsolete.press()
    exportReply?(nil, true) // A current reply without bytes would display an error.
    exportReply = nil
    drainMainQueue()
    check(calls == ["load Replacement"] && !hasAXText(localization.localized("host.profile.exportFailed"), in: host),
          "An obsolete profile action survived a same-ID update")

    let stale = button("host.delete")
    window.contentView = nil
    drainMainQueue()
    window.contentView = host
    waitWindow(host, message: "reopened profile sheet") {
        namedNativeControl(host, role: "AXButton", name: localization.localized("host.delete"))?.enabled == true
    }
    drainMainQueue()
    _ = stale.press()
    drainMainQueue()
    check(window.attachedSheet == nil, "A previous presentation opened a delete dialog")
    _ = button("host.cancel", in: question(second)).press()
    waitUntil(message: "cancel newer profile deletion") { window.attachedSheet == nil }
    _ = button("host.delete", in: question(second)).press()
    waitUntil(message: "confirm current newer profile deletion once") {
        window.attachedSheet == nil && calls == ["load Replacement", "delete slot"]
    }

    editName("First")
    let oldCopy = button("host.profile.saveCopy"), oldSave = button("host.profile.save")
    editName("Second")
    _ = oldCopy.press()
    _ = oldSave.press()
    drainMainQueue()
    check(calls.count == 2, "A retained button saved to a changed destination")

    // Legacy profiles without explicit IDs can differ only by their UTF-8 spelling.
    let newerDelete = button("host.delete")
    let composed = "Caf\u{e9}", decomposed = "Cafe\u{301}"
    show(row(id: composed, name: composed, updatedAt: "5"),
         additional: [row(id: decomposed, name: decomposed, updatedAt: "6")])
    _ = newerDelete.press()
    drainMainQueue()
    check(calls.count == 2, "A newer-profile button deleted an ordinary profile without confirmation")
    editName(decomposed)
    // Saving over a profile asks first. So does deleting one.
    _ = button("host.cancel", in: question(row(id: decomposed, name: decomposed, updatedAt: "6"), pressing: "host.profile.save")).press()
    waitUntil(message: "cancel replacing a profile") { window.attachedSheet == nil }
    _ = button("host.cancel", in: question(row(id: composed, name: composed, updatedAt: "5"))).press()
    waitUntil(message: "cancel deleting a profile") { window.attachedSheet == nil }
    check(calls.count == 2, "a profile was replaced or deleted without the player's answer")

    // The shown list does not prove that a name is free, and an answer is only about the profile it was given for.
    let listed = [row(id: composed, name: composed, updatedAt: "5"), row(id: decomposed, name: decomposed, updatedAt: "6")]
    let unseen = row(id: "unseen", name: "Unseen", updatedAt: "7")
    editName("Unseen")
    stored = nil
    _ = button("host.profile.save").press()
    drainMainQueue()
    check(calls.count == 2 && window.attachedSheet == nil, "a profile was saved although the stored ones could not be read")
    stored = listed + [unseen]
    var asked = question(unseen, pressing: "host.profile.save")
    stored = listed + [row(id: "unseen", name: "Unseen", updatedAt: "7", revision: String(repeating: "8", count: 64))]
    _ = button("host.profile.replace", in: asked).press()
    waitUntil(message: "ask again about a profile that changed") { window.attachedSheet.map { $0 !== asked } ?? false }
    asked = window.attachedSheet!
    check(calls.count == 2, "an answer replaced a profile that had changed since")
    host.rootView = sheet(listed + [row(id: "unseen", name: "Unseen", updatedAt: "7", revision: String(repeating: "9", count: 64))])
    waitUntil(message: "retire the question about a changed profile") { window.attachedSheet == nil }
    check(calls.count == 2, "a retired question replaced a profile")
    stored = listed
    host.rootView = sheet(listed)
    editName(decomposed)
    _ = button("host.profile.replace", in: question(row(id: decomposed, name: decomposed, updatedAt: "6"), pressing: "host.profile.save")).press()
    waitWindow(host, message: "exact saved profile selection") {
        hasAXText(decomposed + " · 6", in: host)
    }
    _ = button("host.profile.load").press()
    waitUntil(message: "load exact saved profile") { calls.count == 4 }
    check(calls[2].utf8.elementsEqual(("save " + decomposed).utf8)
          && calls[3].utf8.elementsEqual(("load " + decomposed).utf8), "Saved and loaded profile names diverged")
    _ = button("host.delete", in: question(row(id: decomposed, name: decomposed, updatedAt: "6"))).press()
    waitUntil(message: "delete an ordinary profile once") { calls.count == 5 }
    check(calls[4].utf8.elementsEqual(("delete " + decomposed).utf8), "The wrong profile was deleted")
    check(sentRevisions == [String(repeating: "4", count: 64), String(repeating: "6", count: 64),
                            String(repeating: "6", count: 64)], "the confirmed mutations did not carry their exact revisions")

    // Even absent names must be conditional. The actual file check is the Worker's job.
    editName("New")
    _ = button("host.profile.save").press()
    waitUntil(message: "new name conditional save") { calls.count == 6 }
    check(sentRevisions.last == BackendProfileRevision.absent, "a new name was not conditionally saved")

    // A legacy reply has no conditional-write guarantee even if the previous UI
    // had a protected row. Neither save nor delete may silently drop the condition.
    supported = false
    host.rootView = sheet(listed, advertised: nil)
    drainMainQueue()
    let unsupported = localization.localized("host.profile.revisionUnavailable")
    func showsBothWarnings() -> Bool {
        // The sheet joins its existing partial-load warning and the new protection
        // warning into one accessible Text. Both must remain discoverable.
        nativeAccessibilityControls(host).contains { control in
            [control.text, control.label, control.valueText].compactMap { $0 }.contains {
                $0.contains(warning) && $0.contains(unsupported)
            }
        }
    }
    let beforeLegacyWrites = sentRevisions
    editName("Legacy New")
    let beforeLegacySaveRead = completedReads
    _ = button("host.profile.save").press()
    waitWindow(host, message: "legacy write unavailable") {
        completedReads > beforeLegacySaveRead && showsBothWarnings()
    }
    check(calls.count == 6 && sentRevisions == beforeLegacyWrites, "legacy reply permitted an unconditional save")
    let beforeLegacyDeleteRead = completedReads
    _ = button("host.delete", in: question(listed[1])).press()
    waitWindow(host, message: "legacy delete unavailable") {
        completedReads > beforeLegacyDeleteRead && showsBothWarnings()
    }
    check(calls.count == 6 && sentRevisions == beforeLegacyWrites, "legacy reply permitted an unconditional delete")
    let legacy = TrainerProfileEntry(id: "legacy", name: "Legacy", updatedAt: "10")
    stored = [legacy]
    host.rootView = sheet([legacy], advertised: false)
    waitWindow(host, message: "legacy profile is readable") {
        nativeAccessibilityControls(host).contains {
            $0.role == "AXPopUpButton" && $0.valueText?.hasPrefix("Legacy · 10") == true
        }
    }
    _ = button("host.profile.load").press()
    waitUntil(message: "legacy profile load") { calls.count == 7 }
    check(calls.last == "load Legacy", "legacy profile could not be read")

    let saved = TrainerProfileEntry(id: "slot", name: "Late", updatedAt: "2026-12-31T22:30:00+00:00")
    let shown = saved.title(in: .en, timeZone: TimeZone(secondsFromGMT: 2 * 3600)!)
    check(shown.contains("Jan 1, 2027") && shown.contains("12:30") && !shown.contains("T22"), "A profile shows the time as \(shown)")

    // The actual native modal has a local name draft and no implicit Save.
    let keyboardSheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                                 styleMask: [.titled], backing: .buffered, defer: false)
    keyboardSheet.isReleasedWhenClosed = false
    let keyboardHost = NSHostingView(rootView: sheet(dismiss: { window.endSheet(keyboardSheet) }))
    keyboardSheet.contentView = keyboardHost
    window.beginSheet(keyboardSheet)
    defer { keyboardSheet.contentView = nil; keyboardSheet.close() }
    func nameField(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap(nameField).first
    }
    waitWindow(keyboardHost, message: "native Profile name sheet") {
        window.attachedSheet === keyboardSheet && keyboardSheet.isVisible && nameField(keyboardHost) != nil
    }
    let field = nameField(keyboardHost)!
    let callsBefore = calls
    check(keyboardSheet.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
          "Profile sheet does not use the shipped App appearance")
    func typeName(_ value: String) {
        check(keyboardSheet.makeFirstResponder(field), "could not edit real Profile field")
        guard let editor = field.currentEditor() as? NSTextView else { fail("missing native Profile field editor") }
        editor.selectAll(nil)
        editor.insertText(value, replacementRange: editor.selectedRange())
    }
    typeName("Retained Name")
    FixtureSheetGesture.returnKey.send(toSheetOf: window)
    waitWindow(keyboardHost, message: "Return commits only the profile name field") {
        window.attachedSheet === keyboardSheet && field.currentEditor() == nil && field.stringValue == "Retained Name"
    }
    FixtureSheetGesture.returnKey.send(toSheetOf: window)
    pump()
    check(window.attachedSheet === keyboardSheet && calls == callsBefore,
          "Return outside the field saved or closed the Profile sheet")
    typeName("Unsubmitted Name")
    FixtureSheetGesture.parentClick.send(toSheetOf: window)
    pump()
    check(window.attachedSheet === keyboardSheet && (field.currentEditor()?.string ?? field.stringValue) == "Unsubmitted Name",
          "blocked parent click discarded the Profile draft")
    // Test field cancellation in a separate explicit editing episode; the
    // native parent click may keep or resign the previous editor.
    check(keyboardSheet.makeFirstResponder(nil), "could not settle the local Profile field")
    check(field.stringValue == "Unsubmitted Name", "local Profile draft was discarded")
    typeName("Discarded Edit")
    FixtureSheetGesture.escape.send(toSheetOf: window)
    waitWindow(keyboardHost, message: "Escape cancels only the active Profile name edit") {
        window.attachedSheet === keyboardSheet && field.currentEditor() == nil && field.stringValue == "Unsubmitted Name"
    }
    FixtureSheetGesture.escape.send(toSheetOf: window)
    waitUntil(message: "Escape outside editing dismisses the Profile sheet") { window.attachedSheet == nil }
    check(calls == callsBefore, "keyboard navigation saved or loaded a profile")
}

@MainActor
private func verifyTextFieldLifecycle() {
    recordPhase("text-field.start")
    drainMainQueue()
    var text = "observed"
    var focused: String?
    var editingChanges: [Bool] = []
    var commits = 0
    var dismantling = false
    let trackEditing = TrainerTextField.editingTracker(Binding(get: { focused }, set: { focused = $0 }),
                                                      equals: "shared-key")
    let field = TrainerTextField(
        title: "Lifecycle fixture",
        text: Binding(get: { text }, set: { text = $0 }),
        onEditingChanged: { editing in
            precondition(!dismantling, "teardown synchronously notified its editing owner")
            trackEditing(editing)
            editingChanges.append(editing)
        },
        onCommit: { completion in
            commits += 1
            return completion.text
        }
    )

    let old = field.makeCoordinator()
    let oldView = NSTextField(string: "abandoned")
    oldView.delegate = old
    old.begin()
    dismantling = true
    TrainerTextField.dismantleNSView(oldView, coordinator: old)
    TrainerTextField.dismantleNSView(oldView, coordinator: old)
    dismantling = false
    precondition(old.edit == nil && oldView.delegate == nil && editingChanges == [true] && commits == 0,
                 "teardown committed or synchronously notified its abandoned edit")

    // A replacement can take focus before the old end notification is drained.
    let replacement = field.makeCoordinator()
    let replacementView = NSTextField(string: "completed")
    replacementView.delegate = replacement
    replacement.begin()
    precondition(editingChanges == [true, false, true] && focused == "shared-key",
                 "the previous edit did not end before the replacement began")
    drainMainQueue()
    precondition(editingChanges == [true, false, true] && focused == "shared-key" && commits == 0,
                 "a delayed old end cleared the replacement's focus or duplicated an end")
    replacement.controlTextDidEndEditing(
        Notification(name: NSControl.textDidEndEditingNotification, object: replacementView))
    precondition(editingChanges == [true, false, true, false] && focused == nil && commits == 1 && text == "completed",
                 "normal completion must notify the editing owner synchronously")

    let removed = field.makeCoordinator()
    let removedView = NSTextField()
    removedView.delegate = removed
    removed.begin()
    dismantling = true
    TrainerTextField.dismantleNSView(removedView, coordinator: removed)
    dismantling = false
    precondition(focused == "shared-key", "teardown ended editing before leaving SwiftUI's update")
    drainMainQueue()
    precondition(focused == nil && editingChanges == [true, false, true, false, true, false] && commits == 1,
                 "a removed editor retained focus or delivered an extra notification")
    recordPhase("text-field.complete")
    print("trainer_text_field_lifecycle_ok")
}

@MainActor
private func verifyShortcutCaptureInProfiles() {
    enum Action: String { case edit }
    func loaded(_ profile: [String: Any]) -> TrainerShortcutStore<Action> {
        var store = TrainerShortcutStore<Action>(orderedActions: [.edit], defaultLayout: [.edit: HotkeyChord.controlOptionDigit(1)!])
        check(store.applyProfile(profile) == .applied, "a Profile did not load its shortcuts")
        return store
    }
    func capture(_ code: UInt16, _ text: String) -> HotkeyChord? {
        HotkeyChord.capture(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option],
            timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code
        )!)
    }
    let cases: [(UInt16, String, String)] = [
        (76, "\u{3}", "⌤"), (76, "", "⌤"), (71, "\u{F739}", "⌧"), (115, "\u{F729}", "↖"),
        (121, "\u{F72D}", "⇟"), (105, "\u{F710}", "F13"), (90, "\u{F717}", "F20"), (0, "é", "É"),
    ]
    for (code, text, label) in cases {
        guard let chord = capture(code, text) else { fail("key \(code) did not capture") }
        var store = loaded([:])
        check(chord.displayText == "⌃⌥" + label && store.set(.edit, chord: chord) == .applied
              && loaded(store.payload()).chord(.edit) == chord, "key \(code) lost its label or binding in a Profile")
    }
    for text in ["", "\u{3}", "\u{7F}", "\u{80}", "\u{F7FF}"] {
        check(capture(200, text) == nil, "unknown nonprinting key accepted")
    }
    check(loaded(["edit": ["keyCode": 76, "modifiers": 0, "keyLabel": "\u{3}"] as [String: Any]]).chord(.edit).displayText == "⌤",
          "lost a legacy keypad Enter override")
    check(HotkeyChord(payload: ["keyCode": 18, "modifiers": 0, "keyLabel": "\u{3}"]) == nil,
          "accepted a control label on a different physical key")
}

/// The shortcut sheet over a real store.
private struct ShortcutSettingsFixture: View {
    enum Action: String, CaseIterable { case first, second, disableAll }
    @State private var store = TrainerShortcutStore<Action>(
        orderedActions: Action.allCases,
        defaultLayout: TrainerHotkeyLayout.defaultLayout(
            orderedActions: Action.allCases, dedicated: [.disableAll: TrainerHotkeyLayout.disableAllChord]),
        lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord]
    )

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: .constant(true),
            entries: Action.allCases.map { action in
                TrainerShortcutSettingsEntry(id: action.rawValue, title: action.rawValue, icon: .shield,
                                             chordText: store.chord(action).displayText, isEditable: action != .disableAll)
            },
            onAssign: { id, chord in
                switch store.set(Action(rawValue: id)!, chord: chord) {
                case .applied: return .applied
                case .conflict(let other): return .conflict(actionID: other.rawValue)
                }
            }
        )
    }
}

@main
struct Runner {
    @MainActor
    static func main() throws {
        let raw = CommandLine.arguments
        guard raw.count >= 2 else { fail("expected subcommand") }
        switch raw[1] {
        case "text-field":
            _ = TestHostApplication.shared
            prepareNativeFixture()
            verifyWorkbenchSearchInput()
            verifyRetainedHostPages()
            verifySectionScrollInterruptions()
            verifyMeasuredLayoutReflow()
            verifyTextFieldLifecycle()
            return
        case "game-set":
            guard raw.count >= 4 else { fail("expected python, worker") }
            _ = NSApplication.shared
            prepareNativeFixture()
            try verifyChangeableGameSet(python: URL(fileURLWithPath: raw[2]), worker: URL(fileURLWithPath: raw[3]))
            return
        case "lifecycle", "startup-crash":
            guard raw.count >= 5 else { fail("expected target, python, worker") }
        default:
            fail("unknown subcommand: \(raw[1])")
        }
        let targetURL = URL(fileURLWithPath: raw[2])
        let pythonURL = URL(fileURLWithPath: raw[3])
        let workerURL = URL(fileURLWithPath: raw[4])

        recordPhase("startup.localization")
        let app = TestHostApplication.shared as! TestHostApplication
        app.setActivationPolicy(.accessory)
        prepareNativeFixture()
        check(!NSApp.isActive, "Headless lifecycle fixture must start with NSApp.isActive == false")

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        check(localization.localized("host.shortcutSettings") != "host.shortcutSettings",
              "Host.strings table did not load beside test executable")

        func makeContext<Module: FixtureWorkbench>(
            _ module: Module.Type,
            model: Module.Model,
            localization: TrainerLocalizationStore? = nil,
            backendScriptURL: URL? = nil,
            targetMonitor: TrainerTargetProcessMonitor? = nil
        ) -> FixtureGameContext<Module> {
            let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
                executableURL: pythonURL, argumentsPrefix: ["-u"], forceKillDelay: 0.05
            )))
            let log = TrainerLogSink(url: workerURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString))
            return FixtureGameContext<Module>(session: session, backendScriptURL: backendScriptURL ?? workerURL,
                logSink: log, targetMonitor: targetMonitor, localization: localization) { _ in model }
        }

        if raw[1] == "startup-crash" {
            // A worker that exits before a verified reply exhausts the session
            // retries and one Host fallback, even with a foreground detached target.
            recordPhase("10.startup-crash-recovery")
            do {
                // The Host must not offer restart when startup never recorded a backend configuration.
                let missingURL = workerURL.deletingLastPathComponent().appendingPathComponent("never-configured-worker.py")
                let missingModel = LifecycleStubModel()
                let missing = makeContext(LifecycleStubModule.self, model: missingModel, backendScriptURL: missingURL)
                defer { missing.session.stop() }
                waitUntil(message: "missing backend startup refusal") { missing.backendStatus.errorCode == "backend_start_failed" }
                let card = missing.connectionStatusCard(onLaunch: nil)
                missing.services.logSink.flush()
                let log = try String(contentsOf: missing.services.logSink.currentLogURL(), encoding: .utf8)
                check(!missing.backendStatus.error.contains(missingURL.path) && log.contains(missingURL.path),
                      "startup diagnostic path was not confined to the log")
                check(!missing.backendRestartAllowed && card.primaryActionTitleKey == "host.restartBackend" && !card.primaryActionEnabled,
                      "Host offered restart without a recorded configuration")
            }
            do {
                // This invocation owns the fault marker and startup journal.
                let crashWorkerURL = workerURL.deletingLastPathComponent().appendingPathComponent("startup-crash-worker.py")
                try FileManager.default.copyItem(at: workerURL, to: crashWorkerURL)
                let crashMarker = crashWorkerURL.deletingPathExtension().appendingPathExtension("crash")
                let startsURL = crashWorkerURL.deletingPathExtension().appendingPathExtension("starts")
                try Data().write(to: crashMarker)
                defer { try? FileManager.default.removeItem(at: crashMarker) }
                app.fakeActive = true
                defer { app.fakeActive = false }
                let model = LifecycleStubModel()
                model.connected = true
                let context = makeContext(LifecycleStubModule.self, model: model, backendScriptURL: crashWorkerURL)
                defer { context.session.stop() }
                postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: 41010)
                context.performConnectionAction()
                model.connected = false
                model.notifyChanged()
                waitUntil(5, message: "startup crash recovery exhausts") {
                    model.restartBackendCount >= 1 && !context.session.isStarted && !context.backendStatus.busy
                }
                pump(0.25)
                let starts = try String(contentsOf: startsURL, encoding: .utf8).split(separator: "\n")
                check(model.restartBackendCount == 1 && starts.count == 4,
                      "unverified worker repeatedly rearmed Host fallback: \(model.restartBackendCount), \(starts.count); \(starts)")
                let expectedWorker = crashWorkerURL.resolvingSymlinksInPath().standardizedFileURL.path
                for start in starts {
                    guard let record = try JSONSerialization.jsonObject(with: Data(start.utf8)) as? [String: Any],
                          let script = record["script"] as? String, let pid = record["pid"] as? Int, pid > 0 else {
                        fail("startup journal omitted its worker identity: \(start)")
                    }
                    check(URL(fileURLWithPath: script).resolvingSymlinksInPath().standardizedFileURL.path == expectedWorker,
                          "startup journal included a different context's worker: \(start)")
                }
                check(!context.backendStatus.backendAvailable && !context.backendStatus.busy,
                      "exhausted startup crash did not settle")
                // Once bounded recovery is exhausted, the Host's own restart action is still available,
                // even though the module's ordinary request gate is closed. A lost read never locks the game.
                check(!context.backendStatus.requiresTargetRestart, "startup recovery locked the target")
                model.hostActionsEnabled = false
                let card = context.connectionStatusCard(onLaunch: nil)
                check(card.primaryActionTitleKey == "host.restartBackend" && card.primaryActionEnabled,
                      "exhausted startup recovery hid the Host restart action")
                try FileManager.default.removeItem(at: crashMarker)
                card.performPrimaryAction()
                check(context.session.currentStatus.busy && context.session.currentStatus.operation.key == "host.restartBackend"
                      && context.session.currentStatus.notice.isEmpty, "restart action did not reach the session")
                waitUntil(5, message: "manual recovery from exhausted backend") {
                    context.backendStatus.backendAvailable && !context.backendStatus.busy
                }
                check(model.restartBackendCount == 2 && !context.backendStatus.requiresTargetRestart,
                      "manual worker recovery was duplicated or locked the target")
            }

            recordPhase("startup-crash.complete")
            print("core_host_startup_crash_macos_ok")
            return
        }

        verifyNavigationAndSaveReplyOwnership()

        // Exercise the actual template image, including menu/compact sizing.
        for role in TrainerSemanticIcon.allCases {
            for scale in [1.0, 2.0] {
                let renderer = ImageRenderer(content: TrainerGlyph(role).foregroundStyle(.black))
                renderer.scale = scale
                guard let image = renderer.cgImage else { fail("missing glyph: \(role)") }
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                pixels.withUnsafeMutableBytes { data in
                    let context = CGContext(data: data.baseAddress, width: image.width, height: image.height,
                                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                check(pixels.contains { $0 > 0 }, "empty glyph: \(role) at \(scale)x")
            }
        }

        func stopWorker(_ session: TrainerBackendSession) {
            session.stop()
            waitUntil(message: "worker stops with a restartable configuration") {
                !session.isStarted && !session.currentStatus.busy && session.canRestart
            }
        }

        // A simultaneous suite has the same executable and subdirectory.
        // Its synthetic game must never be mistaken for this run's target.
        recordPhase("0.parallel-target-isolation")
        do {
            let sibling = targetURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("parallel/HostFixture/\(LifecycleModuleSpec.processName)")
            try FileManager.default.createDirectory(at: sibling.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: targetURL, to: sibling)
            let other = try spawnTargetProcess(at: sibling)
            defer { terminateTarget(other) }
            let monitor = TrainerTargetProcessMonitor(
                processName: LifecycleModuleSpec.processName, bundleIdentifier: LifecycleModuleSpec.bundleID,
                executablePathSuffix: LifecycleModuleSpec.suffix
            )
            check(!monitor.isRunning, "parallel fixture was discovered as this run's target")

            // A pending UI callback must not run inside an explicit snapshot.
            // It could replace a context before the caller has checked its result.
            @MainActor final class Delivery { var happened = false }
            let delivery = Delivery()
            RunLoop.main.perform { MainActor.assumeIsolated { delivery.happened = true } }
            monitor.refresh()
            check(!delivery.happened, "presence lookup re-entered the main run loop")
            waitUntil(message: "normal UI delivery after the presence lookup") { delivery.happened }

            let own = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(own) }
            guard let first = monitor.refreshForDisplay(), first == monitor.refreshForDisplay() else {
                fail("repeated appearance did not share the display lookup")
            }
            check(!monitor.isRunning, "appearance blocked until the target lookup finished")
            waitUntil(message: "display lookup found only this fixture") {
                monitor.targetObservation.runningProcessIdentifiers == [own.processIdentifier]
            }
            check(monitor.launchGeneration == 0 && monitor.activationGeneration == 0,
                  "display discovery fabricated an event")

            let explicit = monitor.refreshForDisplay()
            monitor.refresh()
            check(explicit?.isCancelled == true, "an unchanged explicit snapshot did not supersede the display lookup")
            guard let older = monitor.refreshForDisplay() else { fail("missing deferred lookup") }
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: 41023)
            let finished = Delivery()
            Task { await older.value; finished.happened = true }
            waitUntil(message: "superseded display task settled") { finished.happened }
            check(older.isCancelled && monitor.targetObservation.processIdentifier == 41023
                  && monitor.targetObservation.runningProcessIdentifiers == [own.processIdentifier, 41023]
                  && monitor.launchGeneration == 1,
                  "a stale display lookup overwrote the definitive launch")

            var retired: TrainerTargetProcessMonitor? = TrainerTargetProcessMonitor(
                processName: LifecycleModuleSpec.processName, bundleIdentifier: LifecycleModuleSpec.bundleID,
                executablePathSuffix: LifecycleModuleSpec.suffix
            )
            let discarded = retired?.refreshForDisplay()
            retired = nil
            waitUntil(message: "retiring a page monitor cancelled its display lookup") { discarded?.isCancelled == true }
        }

        // Keep a live launcher before exec so launch readiness proves the
        // native image, including when ownership registration has completed.
        recordPhase("0a.delayed-target-exec")
        do {
            let folder = workerURL.deletingLastPathComponent()
            let ready = folder.appendingPathComponent("target-launcher-ready")
            let release = folder.appendingPathComponent("target-launcher-release")
            let delayed = Process()
            delayed.executableURL = pythonURL
            delayed.arguments = ["-c", """
                import os, pathlib, sys, time
                pathlib.Path(sys.argv[1]).touch()
                while not pathlib.Path(sys.argv[2]).exists():
                    time.sleep(0.005)
                os.execv(sys.argv[3], [sys.argv[3]])
                """, ready.path, release.path, targetURL.path]
            delayed.standardInput = FileHandle.nullDevice
            delayed.standardOutput = FileHandle.nullDevice
            delayed.standardError = FileHandle.nullDevice
            try delayed.run()
            defer { terminateTarget(delayed) }
            waitUntil(message: "target launcher is waiting before native exec") {
                FileManager.default.fileExists(atPath: ready.path)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                do { try Data().write(to: release) }
                catch { fail("could not release target launcher: \(error)") }
            }
            waitForTargetExecutable(delayed, at: targetURL)
            check(FileManager.default.fileExists(atPath: release.path),
                  "target readiness returned while the launcher was still held before exec")
            let monitor = TrainerTargetProcessMonitor(
                processName: LifecycleModuleSpec.processName, bundleIdentifier: LifecycleModuleSpec.bundleID,
                executablePathSuffix: LifecycleModuleSpec.suffix
            )
            check(monitor.isRunning && monitor.targetObservation.processIdentifier == delayed.processIdentifier,
                  "released native target was not discoverable immediately after launch readiness")
        }

        // A known conflicting bundle identity cannot fall back to an otherwise
        // matching executable suffix, for either workspace or kernel events.
        recordPhase("0b.conflicting-bundle-id")
        do {
            let monitor = TrainerTargetProcessMonitor(
                processName: LifecycleModuleSpec.processName, bundleIdentifier: LifecycleModuleSpec.bundleID,
                executablePathSuffix: LifecycleModuleSpec.suffix
            )
            let imposter = FakeRunningApp(pid: 41011, bundle: "test.other.fixture",
                url: LifecycleModuleSpec.fakeAppURL, name: LifecycleModuleSpec.processName)
            for notification in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
                NSWorkspace.shared.notificationCenter.post(name: notification, object: NSWorkspace.shared,
                    userInfo: [NSWorkspace.applicationUserInfoKey: imposter])
                pump(0.01)
            }
            check(!monitor.isRunning && monitor.launchGeneration == 0 && monitor.activationGeneration == 0,
                  "conflicting bundle identity fell back to a matching executable name")
            check(imposter.executableQueries == 0, "read a conflicting application's executable before rejecting its identity")
            let elsewhere = FakeRunningApp(pid: 41013, bundle: LifecycleModuleSpec.bundleID,
                url: LifecycleModuleSpec.fakeAppURL.deletingLastPathComponent().appendingPathComponent("different"),
                name: LifecycleModuleSpec.processName)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didLaunchApplicationNotification,
                object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: elsewhere])
            check(!monitor.isRunning && monitor.launchGeneration == 0,
                  "matching bundle identity bypassed the declared executable suffix")
            let bundleless = FakeRunningApp(pid: 41012, bundle: nil,
                url: LifecycleModuleSpec.fakeAppURL, name: LifecycleModuleSpec.processName)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didLaunchApplicationNotification,
                object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: bundleless])
            pump(0.01)
            check(monitor.isRunning && monitor.launchGeneration == 1,
                  "missing bundle identity lost the declared executable fallback")

            let bundle = workerURL.deletingLastPathComponent().appendingPathComponent("Imposter.app")
            let contents = bundle.appendingPathComponent("Contents")
            let executable = contents.appendingPathComponent("MacOS").appendingPathComponent(LifecycleModuleSpec.processName)
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: targetURL, to: executable)
            func writeIdentity(_ identifier: String) throws {
                let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": LifecycleModuleSpec.processName]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: contents.appendingPathComponent("Info.plist"))
            }
            try writeIdentity("test.other.fixture")
            let candidate = try spawnTargetProcess(at: executable)
            defer { terminateTarget(candidate) }
            let kernelMonitor = TrainerTargetProcessMonitor(
                processName: LifecycleModuleSpec.processName, bundleIdentifier: LifecycleModuleSpec.bundleID,
                executablePathSuffix: "Imposter.app/Contents/MacOS/\(LifecycleModuleSpec.processName)"
            )
            check(!kernelMonitor.isRunning, "kernel path fallback ignored a conflicting Info.plist identity")
            try writeIdentity(LifecycleModuleSpec.bundleID)
            kernelMonitor.refresh()
            check(kernelMonitor.isRunning && kernelMonitor.targetObservation.processIdentifier == candidate.processIdentifier,
                  "matching kernel-path identity was rejected")
        }

        // 1. Atomic launch observation and explicit automatic connect.
        recordPhase("1.atomic-launch-and-autoconnect")
        do {
            let model = LifecycleStubModel()

            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            check(!context.targetMonitor.isRunning, "primary-action launch fixture already has a target")
            var launches = 0
            model.primaryConnectionAction = .action(title: .init(key: "lifecycleFixture.detail"), enabled: true)
            context.connectionStatusCard(onLaunch: { launches += 1 }).performPrimaryAction()
            check(launches == 1 && model.manualConnectCount == 0,
                  "changing the primary label bypassed Launch")
            model.primaryConnectionAction = nil
            let defaultCard = context.connectionStatusCard(onLaunch: { launches += 1 })
            model.connectionMode = .offlineOnly
            defaultCard.performPrimaryAction()
            check(launches == 1, "a queued default launch ran after the module entered offline mode")
            model.connectionMode = .attachable

            var observations: [TrainerTargetObservation] = []
            let sub = context.targetMonitor.$targetObservation.dropFirst().sink { observations.append($0) }

            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: 41001)
            check(observations.count == 1, "expected 1 atomic launch observation, got \(observations)")
            check(observations[0] == TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 41001),
                  "unexpected atomic observation: \(observations[0])")
            check(model.targetLifetimeObservations.last == observations[0],
                  "model did not receive target lifetime observation")
            check(model.connectAutomaticallyCalls == [true],
                  "background launch attach lost targetJustLaunched == true: \(model.connectAutomaticallyCalls)")
            withExtendedLifetime(sub) {}

            let defaultModel = DefaultBehaviorStubModel()
            check(defaultModel.launchActionFromHost == nil,
                  "TrainerHostModel default launchActionFromHost must be nil")
            let defaultContext = makeContext(DefaultBehaviorStubModule.self, model: defaultModel)
            defer { defaultContext.session.stop() }
            localization.language = .en
            let defaultWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            defaultWindow.isReleasedWhenClosed = false
            let defaultHost = NSHostingView(
                rootView: TrainerHostSidebarCard(context: defaultContext, selected: true, onSelect: {})
                    .environmentObject(localization)
                    .trainerTheme(.standard)
            )
            defaultWindow.contentView = defaultHost
            defaultWindow.orderBack(nil)
            waitWindow(defaultHost, message: "default model without launchActionFromHost renders Connect Game") {
                namedNativeControl(defaultHost, role: "AXButton",
                                 name: localization.localized("host.connectGame"))?.enabled == true
                    && namedNativeControl(defaultHost, role: "AXButton",
                                          name: localization.localized("host.launchGame")) == nil
            }
            defaultWindow.contentView = nil
            defaultWindow.close()

            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: 41009)
            check(defaultModel.automaticConnectCount == 1,
                  "automatic launch did not call the explicit connect action")
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(defaultModel.refreshCount == 0 && defaultModel.automaticConnectCount == 1
                  && defaultModel.restartBackendCount == 0,
                  "TrainerHostModel default hostDidBecomeActive caused unexpected side effects")
            withExtendedLifetime(defaultContext) {}
        }

        // 2. Background gate & didActivateApplicationNotification separation + allowDiscoveryConnect: false.
        recordPhase("2.background-gate-and-discovery")
        do {
            let model = LifecycleStubModel()
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            stopWorker(context.session)

            // Silent discovery via refresh() must keep allowDiscoveryConnect == false.
            let discovered = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(discovered) }
            context.targetMonitor.refresh()
            pump(0.05)
            check(context.targetMonitor.isRunning, "targetMonitor.refresh did not discover running target")
            check(model.restartBackendCount == 0,
                  "discovery refresh unexpectedly authorized automatic backend restart")
            terminateTarget(discovered)
            context.targetMonitor.refresh()
            pump(0.05)

            // Activation before launch must not authorize restart.
            postWorkspace(NSWorkspace.didActivateApplicationNotification, pid: 41002)
            check(model.restartBackendCount == 0, "activation before launch triggered backend restart")

            // Launch consumes backend restart while preserving backgroundConnectionAllowed.
            let activeTarget = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(activeTarget) }
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: activeTarget.processIdentifier)
            check(model.restartBackendCount == 1, "launch did not consume backend restart")
            waitUntil(message: "backend availability after launch permits a single connection") {
                model.connectAutomaticallyCalls == [true]
            }

            // Becoming active before target activation must not invent targetActivated().
            app.fakeActive = true
            defer { app.fakeActive = false }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(model.connectAutomaticallyCalls == [true],
                  "applicationBecameActive connected before didActivateApplicationNotification: \(model.connectAutomaticallyCalls)")

            // Activation sets targetActivated() without calling reconcileAutomaticConnection().
            let activationsBefore = context.targetMonitor.activationGeneration
            postWorkspace(NSWorkspace.didActivateApplicationNotification, pid: activeTarget.processIdentifier)
            check(context.targetMonitor.activationGeneration == activationsBefore &+ 1,
                  "didActivate did not increment activationGeneration")
            check(model.restartBackendCount == 1 && model.connectAutomaticallyCalls == [true],
                  "activationGeneration sink called reconcileAutomaticConnection() directly: \(model.connectAutomaticallyCalls)")
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(model.connectAutomaticallyCalls == [true, false],
                  "activationGeneration sink did not call connectionPolicy.targetActivated(): \(model.connectAutomaticallyCalls)")
            app.fakeActive = false

            model.connected = true
            model.notifyChanged()
            pump(0.05)
            model.connected = false
            model.notifyChanged()
            pump(0.05)
            postWorkspace(NSWorkspace.didActivateApplicationNotification, pid: activeTarget.processIdentifier)
            model.notifyChanged()
            pump(0.05)
            check(model.connectAutomaticallyCalls == [true, false],
                  "background reconnect ran without NSApp.isActive or launch permission: \(model.connectAutomaticallyCalls)")

            model.connected = true
            model.notifyChanged()
            pump(0.05)
            model.primaryConnectionAction = .action(title: .init(key: "lifecycleFixture.detail"), enabled: true)
            context.connectionStatusCard(onLaunch: nil).performPrimaryAction()
            check(model.manualDisconnectCount == 1, "changing the primary label bypassed manual disconnect")
            model.connected = false
            model.notifyChanged()
            pump(0.05)
            app.fakeActive = true
            postWorkspace(NSWorkspace.didActivateApplicationNotification, pid: activeTarget.processIdentifier)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(model.connectAutomaticallyCalls == [true, false],
                  "activation reconnected a target after a manual disconnect through the custom label")

            var handshakes = 0
            model.primaryConnectionAction = .action(
                title: .init(key: "lifecycleFixture.detail"), enabled: true,
                perform: { handshakes += 1 }
            )
            let customCard = context.connectionStatusCard(onLaunch: nil)
            customCard.performPrimaryAction()
            check(handshakes == 1 && model.manualConnectCount == 0,
                  "the module's custom handshake used the Host connect action")

            // A custom closure cannot bypass the Host's module request gate,
            // either in the rendered button state or after a stale render.
            model.hostActionsEnabled = false
            let disabledCard = context.connectionStatusCard(onLaunch: nil)
            check(!disabledCard.primaryActionEnabled,
                  "custom primary action bypassed the Host request gate in its button state")
            model.hostActionsEnabled = true
            let staleEnabledCard = context.connectionStatusCard(onLaunch: nil)
            model.hostActionsEnabled = false
            staleEnabledCard.performPrimaryAction()
            check(handshakes == 1,
                  "custom primary action bypassed the Host request gate after a stale render")
            model.hostActionsEnabled = true

            let refreshBeforeGate = model.refreshCount
            model.hostActionsEnabled = false
            customCard.onRefresh()
            context.performConnectionAction()
            check(model.refreshCount == refreshBeforeGate && model.manualConnectCount == 0,
                  "a stale sidebar refresh or direct connection action bypassed the Host request gate")
            model.hostActionsEnabled = true

            model.connectionMode = .offlineOnly
            customCard.performPrimaryAction()
            context.performConnectionAction()
            check(handshakes == 1 && model.manualConnectCount == 0,
                  "a queued custom or direct connection action ran after the module entered offline mode")
            model.connectionMode = .attachable

            model.primaryConnectionAction = .unavailable(title: .init(key: "lifecycleFixture.detail"),
                                                         reason: .init(key: "host.backend.error.unavailable"))
            customCard.performPrimaryAction()
            check(handshakes == 1, "a queued action ran after the module made it unavailable")
        }

        // 3. PID-only target replacement while connected & running.
        recordPhase("3.pid-only-replacement")
        do {
            let p1 = try spawnTargetProcess(at: targetURL)
            var p2: Process? = nil
            defer { terminateTarget(p1); terminateTarget(p2) }
            let pid1 = p1.processIdentifier

            let model = LifecycleStubModel()

            model.connected = true
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            check(context.targetMonitor.isRunning && context.targetMonitor.targetObservation.processIdentifier == pid1,
                  "initial monitor did not find target PID \(pid1)")
            model.refreshCount = 0
            model.connectAutomaticallyCalls.removeAll()

            terminateTarget(p1)
            let proc2 = try spawnTargetProcess(at: targetURL)
            p2 = proc2
            let pid2 = proc2.processIdentifier
            check(pid2 != pid1, "replacement process reused same PID")

            context.targetMonitor.refresh()
            pump(0.05)
            check(context.targetMonitor.targetObservation.processIdentifier == pid2,
                  "monitor did not pick up replacement PID \(pid2)")
            check(model.targetLifetimeObservations.last?.processIdentifier == pid2,
                  "model did not receive replacement PID lifetime observation")
            check(model.refreshCount == 1,
                  "PID-only replacement did not invalidate stale connected state via refreshFromHost")

            model.connected = false
            model.notifyChanged()
            pump(0.05)
            check(model.connectAutomaticallyCalls.isEmpty,
                  "PID-only replacement granted background attach permission")

            // Reconnect to replacement proc2 and verify a subsequent exit still invalidates connected state
            // (proves targetStateChanged(running: false) ran BEFORE observeTarget(running: true)).
            model.connected = true
            model.notifyChanged()
            pump(0.05)
            terminateTarget(proc2)
            context.targetMonitor.refresh()
            waitUntil(message: "subsequent exit after PID-only replacement triggers second refreshFromHost") {
                model.refreshCount == 2
            }
        }

        // 4. Discovery invalidates in-flight state. Session-owned busy then
        // delays exit and replacement refresh.
        recordPhase("4.discovery-invalidation-and-busy")
        do {
            let model = LifecycleStubModel()
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            func holdRequest() -> URL {
                let release = workerURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
                var dispatched = false
                context.session.send("wait", params: ["release": release.path], operation: "hold", announceSuccess: false,
                                     started: { dispatched = true })
                check(context.backendStatus.busy && !context.canTerminate, "shared request did not block quit")
                // Busy includes a request waiting for the worker greeting.
                // This case needs an in-flight reply before discovery.
                waitUntil(message: "held request was dispatched") { dispatched }
                return release
            }
            let discoveryRequest = holdRequest()
            let pExit = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(pExit) }
            context.targetMonitor.refresh()
            check(context.targetMonitor.isRunning && context.targetMonitor.launchGeneration == 0,
                  "fixture did not discover its target without a launch notification")
            try Data().write(to: discoveryRequest)
            waitUntil(message: "pre-discovery request settles") { !context.backendStatus.busy }
            check(model.staleReplyCount == 1 && model.connectAutomaticallyCalls.isEmpty,
                  "target discovery adopted the previous absence or started an automatic connection")

            model.connected = true
            let firstRequest = holdRequest()
            terminateTarget(pExit)
            context.targetMonitor.refresh()
            check(model.refreshCount == 0, "exit refresh ran while the session was busy")
            try Data().write(to: firstRequest)
            waitUntil(message: "idle session refreshes exited target while backgrounded") {
                model.refreshCount == 1 && context.canTerminate
            }

            model.refreshCount = 0
            let secondRequest = holdRequest()
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: 41003)
            check(model.refreshCount == 0 && model.connectAutomaticallyCalls.isEmpty,
                  "launch acted before the previous request completed")
            try Data().write(to: secondRequest)
            waitUntil(message: "replacement refresh precedes its launch connect") { model.refreshCount == 1 }
            check(model.connectAutomaticallyCalls.isEmpty, "launch connected before exit refresh")
            model.connected = false
            model.notifyChanged()
            waitUntil(message: "launch connects after old attachment refresh") {
                model.connectAutomaticallyCalls == [true]
            }

            // A consumed launch opportunity cannot grant background restart.
            stopWorker(context.session)
            pump(0.05)
            check(model.restartBackendCount == 0,
                  "automatic backend restart ran without foreground or launch permission")
        }

        // 5. NSApplication.didBecomeActiveNotification (applicationBecameActive).
        recordPhase("5.did-become-active")
        do {
            // 5a: Silent exit triggers refreshFromHost + hostDidBecomeActive.
            let pSilent = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(pSilent) }
            let model = LifecycleStubModel()

            model.connected = true
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            terminateTarget(pSilent)
            model.refreshCount = 0
            model.didBecomeActiveCount = 0
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(!context.targetMonitor.isRunning, "applicationBecameActive did not refresh targetMonitor")
            check(model.refreshCount == 1, "applicationBecameActive exit did not trigger refreshFromHost")
            check(model.didBecomeActiveCount == 1, "applicationBecameActive did not notify model.hostDidBecomeActive")
        }
        do {
            // 5b: Silent start seen on didBecomeActive uses allowDiscoveryConnect: false.
            let model = LifecycleStubModel()
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            stopWorker(context.session)
            let pLate = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(pLate) }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            pump(0.05)
            check(context.targetMonitor.isRunning, "didBecomeActive did not detect silently started target")
            check(model.restartBackendCount == 0,
                  "didBecomeActive target discovery granted automatic attach/restart")
        }

        // Shared workbench search selection routes through the same presentation
        // and catalog callback as the displayed result buttons and Return key.
        do {
            let model = LifecycleStubModel()
            model.searchEnabled = true
            let catalog = LifecycleStubModule.workbenchSearch(model: model)!
            let search = { query in catalog.search(query, localization) }
            var destinations: [String] = []
            let navigate = { (result: TrainerWorkbenchSearchCatalog.Result) in
                catalog.reveal(result) { section, _, _ in destinations.append(section) }
            }
            let presentation = TrainerWorkbenchSearchPresentation<String>()
            func present(_ query: String) {
                model.searchQuery = query
                presentation.queryChanged(query, pageVisible: true)
                presentation.resultsChanged(.init(query: query, ids: search(query).filter(\.canNavigate).map(\.id)))
            }
            present("matching")
            check(presentation.select("available", query: model.searchQuery, pageVisible: true,
                search: search, identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate),
                "available result refused selection")
            check(model.searchQuery.isEmpty && model.revealedSearchIDs == ["available"] && destinations == ["extra"],
                  "successful result did not clear query and reveal exactly once")
            present("matching")
            _ = presentation.moveSelection(by: 1, query: model.searchQuery, pageVisible: true, results: ["available", "reveal-only"])
            check(presentation.submit(query: model.searchQuery, pageVisible: true, search: search,
                identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate), "reveal-only result refused Return")
            check(model.searchQuery.isEmpty && model.revealedSearchIDs == ["available", "reveal-only"] && destinations == ["extra", "extra"],
                  "Return on a disabled but navigable result did not clear query and reveal exactly once")
            present("matching")
            check(!presentation.select("blocked", query: model.searchQuery, pageVisible: true,
                search: search, identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate), "blocked result navigated")
            check(model.searchQuery == "matching", "blocked result cleared query")
            model.searchQuery = "new query"
            check(!presentation.select("available", query: model.searchQuery, pageVisible: true,
                search: search, identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate), "stale result navigated")
            check(model.searchQuery == "new query", "stale result cleared current query")
            check(!presentation.submit(query: model.searchQuery, pageVisible: true, search: search,
                identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate), "empty search navigated")
            check(model.searchQuery == "new query", "empty search cleared current query")
            present("matching")
            presentation.dismiss()
            check(model.searchQuery == "matching", "dismissal cleared query")
            presentation.pageVisibilityChanged(false)
            check(!presentation.submit(query: model.searchQuery, pageVisible: false, search: search,
                identifier: { $0.id }, isAvailable: { $0.canNavigate }, navigate: navigate), "hidden page navigated")
            check(model.searchQuery == "matching" && model.revealedSearchIDs.count == 2 && destinations.count == 2,
                  "rejected or hidden result changed query or reveal count")
        }

        // 6. Rendered TrainerHostView + TrainerHostSidebarCard + connectionStatusCard (en & zh-CN).
        recordPhase("6.rendered-host-views")
        do {
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                let stepLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
                stepLocalization.language = language
                let model = LifecycleStubModel()

                let context = makeContext(LifecycleStubModule.self, model: model, localization: stepLocalization)
                defer { context.session.stop() }
                check(stepLocalization.string(TrainerTextToken(key: "lifecycleFixture.hello")) ==
                      LifecycleStubModule.presentationText(key: "lifecycleFixture.hello", arguments: [], language: language),
                      "TrainerGameContext init did not register module presentation")

                func height<V: View>(_ view: V) -> CGFloat {
                    let host = NSHostingView(rootView: view
                        .environmentObject(stepLocalization)
                        .trainerTheme(.standard)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 200))
                    host.layoutSubtreeIfNeeded()
                    return host.fittingSize.height
                }
                let title = stepLocalization.string(TrainerTextToken(key: "host.feedback.currentIssues"))
                let sidebarRow = TrainerSectionButton(title: title, icon: .spark, compact: true) {}
                let searchRow = TrainerSectionButton(title: title, detail: "", icon: .spark) {}
                check(abs(height(sidebarRow) - 32) < 0.5, "sidebar row is not 32pt")
                check(abs(height(searchRow) - 44) < 0.5, "search row lost its 44pt hit height")
                let sidebar = TrainerHostSidebarSections(context: context, navigation: context.navigation)
                    .buttonStyle(.plain)
                let empty = height(sidebar)
                let expectedEmpty = height(Divider().padding(.vertical, 2)) + 4 + height(sidebarRow)
                check(abs(empty - expectedEmpty) < 0.5, "empty issues reserved a ghost gap")
                let issue = TrainerCurrentIssue(id: "geometry", text: TrainerTextToken(key: "host.feedback.currentIssues"))
                context.feedback.setIssueProvider { [issue] }
                let populated = height(sidebar)
                let entry = TrainerCurrentIssuesEntry(issues: [issue], detailsPresented: false, onShowDetails: {},
                                                     onCloseDetails: {}, onOpenLog: {}).buttonStyle(.plain)
                check(abs(populated - empty - height(entry) - 4) < 0.5, "populated issues lost the 4pt gap")
                context.feedback.setIssueProvider { [] }

                let lateTarget = try spawnTargetProcess(at: targetURL)
                defer { terminateTarget(lateTarget) }

                let hostViewWindow = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                    styleMask: [.titled], backing: .buffered, defer: false
                )
                hostViewWindow.isReleasedWhenClosed = false
                let hostViewHosting = NSHostingView(
                    rootView: context.content
                        .environmentObject(stepLocalization)
                        .trainerTheme(.standard)
                )
                hostViewWindow.contentView = hostViewHosting
                hostViewWindow.orderBack(nil)
                waitWindow(hostViewHosting, message: "TrainerHostView onAppear refreshes monitor") {
                    context.targetMonitor.isRunning
                }
                hostViewWindow.contentView = nil
                hostViewWindow.close()
                terminateTarget(lateTarget)
            }

            // Sidebar card + connectionStatusCard interactions.
            localization.language = .en
            let model = LifecycleStubModel()

            var launchCount = 0
            model.launchActionFromHost = { launchCount += 1 }
            model.searchEnabled = true
            model.searchQuery = "matching"
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            check(!context.targetMonitor.isRunning, "expected absent target at sidebar setup")

            let sidebarWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 420),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            sidebarWindow.isReleasedWhenClosed = false
            let sidebarHosting = NSHostingView(
                rootView: TrainerHostSidebarCard(context: context, selected: true, onSelect: {})
                    .environmentObject(localization)
                    .trainerTheme(.standard)
            )
            sidebarWindow.contentView = sidebarHosting
            sidebarWindow.orderBack(nil)

            waitWindow(sidebarHosting, message: "sidebar card renders Host section and Launch button") {
                nativeAccessibilityControls(sidebarHosting).contains {
                    $0.role == "AXButton" && $0.identifier == "trainer.section.extra"
                } && namedNativeControl(sidebarHosting, role: "AXButton",
                                      name: localization.localized("host.launchGame"))?.enabled == true
            }
            let section = nativeAccessibilityControls(sidebarHosting).first { $0.identifier == "trainer.section.extra" }
            check(section?.press() == true, "sidebar section refused activation")
            waitUntil(message: "sidebar section requests navigation") { context.navigation.request?.destination == "extra" }
            check(model.searchQuery.isEmpty && model.sidebarSelectCount == 1 && model.revealedSearchIDs.isEmpty,
                  "sidebar selection did not independently clear query and preserve module callback")

            let issuesTitle = localization.localized("host.feedback.currentIssues")
            check(namedNativeControl(sidebarHosting, role: "AXButton", name: issuesTitle) == nil,
                  "empty issues created a sidebar button")
            context.feedback.setIssueProvider {
                [TrainerCurrentIssue(id: "sidebar-fixture", text: TrainerTextToken(key: "lifecycleFixture.detail"))]
            }
            waitWindow(sidebarHosting, message: "populated issues add a sidebar button") {
                namedNativeControl(sidebarHosting, role: "AXButton", name: issuesTitle) != nil
            }
            check(namedNativeControl(sidebarHosting, role: "AXButton", name: issuesTitle)?.press() == true,
                  "Current Issues button refused activation")
            waitUntil(message: "Current Issues details open") { context.feedback.detailsPresented }
            context.feedback.setIssueProvider { [] }
            waitWindow(sidebarHosting, message: "resolved issues close and remove their sidebar entry") {
                !context.feedback.detailsPresented
                    && namedNativeControl(sidebarHosting, role: "AXButton", name: issuesTitle) == nil
            }

            check(namedNativeControl(sidebarHosting, role: "AXButton",
                                     name: localization.localized("host.launchGame"))!.press(),
                  "Launch button refused AX press")
            waitUntil(message: "Launch with absent target invokes launchAction") {
                launchCount == 1
            }
            check(model.manualConnectCount == 0,
                  "Launch with absent target unexpectedly connected")

            // Spawn target silently while UI still shows Launch -> pressing primary refreshes first and connects.
            let silent1 = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(silent1) }
            check(namedNativeControl(sidebarHosting, role: "AXButton",
                                     name: localization.localized("host.launchGame"))!.press(),
                  "stale Launch button refused AX press")
            waitUntil(message: "launchAction refreshes targetMonitor before choosing connect vs launch") {
                model.manualConnectCount == 1 && context.targetMonitor.isRunning
            }
            check(launchCount == 1, "launchAction invoked launch instead of connect for running target")

            // Refresh button refreshes both targetMonitor and model.
            terminateTarget(silent1)
            context.targetMonitor.refresh()
            pump(0.05)
            let silent2 = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(silent2) }
            check(!context.targetMonitor.isRunning, "monitor unexpectedly saw silent2 before Refresh press")
            model.refreshCount = 0
            waitWindow(sidebarHosting, message: "enabled Refresh button") {
                namedNativeControl(sidebarHosting, role: "AXButton",
                                 name: localization.localized("host.refreshStatus"))?.enabled == true
            }
            check(namedNativeControl(sidebarHosting, role: "AXButton",
                                     name: localization.localized("host.refreshStatus"))!.press(),
                  "Refresh button refused AX press")
            waitUntil(message: "connectionStatusCard Refresh refreshes targetMonitor and model") {
                context.targetMonitor.isRunning && model.refreshCount == 1
            }

            // Without launchActionFromHost, absent target offers Connect Game.
            terminateTarget(silent2)
            context.targetMonitor.refresh()
            pump(0.05)
            model.launchActionFromHost = nil
            model.notifyChanged()
            waitWindow(sidebarHosting, message: "Connect Game shown when onLaunch == nil") {
                namedNativeControl(sidebarHosting, role: "AXButton",
                                 name: localization.localized("host.connectGame"))?.enabled == true
            }
            let previousConnectCount = model.manualConnectCount
            check(namedNativeControl(sidebarHosting, role: "AXButton",
                                     name: localization.localized("host.connectGame"))!.press(),
                  "Connect Game refused AX press")
            waitUntil(message: "Connect Game invokes explicit connect") {
                model.manualConnectCount == previousConnectCount + 1
            }
            sidebarWindow.contentView = nil
            sidebarWindow.close()
            verifyRailConnectionActions(context, localization: localization)
        }

        // 7. TrainerManagementAction.Common, TrainerManagementCatalog & rendered TrainerManagementGroups (en & zh-CN).
        recordPhase("7.management-catalog-views")
        verifyDiagnosticControls()
        do {
            let expectedKeys: [(TrainerManagementAction.Common, String)] = [
                (.refreshStatus, "host.refreshStatus"),
                (.disableAll, "host.disableAll"),
                (.shortcuts, "host.shortcutSettings"),
                (.log, "host.viewLog"),
                (.logHistory, "host.viewLogHistory"),
                (.clearLogs, "host.clearCompletedLogs"),
                (.saveManagement, "host.saveManagement"),
            ]
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                var fired: [String] = []
                var disabledEnabled = false
                func makeCommon(_ kind: TrainerManagementAction.Common, enabled: @escaping () -> Bool = { true }) -> TrainerManagementAction {
                    TrainerManagementAction(kind, localization: localization, enabled: enabled) {
                        fired.append(kind.rawValue)
                    }
                }
                func makeCustom(_ id: String) -> TrainerManagementAction {
                    TrainerManagementAction(id: id, title: id, icon: .settings) { fired.append(id) }
                }
                for (kind, key) in expectedKeys {
                    let action = makeCommon(kind)
                    check(kind.titleKey == key && action.title == localization.localized(key),
                          "Common action \(kind) title mismatch in \(language): \(action.title) != \(localization.localized(key))")
                    check(action.icon == kind.icon,
                          "Common action \(kind) icon mismatch: \(action.icon) != \(kind.icon)")
                }
                check(TrainerManagementAction.Common.disableAll.titleKey == "host.disableAll"
                      && TrainerManagementAction.Common.disableAll.icon == TrainerSemanticIcon.Tool.disableAll,
                      "Common.disableAll lost shared host key or icon")

                let withoutOptionals = TrainerManagementCatalog(
                    titles: .init(daily: "Daily", settings: "Settings", maintenance: "Maintenance"),
                    refresh: makeCommon(.refreshStatus),
                    disableAll: makeCommon(.disableAll),
                    profiles: makeCustom("profiles"),
                    shortcuts: makeCommon(.shortcuts),
                    log: makeCommon(.log),
                    diagnostics: makeCustom("diagnostics"),
                    logHistory: makeCommon(.logHistory),
                    clearLogs: makeCommon(.clearLogs)
                )
                check(withoutOptionals.groups[0].actions.map(\.id) == ["refreshStatus", "disableAll"],
                      "daily group without optional save actions drifted: \(withoutOptionals.groups[0].actions.map(\.id))")

                let saveEditorAction = makeCustom("saveEditor")
                let saveMgmtAction = makeCommon(.saveManagement, enabled: { disabledEnabled })
                let diagnostics = TrainerManagementAction(
                    id: "diagnostics",
                    title: language == .en ? "Run Diagnostics" : "运行自检",
                    icon: TrainerSemanticIcon.Tool.diagnostics,
                    action: {}
                )
                let prepare = TrainerManagementAction(
                    id: "prepareSigning",
                    title: language == .en ? "Prepare Debug Signature" : "准备调试签名",
                    icon: .signature,
                    action: {}
                )
                let restore = TrainerManagementAction(
                    id: "restoreSigning",
                    title: language == .en ? "Restore Original Signature" : "恢复原始签名",
                    icon: .undo,
                    action: {}
                )
                let catalog = TrainerManagementCatalog(
                    titles: .init(daily: "Daily", settings: "Settings", maintenance: "Maintenance"),
                    refresh: makeCommon(.refreshStatus),
                    disableAll: makeCommon(.disableAll),
                    profiles: makeCustom("profiles"),
                    shortcuts: makeCommon(.shortcuts),
                    log: makeCommon(.log),
                    diagnostics: diagnostics,
                    logHistory: makeCommon(.logHistory),
                    clearLogs: makeCommon(.clearLogs),
                    saveEditor: saveEditorAction,
                    saveManagement: saveMgmtAction,
                    additionalMaintenance: [prepare, restore]
                )
                check(catalog.groups[0].actions.map(\.id) == ["refreshStatus", "saveEditor", "saveManagement", "disableAll"],
                      "daily group with saveEditor/saveManagement drifted: \(catalog.groups[0].actions.map(\.id))")

                // Sparse and empty optional catalogs omit empty rows/groups without fabricating slots.
                check(TrainerManagementCatalog().groups.isEmpty,
                      "empty TrainerManagementCatalog fabricated groups")
                let sparseCatalog = TrainerManagementCatalog(
                    titles: .init(localization: localization),
                    refresh: makeCommon(.refreshStatus),
                    profiles: makeCustom("profiles")
                )
                check(sparseCatalog.groups.map(\.id) == ["daily", "settings"]
                      && sparseCatalog.groups.map(\.title) == [
                          localization.localized("host.manage.daily"),
                          localization.localized("host.manage.settings"),
                      ]
                      && sparseCatalog.groups.flatMap(\.actions).map(\.id) == ["refreshStatus", "profiles"],
                      "optional TrainerManagementCatalog retained empty groups/rows or wrong default titles")

                let labels = TrainerProfileManagerLabels(localization: localization, explanation: "Module Explanation")
                check(labels.title == localization.localized("host.profile.title")
                      && labels.name == localization.localized("host.profile.name")
                      && labels.picker == localization.localized("host.profile.picker")
                      && labels.save == localization.localized("host.profile.save")
                      && labels.load == localization.localized("host.profile.load")
                      && labels.empty == localization.localized("host.profile.empty")
                      && labels.explanation == "Module Explanation", "Profile sheet chrome did not use Core defaults")
                let diagnosticLabels = TrainerDiagnosticsLabels(localization: localization, explanation: "Module Explanation")
                check(diagnosticLabels.title == localization.localized("host.diagnostics.title")
                      && diagnosticLabels.refresh == localization.localized("host.diagnostics.rerun")
                      && diagnosticLabels.export == localization.localized("host.diagnostics.export")
                      && diagnosticLabels.explanation == "Module Explanation", "Diagnostics sheet chrome did not use Core defaults")
                let standardActions = [makeCommon(.profiles), makeCommon(.diagnostics), makeCommon(.saveEditor)]
                check(standardActions.map(\.id) == ["profiles", "diagnostics", "saveEditor"]
                      && standardActions.map(\.title) == [localization.localized("host.profile.title"),
                          localization.localized("host.diagnostics.title"), localization.localized("host.saveEditor.title")],
                      "standard management action labels did not use Core")

                let contextForMenu = makeContext(LifecycleStubModule.self, model: LifecycleStubModel())
                defer { contextForMenu.session.stop() }
                let hostResolved = sparseCatalog.resolvingHostDefaults(
                    localization: localization,
                    diagnostics: contextForMenu.services.diagnostics,
                    saveManagement: saveMgmtAction
                )
                check(hostResolved.groups.map(\.id) == ["daily", "settings", "maintenance"]
                      && hostResolved.groups[0].actions.map(\.id) == ["refreshStatus", "saveManagement"]
                      && hostResolved.groups[2].actions.map(\.id) == ["log", "logHistory", "clearLogs"],
                      "Host resolution dropped or misordered optional management actions")

                // Disabled action guard inside perform().
                saveMgmtAction.perform()
                check(fired.isEmpty, "disabled TrainerManagementAction executed handler")
                disabledEnabled = true

                // The source looks when the Host says so or something it read
                // changes. Only a changed list or permission reaches a reader.
                do {
                    let ticks = PassthroughSubject<Void, Never>()
                    let dependency = ManagementDependency()
                    var allowed = ["a": true, "b": true], titles = ["a", "b"], performed: [String] = []
                    let source = TrainerManagementGroupSource(changes: ticks) {
                        [TrainerManagementGroup(id: "group", title: "Group", actions:
                            (titles + (dependency.keys.isEmpty ? [] : ["keys"])).map { id in
                                TrainerManagementAction(id: id, title: id, icon: TrainerSemanticIcon.Tool.refreshStatus,
                                                        enabled: { allowed[id] ?? (dependency.busy < 2) },
                                                        action: { performed.append(id) })
                            })]
                    }
                    func watch(_ read: () -> Void) -> () -> Bool {
                        let changed = Mutex(false)
                        withObservationTracking(read) { changed.withLock { $0 = true } }
                        return { changed.withLock { $0 } }
                    }
                    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                    let actions = source.groups[0].actions
                    let list = watch { _ = source.groups }
                    let a = watch { _ = source.availability(of: actions[0]) }, b = watch { _ = source.availability(of: actions[1]) }
                    let keys = watch { _ = source.availability(of: actions[2]) }
                    ticks.send()
                    // Another key or another request changes nothing that is shown.
                    dependency.keys.append("second")
                    dependency.busy = 1
                    settle()
                    check(!list() && !a() && !b() && !keys(), "a change that nobody shows redrew the management actions")
                    dependency.busy = 2
                    settle()
                    check(keys() && !a() && !b() && !list() && !source.availability(of: actions[2]).enabled,
                          "a dependency did not reach just the action that it refuses")
                    allowed["a"] = false
                    actions[0].perform()
                    check(performed.isEmpty, "a press used the permission that was drawn")
                    ticks.send()
                    check(a() && !b() && !list() && !source.availability(of: actions[0]).enabled,
                          "one changed permission did not reach just its own action")
                    dependency.keys = []
                    settle()
                    check(list() && source.groups[0].actions.count == 2 && !source.availability(of: actions[2]).enabled,
                          "a changed action list did not reach its reader")
                    let grown = watch { _ = source.groups }
                    titles.append("c")
                    ticks.send()
                    check(grown() && source.groups[0].actions.count == 3, "a longer action list did not reach its reader")
                }

                let mgmtWindow = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 1040, height: 420),
                    styleMask: [.titled], backing: .buffered, defer: false
                )
                mgmtWindow.isReleasedWhenClosed = false
                let mgmtHost = NSHostingView(
                    rootView: TrainerManagementGroups(
                        groups: TrainerManagementGroupSource(changes: PassthroughSubject<Void, Never>()) { catalog.groups })
                        .trainerTheme(.standard)
                        .environmentObject(localization)
                )
                mgmtWindow.contentView = mgmtHost
                mgmtWindow.orderBack(nil)

                let allActions = catalog.groups.flatMap(\.actions)
                let logIDs = ["log", "logHistory", "clearLogs"]
                let maintenance = catalog.groups.first { $0.id == "maintenance" }!
                check(maintenance.actions.filter { logIDs.contains($0.id) }.map(\.id) == logIDs
                      && logIDs.allSatisfy { maintenance.pageTargetID(for: $0) == "management.log" },
                      "log menu retired commands or lost their shared page target")
                let pageActions = allActions.filter { !logIDs.contains($0.id) }
                func node(_ id: String) -> NativeAccessibilityControl? {
                    nativeAccessibilityControls(mgmtHost).first {
                        $0.identifier == "trainer.management.\(id)"
                            && ($0.role == "AXButton" || $0.role == "AXMenuButton")
                    }
                }
                waitWindow(mgmtHost, message: "management group buttons and compact log menu rendered") {
                    pageActions.allSatisfy { node($0.id) != nil } && node("log")?.role == "AXMenuButton"
                }
                for action in pageActions {
                    let ctrl = node(action.id)!
                    check(ctrl.label == action.title && ctrl.enabled == action.isEnabled,
                          "rendered management action \(action.id) label/enabled mismatch: label=\(String(describing: ctrl.label)) expected=\(action.title)")
                }
                check(node("logHistory") == nil && node("clearLogs") == nil,
                      "low-frequency log actions are still separate page buttons")
                let maintenanceIDs = ["log", "diagnostics", "prepareSigning", "restoreSigning"]
                func maintenanceFrames() -> [NSRect] { maintenanceIDs.compactMap { node($0)?.frame } }
                func sameRow(_ first: NSRect, _ second: NSRect) -> Bool {
                    // The native Menu exposes its text's AX rect, not the
                    // entire control. Its vertical span must still overlap
                    // most of the shorter rect; separate rows are disjoint.
                    let overlap = min(first.maxY, second.maxY) - max(first.minY, second.minY)
                    return overlap > min(first.height, second.height) / 2
                }
                let wide = maintenanceFrames()
                check(wide.count == maintenanceIDs.count && wide.allSatisfy { sameRow($0, wide[0]) }
                      && zip(wide, wide.dropFirst()).allSatisfy { $0.maxX <= $1.minX },
                      "maintenance has forced rows despite ample space in \(language): \(wide)")

                mgmtWindow.setContentSize(NSSize(width: 355, height: 420))
                waitWindow(mgmtHost, message: "narrow management group reflows") {
                    let narrow = maintenanceFrames()
                    return narrow.count == maintenanceIDs.count && !sameRow(narrow.first!, narrow.last!)
                }
                let narrow = maintenanceFrames()
                check(sameRow(narrow[0], narrow[1]),
                      "narrow maintenance stacked actions that still fit together in \(language): \(narrow)")
                check(sameRow(node("refreshStatus")!.frame, node("disableAll")!.frame),
                      "frequent connection and Disable All controls no longer share the first row")
                check(zip(wide, narrow).allSatisfy { abs($0.width - $1.width) < 2 },
                      "narrow maintenance compressed button labels in \(language): \(narrow)")
                for (first, second) in zip(narrow, narrow.dropFirst()) {
                    check(sameRow(first, second) ? first.maxX <= second.minX : first.minY >= second.maxY,
                          "maintenance controls overlapped or changed order in \(language): \(narrow)")
                }

                // Exercise the actual merged native menu, not replacement model handlers.
                func popup(_ view: NSView) -> NSPopUpButton? {
                    if let popup = view as? NSPopUpButton { return popup }
                    return view.subviews.lazy.compactMap(popup).first
                }
                mgmtWindow.makeKeyAndOrderFront(nil)
                guard let logs = popup(mgmtHost), let menu = logs.menu else { fail("missing native Logs menu") }
                for kind in [TrainerManagementAction.Common.log, .logHistory, .clearLogs] {
                    let itemTitle = localization.localized(kind.titleKey)
                    var used = false
                    let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main) { notification in
                        MainActor.assumeIsolated {
                            guard let tracking = notification.object as? NSMenu else { return }
                            RunLoop.main.perform(inModes: [.eventTracking]) {
                                MainActor.assumeIsolated {
                                    defer { tracking.cancelTrackingWithoutAnimation() }
                                    guard let index = tracking.items.firstIndex(where: { $0.title == itemTitle }) else { return }
                                    tracking.performActionForItem(at: index)
                                    used = true
                                }
                            }
                        }
                    }
                    logs.performClick(nil)
                    NotificationCenter.default.removeObserver(observer)
                    check(used, "could not invoke native log menu action")
                }
                check(fired == logIDs, "log menu action routing changed: \(fired)")
                fired.removeAll()

                let mgmtSaveBtn = nativeAccessibilityControls(mgmtHost).first {
                    $0.role == "AXButton" && $0.identifier == "trainer.management.saveManagement"
                }!
                check(mgmtSaveBtn.press(), "saveManagement button refused AX press")
                waitUntil(message: "pressing saveManagement fires handler") {
                    fired == ["saveManagement"]
                }
                mgmtWindow.contentView = nil
                mgmtWindow.close()
            }
        }

        // 8. Rendered TrainerShortcutSettingsView localization & capture (en & zh-CN).
        recordPhase("8.shortcut-settings-views")
        verifyShortcutCaptureInProfiles()
        do {
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                var presented = true
                let isPresented = Binding(get: { presented }, set: { presented = $0 })
                let firstTitle = language == .en ? "Toggle God Mode" : "开启无敌"
                let secondTitle = language == .en ? "Disable All Effects" : "关闭全部效果"
                let entries = [
                    TrainerShortcutSettingsEntry(id: "first", title: firstTitle, icon: .shield, chordText: "⌃⌥1", isEditable: true),
                    TrainerShortcutSettingsEntry(id: "second", title: secondTitle, icon: .close, chordText: "⌃⌥⌫", isEditable: false),
                ]
                var assignedCalls: [(String, String)] = []
                var resetCalls = 0
                let failure: TrainerHotkeyRegistrationFailure = .registrationConflicts([
                    TrainerHotkeyRegistrationConflict(actionID: "first", chordText: "⌃⌥1", status: -9878)
                ])
                let view = TrainerShortcutSettingsView(
                    isPresented: isPresented,
                    entries: entries,
                    registrationFailure: failure,
                    resetTitle: localization.localized("host.hotkeys.resetDefaults"),
                    onReset: { resetCalls += 1 },
                    onAssign: { actionID, chord in
                        assignedCalls.append((actionID, chord.displayText))
                        return .conflict(actionID: "second")
                    }
                )
                .environmentObject(localization)
                .trainerTheme(.standard)

                let shortcutWindow = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
                    styleMask: [.titled], backing: .buffered, defer: false
                )
                shortcutWindow.isReleasedWhenClosed = false
                let shortcutHost = NSHostingView(rootView: view)
                shortcutWindow.contentView = shortcutHost
                shortcutWindow.orderBack(nil)

                let expectedTitle = localization.localized("host.shortcutSettings")
                let expectedHelp = localization.localized("host.hotkeys.help")
                let expectedDone = localization.localized("host.done")
                let expectedReset = localization.localized("host.hotkeys.resetDefaults")
                let expectedRegFailed = localization.localized(
                    "host.hotkeys.registrationFailed",
                    arguments: ["⌃⌥1 \(firstTitle) (-9878)"]
                )

                waitWindow(shortcutHost, message: "shortcut settings chrome & registration conflict in \(language)") {
                    hasAXText(expectedTitle, in: shortcutHost)
                        && !hasAXText(expectedHelp, in: shortcutHost)
                        && !hasAXText(localization.localized("host.hotkeys.sessionOnly"), in: shortcutHost)
                        && hasAXText(expectedRegFailed, in: shortcutHost)
                        && namedNativeControl(shortcutHost, role: "AXButton", name: expectedReset)?.enabled == true
                        && namedNativeControl(shortcutHost, role: "AXButton", name: expectedReset)?.help == expectedHelp
                        && namedNativeControl(shortcutHost, role: "AXButton", name: expectedDone)?.enabled == true
                        && nativeAccessibilityControls(shortcutHost).contains {
                            $0.role == "AXButton" && $0.identifier == "trainer.shortcut.capture.first"
                                && $0.help == expectedHelp
                        }
                }
                check(namedNativeControl(shortcutHost, role: "AXButton", name: expectedReset)!.press(),
                      "resetDefaults button refused AX press")
                waitUntil(message: "resetDefaults invokes onReset in \(language)") {
                    resetCalls == 1
                }

                // Enter capture mode and verify pressNew label + Done disabled.
                let captureBtn = nativeAccessibilityControls(shortcutHost).first {
                    $0.role == "AXButton" && $0.identifier == "trainer.shortcut.capture.first"
                }!
                check(captureBtn.press(), "editable shortcut capture button refused AX press")
                let expectedPressNew = localization.localized("host.hotkeys.pressNew")
                waitWindow(shortcutHost, message: "pressNew capture label & Done disabled in \(language)") {
                    hasAXText(expectedPressNew, in: shortcutHost)
                        && namedNativeControl(shortcutHost, role: "AXButton", name: expectedDone)?.enabled == false
                }

                // Send unrecognized key -> shows host.hotkeys.unrecognized.
                let badKey = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil,
                    characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: 200
                )!
                app.sendEvent(badKey)
                let expectedUnrecognized = localization.localized("host.hotkeys.unrecognized")
                waitWindow(shortcutHost, message: "unrecognized key issue in \(language)") {
                    hasAXText(expectedUnrecognized, in: shortcutHost)
                }

                // Send the reserved chord -> onAssign returns .conflict(actionID: "second") -> shows host.hotkeys.conflict.
                let chordKey = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.control, .option],
                    timestamp: 0, windowNumber: 0, context: nil,
                    characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                    isARepeat: false, keyCode: 51
                )!
                app.sendEvent(chordKey)
                let expectedConflict = localization.localized(
                    "host.hotkeys.conflict", arguments: ["⌃⌥⌫", secondTitle]
                )
                waitWindow(shortcutHost, message: "capture conflict issue in \(language)") {
                    hasAXText(expectedConflict, in: shortcutHost)
                }
                check(assignedCalls.count == 1 && assignedCalls[0].0 == "first" && assignedCalls[0].1 == "⌃⌥⌫",
                      "shortcut assign callback received wrong values: \(assignedCalls)")

                check(nativeAccessibilityControls(shortcutHost).first {
                    $0.role == "AXButton" && $0.identifier == "trainer.shortcut.capture.first"
                }?.press() == true, "shortcut recorder refused to reopen")
                waitWindow(shortcutHost, message: "capture suspends the global keys") {
                    hasAXText(expectedPressNew, in: shortcutHost) && GlobalHotkeys.isCapturingShortcut
                }
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: app)
                waitWindow(shortcutHost, message: "leaving the App releases the recorder but keeps its sheet") {
                    !GlobalHotkeys.isCapturingShortcut && !hasAXText(expectedPressNew, in: shortcutHost)
                        && namedNativeControl(shortcutHost, role: "AXButton", name: expectedDone)?.enabled == true
                }
                check(assignedCalls.count == 1, "losing App focus assigned another chord")

                shortcutWindow.contentView = nil
                shortcutWindow.close()
                pump(0.05)

                // Verify listenerInitialization failure renders localized message.
                let listenerWindow = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                    styleMask: [.titled], backing: .buffered, defer: false
                )
                listenerWindow.isReleasedWhenClosed = false
                let listenerHost = NSHostingView(
                    rootView: TrainerShortcutSettingsView(
                        isPresented: .constant(true),
                        entries: entries,
                        registrationFailure: .listenerInitialization(status: -50),
                        keysChanged: true,
                        onAssign: { _, _ in .applied }
                    )
                    .environmentObject(localization)
                    .trainerTheme(.standard)
                )
                listenerWindow.contentView = listenerHost
                listenerWindow.orderBack(nil)
                let expectedListenerFailed = localization.localized(
                    "host.hotkeys.listenerFailed", arguments: ["-50"]
                )
                waitWindow(listenerHost, message: "listenerInitialization failure in \(language)") {
                    hasAXText(expectedListenerFailed, in: listenerHost)
                        && hasAXText(localization.localized("host.hotkeys.sessionOnly"), in: listenerHost)
                }
                listenerWindow.contentView = nil
                listenerWindow.close()
                pump(0.05)

                // Capturing a key in use shows the exchanged keys of both controls.
                if language == .en {
                    let swapWindow = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                        styleMask: [.titled], backing: .buffered, defer: false
                    )
                    swapWindow.isReleasedWhenClosed = false
                    let swapHost = NSHostingView(
                        rootView: ShortcutSettingsFixture().environmentObject(localization).trainerTheme(.standard)
                    )
                    swapWindow.contentView = swapHost
                    swapWindow.orderBack(nil)
                    func shows(_ chord: String, _ id: String) -> Bool {
                        nativeAccessibilityControls(swapHost).contains {
                            $0.identifier == "trainer.shortcut.capture." + id && hasAXText(chord, in: $0.object)
                        }
                    }
                    waitWindow(swapHost, message: "default shortcuts") { shows("⌃⌥1", "first") && shows("⌃⌥2", "second") }
                    check(nativeAccessibilityControls(swapHost).first {
                        $0.role == "AXButton" && $0.identifier == "trainer.shortcut.capture.first"
                    }!.press(), "the first shortcut refused AX press")
                    waitWindow(swapHost, message: "capture of the first shortcut") { shows(expectedPressNew, "first") }
                    app.sendEvent(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [.control, .option],
                        timestamp: 0, windowNumber: 0, context: nil,
                        characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19
                    )!)
                    waitWindow(swapHost, message: "both exchanged shortcuts") { shows("⌃⌥2", "first") && shows("⌃⌥1", "second") }
                    swapWindow.contentView = nil
                    swapWindow.close()
                    pump(0.05)
                }

                // Verify ScrollView + maxHeight: 560 caps tall entry lists.
                if language == .en {
                    func findScrollViews(in view: NSView) -> [NSScrollView] {
                        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(findScrollViews)
                    }
                    let manyEntries = (0..<30).map { index in
                        TrainerShortcutSettingsEntry(
                            id: "entry.\(index)", title: "Action \(index)", icon: .spark,
                            chordText: "⌃⌥\(index)", isEditable: true
                        )
                    }
                    let tallWindow = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 620, height: 800),
                        styleMask: [.titled], backing: .buffered, defer: false
                    )
                    tallWindow.isReleasedWhenClosed = false
                    let tallHost = NSHostingView(
                        rootView: TrainerShortcutSettingsView(
                            isPresented: .constant(true),
                            entries: manyEntries,
                            onAssign: { _, _ in .applied }
                        )
                        .environmentObject(localization)
                        .trainerTheme(.standard)
                    )
                    tallWindow.contentView = tallHost
                    tallWindow.orderBack(nil)
                    waitWindow(tallHost, message: "shortcut settings ScrollView caps tall list") {
                        guard let scroll = findScrollViews(in: tallHost).first else { return false }
                        let docHeight = scroll.documentView?.frame.height ?? 0
                        return scroll.frame.height > 100 && docHeight > scroll.frame.height
                    }
                    let scroll = findScrollViews(in: tallHost).first!
                    check(scroll.frame.height <= 562,
                          "shortcut settings ScrollView exceeded maxHeight 560: \(scroll.frame.height)")
                    tallWindow.contentView = nil
                    tallWindow.close()
                    pump(0.05)
                }

                verifyProfileManager(localization)
                pump(0.05)
            }
        }

        // 9. Context trust-gate wiring: discovery and exit invalidate observation
        // without releasing an unknown outcome; only a new process
        // releases the trust gate.
        recordPhase("9.context-trust-gate")
        do {
            let model = LifecycleStubModel()
            let context = makeContext(LifecycleStubModule.self, model: model)
            defer { context.session.stop() }
            check(!context.targetMonitor.isRunning, "trust-gate check requires absent target initially")

            func sendOutcomeUnknown() {
                var done: Bool?
                context.session.send("unknown-reply", operation: "unknown", announceSuccess: false, completion: { done = $0 })
                waitUntil(message: "unknown-reply settles") { done != nil }
                check(done == false && context.backendStatus.requiresTargetRestart && context.backendStatus.unresolvedOutcome != nil,
                      "unknown-reply did not lock Context trust gate: \(context.backendStatus)")
            }

            func sendRuntimeRequest(_ command: String) -> (completed: Bool, failure: BackendFailure?) {
                var done: Bool?
                var capturedFailure: BackendFailure?
                context.session.send(command, operation: command, announceSuccess: false,
                                     failed: { capturedFailure = $0 }, completion: { done = $0 })
                waitUntil(message: "\(command) request settles") { done != nil }
                return (done!, capturedFailure)
            }

            sendOutcomeUnknown()
            let beforeDiscovery = sendRuntimeRequest("blocked-before-discovery")
            check(!beforeDiscovery.completed && beforeDiscovery.failure?.presentation == "host.backend.error.targetRestartRequired",
                  "runtime request was not blocked before discovery")

            // Mere discovery (running=false -> true, launchGeneration=0, no prior PID) must not release the gate.
            let discovered = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(discovered) }
            context.targetMonitor.refresh()
            pump(0.05)
            check(context.targetMonitor.isRunning && context.targetMonitor.launchGeneration == 0,
                  "fixture did not discover target without launch")
            check(context.backendStatus.requiresTargetRestart && context.backendStatus.unresolvedOutcome != nil,
                  "target discovery through Context released unknown-outcome trust gate: \(context.backendStatus)")
            let afterDiscovery = sendRuntimeRequest("blocked-after-discovery")
            check(!afterDiscovery.completed && afterDiscovery.failure?.presentation == "host.backend.error.targetRestartRequired",
                  "runtime request bypassed trust gate after target discovery")

            // Target exit (running=true -> false, processIdentifier=nil) must not release the gate.
            terminateTarget(discovered)
            context.targetMonitor.refresh()
            pump(0.05)
            check(!context.targetMonitor.isRunning && context.backendStatus.requiresTargetRestart,
                  "target exit through Context released unknown-outcome trust gate")

            // Replacement PID discovered (lastKnownTargetProcessIdentifier != newPID) releases the gate.
            let replacement = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(replacement) }
            context.targetMonitor.refresh()
            pump(0.05)
            check(!context.backendStatus.requiresTargetRestart && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "replacement PID through Context did not release trust gate: \(context.backendStatus)")
            let afterReplacement = sendRuntimeRequest("allowed-after-replacement")
            check(afterReplacement.completed && afterReplacement.failure == nil,
                  "runtime request failed after replacement PID released trust gate")

            // macOS can list a game seconds before it reports the launch. The late report is about
            // the same process, so it must not release the gate.
            sendOutcomeUnknown()
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: replacement.processIdentifier)
            check(context.targetMonitor.launchGeneration == 1 && context.backendStatus.requiresTargetRestart
                      && context.backendStatus.unresolvedOutcome != nil,
                  "a late launch report of the locked process released trust gate: \(context.backendStatus)")
            let afterLateReport = sendRuntimeRequest("blocked-after-late-launch-report")
            check(!afterLateReport.completed && afterLateReport.failure?.presentation == "host.backend.error.targetRestartRequired",
                  "a write reached the locked process after its late launch report")

            // A launch report of another process releases the gate.
            terminateTarget(replacement)
            let relaunched = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(relaunched) }
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: relaunched.processIdentifier)
            check(!context.backendStatus.requiresTargetRestart && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "definitive launch through Context did not release trust gate: \(context.backendStatus)")
            let afterLaunch = sendRuntimeRequest("allowed-after-launch")
            check(afterLaunch.completed && afterLaunch.failure == nil,
                  "runtime request failed after definitive launch released trust gate")

            // A new worker that proves the lost request releases the gate too.
            // The module then reads its state again: an earlier read may say restart.
            sendOutcomeUnknown()
            let refreshes = model.refreshCount
            context.restartBackend()
            waitUntil(message: "proven outcome refreshes the module") { model.refreshCount > refreshes }
            check(model.refreshCount == refreshes + 1 && !context.backendStatus.requiresTargetRestart
                      && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "proven outcome did not refresh the module once: \(context.backendStatus)")
        }
        do {
            let context = makeContext(LifecycleStubModule.self, model: LifecycleStubModel())
            defer { context.session.stop() }
            func loseReply() -> () -> Bool {
                var done: Bool?
                context.session.send("unknown-reply", operation: "unknown", announceSuccess: false, completion: { done = $0 })
                return { done != nil }
            }
            // A lock from before any game was seen ends when a game launches, even if macOS lists it first.
            waitUntil(message: "reply lost before the game", loseReply())
            check(context.backendStatus.requiresTargetRestart, "a reply lost before the game did not lock")
            let started = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(started) }
            context.targetMonitor.refresh()
            check(context.targetMonitor.isRunning && context.backendStatus.requiresTargetRestart, "discovery released trust gate")
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: started.processIdentifier)
            check(!context.backendStatus.requiresTargetRestart, "a game that started after the lock stayed locked")
            // The report can also arrive while a request to the listed process is still running.
            let settled = loseReply()
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: started.processIdentifier)
            waitUntil(message: "reply lost across the late launch report", settled)
            check(context.backendStatus.requiresTargetRestart, "a late launch report hid a lost reply of the running process")
        }
        // Two running copies of a game must keep an existing restart lock for as long as the locked process lives.
        recordPhase("9b.multi-copy-restart-lock")
        do {
            var observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 0, processIdentifier: 100, runningProcessIdentifiers: [100]
            )
            let monitor = TrainerTargetProcessMonitor { observed }
            let context = makeContext(LifecycleStubModule.self, model: LifecycleStubModel(), targetMonitor: monitor)
            defer { context.session.stop() }
            func lock(_ tag: String) {
                var done: Bool?
                context.session.send("unknown-reply", operation: tag, announceSuccess: false, completion: { done = $0 })
                waitUntil(message: "\(tag) settles") { done != nil }
                check(done == false && context.backendStatus.requiresTargetRestart, "\(tag) did not hold restart lock")
            }
            lock("lock-pid-100")

            // (a) Second copy launches while PID 100 still lives -> lock stays held.
            observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 1, processIdentifier: 200, runningProcessIdentifiers: [100, 200]
            )
            monitor.refresh()
            check(context.backendStatus.requiresTargetRestart,
                  "launching a second game copy released PID 100's restart lock")

            // (b) Second copy exits while PID 100 remains -> lock stays held.
            observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 1, processIdentifier: 100, runningProcessIdentifiers: [100]
            )
            monitor.refresh()
            check(context.backendStatus.requiresTargetRestart,
                  "exiting the second copy released PID 100's restart lock")

            // (c) Second copy runs again, then locked PID 100 exits leaving [200] -> lock releases.
            observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 2, processIdentifier: 200, runningProcessIdentifiers: [100, 200]
            )
            monitor.refresh()
            check(context.backendStatus.requiresTargetRestart,
                  "second copy launch released still-running PID 100 lock")
            observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 2, processIdentifier: 200, runningProcessIdentifiers: [200]
            )
            monitor.refresh()
            check(!context.backendStatus.requiresTargetRestart && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "closing locked PID 100 while PID 200 remained failed to release restart lock")

            // (d) Lock PID 200, exit all ([]), then launch PID 300 ([300]) -> lock releases only on PID 300.
            lock("lock-pid-200")
            observed = TrainerTargetObservation(isRunning: false, launchGeneration: 2, processIdentifier: nil,
                                                runningProcessIdentifiers: [])
            monitor.refresh()
            check(context.backendStatus.requiresTargetRestart, "empty process list released PID 200 lock before relaunch")
            observed = TrainerTargetObservation(
                isRunning: true, launchGeneration: 3, processIdentifier: 300, runningProcessIdentifiers: [300]
            )
            monitor.refresh()
            check(!context.backendStatus.requiresTargetRestart && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "launching PID 300 after PID 200 exited did not release lock")
        }
        do {
            // Real kernel discovery with two spawned processes.
            let first = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(first) }
            let context = makeContext(LifecycleStubModule.self, model: LifecycleStubModel())
            defer { context.session.stop() }
            waitUntil(message: "real monitor discovers first copy") {
                context.targetMonitor.targetObservation.runningProcessIdentifiers.contains(first.processIdentifier)
            }
            var locked: Bool?
            context.session.send("unknown-reply", operation: "lock-real-first", announceSuccess: false,
                                 completion: { locked = $0 })
            waitUntil(message: "real lock settles") { locked != nil }
            check(locked == false && context.backendStatus.requiresTargetRestart, "real first copy did not lock")

            let second = try spawnTargetProcess(at: targetURL)
            defer { terminateTarget(second) }
            postWorkspace(NSWorkspace.didLaunchApplicationNotification, pid: second.processIdentifier)
            check(context.targetMonitor.targetObservation.runningProcessIdentifiers
                      .isSuperset(of: [first.processIdentifier, second.processIdentifier]),
                  "real monitor lost first copy when second launched")
            check(context.backendStatus.requiresTargetRestart,
                  "real monitor released lock while first copy was still alive")

            terminateTarget(first)
            context.targetMonitor.refresh()
            check(!context.backendStatus.requiresTargetRestart && context.backendStatus.errorCode == nil && context.backendStatus.unresolvedOutcome == nil,
                  "real monitor kept lock after locked first copy exited")
        }

        recordPhase("complete")
        print("core_host_lifecycle_macos_ok")
    }
}
