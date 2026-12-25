import Foundation
import SwiftUI
import TrainerCore

/// Observation tracks each stored property a view reads, so a change redraws
/// only the views that read it. The Host tracks only the `TrainerHostModel`
/// requirements. Mark bookkeeping that no view shows `@ObservationIgnored`.
@Observable
final class ReferenceFixtureModel: TrainerHostModel {
    private(set) var connected = false
    /// What the backend last reported.
    private(set) var enabled = false
    private(set) var active = false
    private(set) var percentObservations: [ReferencePercent: Double] = [:]
    private(set) var gold: Int?

    func percentUnavailableReason(_ field: ReferencePercent) -> TrainerTextToken? {
        guard percentObservations[field] != nil else {
            return TrainerTextToken(key: "referenceFixture.error.notConnected")
        }
        return unavailableReason(field.command)
    }

    private enum MetricEdit {
        case gold(Int)
        case percent(ReferencePercent, Double)
    }

    func canKeepPercentDraft(_ field: ReferencePercent) -> Bool {
        metricRefresh != nil && percentObservations[field] != nil
            && backendStatus.admissionIssue(for: field.command, connected: connected) == nil
    }

    func editPercent(_ field: ReferencePercent, encoded: Double, generation: UInt64) {
        guard generation == editGeneration, let previous = percentObservations[field], previous != encoded else { return }
        if let metricRefresh, canKeepPercentDraft(field) {
            metricRefresh.hold(.percent(field, encoded), generation: generation)
        } else if percentUnavailableReason(field) == nil {
            setPercent(field, encoded)
        }
    }

    private func setPercent(_ field: ReferencePercent, _ encoded: Double) {
        guard percentObservations[field] != encoded else { return }
        send(.percent(field, encoded), operation: field.definition.label.rawKey, announceSuccess: false)
    }

    private var metricRefresh: TrainerRefreshEdit<MetricEdit>?
    private(set) var editGeneration: UInt64 = 0
    /// Queued toggles; each request settles only its own entry.
    private var pendingFeature: TrainerDesiredIntents<Bool>?
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var profileShortcutWarning: TrainerTextToken?
    private(set) var sampleIssueArgument: String?
    /// The session's status, copied so that only views showing busy state or
    /// errors redraw when it changes.
    private(set) var backendStatus: TrainerBackendStatus
    var searchQuery = ""
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false

    private let saveRecovery = TrainerSaveRecoveryState()
    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    private var shortcuts: ReferenceFixtureShortcutStore
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.shortcutRegistrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }

    private var backendSession: TrainerBackendSession { services.session }
    func makeSaveEditorWindow(snapshotID: String? = nil) -> TrainerToolWindowContent {
        TrainerSaveEditorModel.makeWindow(
            session: backendSession,
            snapshotID: snapshotID,
            repairState: saveRecovery,
            titleKey: "host.saveEditor.title"
        )
    }

    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var backendAvailable: Bool { backendStatus.backendAvailable }
    var busy: Bool { backendStatus.busy }
    var canUseBackend: Bool { saveEditorUnavailableKey == nil }

    var saveEditorUnavailableKey: String? {
        if !backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        return nil
    }

    // Language-neutral tokens resolved against the Host / module presentation layer.
    var connectionStatus: TrainerConnectionStatus { connected ? .connected : .disconnected }
    var connectionDetailText: TrainerTextToken { TrainerTextToken(key: "host.gameLibrary") }
    var hostActionsEnabled: Bool { backendActionUnavailableKey == nil }
    var canAcceptRuntimeAction: Bool { !backendStatus.blocksFollowingAction && !backendStatus.requiresTargetRestart }

    var backendActionUnavailableKey: String? {
        if !backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        if busy { return "referenceFixture.action.backendBusy" }
        return nil
    }

    /// Core answers from the command contract for the backend, target
    /// ownership and an unknown outcome. The module adds its own request lane.
    /// A control, its shortcut and its search result all read this.
    func unavailableReason(_ command: ReferenceFixtureCommand) -> TrainerTextToken? {
        backendStatus.admissionIssue(for: command, connected: connected)
            ?? (backendStatus.blocksFollowingAction ? TrainerTextToken(key: "referenceFixture.action.backendBusy") : nil)
    }

    /// A desired edit queues behind requests in flight, so only Core's answer
    /// holds it back.
    var featureUnavailableReason: TrainerTextToken? {
        backendStatus.admissionIssue(for: ReferenceFixtureCommand.SampleFeature.command, connected: connected)
    }

    /// The newest queued value, else what the backend reported.
    var featureEnabled: Bool { pendingFeature?.visible ?? enabled }

    var hostCurrentIssues: [TrainerCurrentIssue] {
        guard let sampleIssueArgument else { return [] }
        return [
            TrainerCurrentIssue(
                id: "referenceFixture.sampleIssue",
                text: TrainerTextToken(key: "referenceFixture.issue.sample", arguments: [sampleIssueArgument])
            ),
        ]
    }

    init(services: TrainerModuleServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.shortcuts = ReferenceFixtureShortcutStore(defaults: defaults)
        backendStatus = services.backendStatus
        statusObserver = services.session.observeStatus { [weak self] _, current in
            self?.backendStatus = current
        }
        installShortcuts()
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard !connected, hostActionsEnabled else { return }
        send(.connect, operation: "host.connectGame")
    }

    func disconnectFromHost() {
        guard connected, hostActionsEnabled else { return }
        send(.disconnect, operation: "host.disconnectGame")
    }

    func backendDidStart() { refreshFromHost() }

    func hostDidBecomeActive() {
        if connected && !busy { refreshStatus(interaction: .observation) }
    }

    func refreshFromHost() { refreshStatus(interaction: .barrier) }

    private func refreshStatus(interaction: TrainerRequestInteraction) {
        let refresh = TrainerRefreshEdit<MetricEdit>()
        send(.status, operation: "host.refreshStatus", interaction: interaction, announceSuccess: false, started: { [weak self] in
            self?.metricRefresh = refresh
        }, reply: { [weak self] reply in
            guard let self, self.metricRefresh === refresh else { return }
            refresh.finish(reply, generation: self.editGeneration, services: self.services) { value, result in
                switch value {
                case let .gold(amount):
                    guard result["connected"] as? Bool == true, result["gold"] as? Int != nil,
                          self.goldUnavailableReason == nil else { return false }
                    self.setGold(amount, generation: self.editGeneration)
                case let .percent(field, amount):
                    guard result[field.definition.id] as? Double != nil,
                          self.percentUnavailableReason(field) == nil else { return false }
                    self.setPercent(field, amount)
                }
                return true
            }
        }, completion: { [weak self] _ in
            if self?.metricRefresh === refresh { self?.metricRefresh = nil }
        })
    }

    var goldUnavailableReason: TrainerTextToken? {
        guard connected, gold != nil else { return TrainerTextToken(key: "referenceFixture.error.notConnected") }
        return unavailableReason(ReferenceFixtureCommand.Gold.command)
    }

    var canKeepGoldDraft: Bool {
        connected && gold != nil && metricRefresh != nil
            && backendStatus.admissionIssue(for: ReferenceFixtureCommand.Gold.command, connected: true) == nil
    }

    func commitGoldEdit(_ value: Int, generation: UInt64) {
        guard generation == editGeneration, value != gold else { return }
        if let metricRefresh, canKeepGoldDraft {
            metricRefresh.hold(.gold(value), generation: generation)
        } else {
            setGold(value, generation: generation)
        }
    }

    func setGold(_ value: Int, generation: UInt64) {
        guard editGeneration == generation, goldUnavailableReason == nil,
              ReferenceFixtureCommand.Gold.bounds.contains(value), value != gold else { return }
        send(.setGold(value), operation: ReferenceFixtureCheats.gold.label.rawKey, announceSuccess: false)
    }

    func setEnabled(_ value: Bool, completion: ((Bool) -> Void)? = nil) {
        // Queue first: a request refused before it is sent settles here too.
        let id = TrainerDesiredIntents.enqueue(value, in: &pendingFeature, acknowledged: enabled)
        send(
            .setEnabled(value),
            operation: value ? "host.feature.enable" : "host.feature.disable",
            completion: { [weak self] success in
                defer { completion?(success) }
                // The reply has been applied; only this request's entry retires.
                if let self { TrainerDesiredIntents.settle(id, in: &self.pendingFeature) }
            }
        )
    }

    /// The fixture applies an acknowledged intent immediately while connected.
    func featurePresentation(_ cheat: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        let supported = cheat.id == ReferenceFixtureCheats.sampleFeature.id
        return TrainerFeaturePresentation(
            acknowledged: enabled,
            pending: pendingFeature,
            supported: supported,
            connected: connected,
            observedActive: active,
            canActivate: connected,
            unavailableReason: featureUnavailableReason
        )
    }

    func toggle(_ cheat: TrainerCheatDefinition) {
        guard cheat.id == ReferenceFixtureCheats.sampleFeature.id else { return }
        setEnabled(!featureEnabled)
    }

    func disableAll() { disableAll(completion: nil) }

    func disableAll(completion: ((Bool) -> Void)?) {
        guard unavailableReason(.disableAll) == nil else { return }
        send(.disableAll, operation: "host.disableAll", completion: completion)
    }

    func listProfiles() {
        send(.listProfiles, operation: "host.profile.title", announceSuccess: false)
    }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        send(
            .saveProfile(name: name, shortcuts: shortcuts.payload()),
            operation: "host.profile.save",
            completion: completion
        )
    }

    func loadProfile(_ name: String) {
        guard unavailableReason(.loadProfile) == nil else { return }
        profileShortcutWarning = nil
        editGeneration &+= 1
        send(.loadProfile(name: name), operation: "host.profile.load")
    }

    func deleteProfile(_ name: String) {
        send(.deleteProfile(name: name), operation: "host.delete")
    }

    func clearProfileShortcutWarning() {
        profileShortcutWarning = nil
    }

    func runDiagnostics() {
        send(.diagnostics, operation: "host.diagnostics.title", announceSuccess: false)
    }

    func openDiagnostics() {
        guard hostActionsEnabled else { return }
        diagnosticsPresented = true
        runDiagnostics()
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(
            .diagnostics,
            operation: "host.diagnostics.export",
            announceSuccess: false,
            reply: { [weak self] reply in
                self?.services.exportDiagnosticReply(reply,
                                                     saveHandler: saveHandler)
            }
        )
    }

    func reportSampleFeedback(argument: String, tone: TrainerFeedbackTone = .warning) {
        sampleIssueArgument = argument
        services.feedback.syncCurrentIssues()
        services.feedback.present("referenceFixture.issue.sample", arguments: [argument], tone: tone)
    }

    func clearSampleFeedback() {
        sampleIssueArgument = nil
        services.feedback.syncCurrentIssues()
        services.feedback.clearNotice()
    }

    func shortcutText(_ action: ReferenceFixtureShortcutAction) -> String {
        shortcuts.chord(action).displayText
    }

    @discardableResult
    func setShortcut(_ action: ReferenceFixtureShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcuts.set(action, chord: chord) {
        case .applied:
            installShortcuts()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    func resetShortcuts() {
        guard shortcuts.reset() else { return }
        installShortcuts()
    }

    var shortcutEditingUnavailableKey: String? {
        shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    private func installShortcuts() {
        hotkeys.register(
            ReferenceFixtureShortcutStore.orderedActions.map {
                HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
            }
        )
    }

    private func performShortcut(_ rawValue: String) {
        guard !shortcutSettingsPresented, let action = ReferenceFixtureShortcutAction(rawValue: rawValue) else {
            return
        }
        let reason = action == .toggleFeature ? featureUnavailableReason : unavailableReason(.disableAll)
        guard services.admitShortcut(rawValue, unavailable: reason) else { return }
        switch action {
        case .toggleFeature:
            setEnabled(!featureEnabled, completion: services.shortcutCompletion(connected ? .completed : .deferred))
        case .disableAll:
            disableAll(completion: services.shortcutCompletion())
        }
    }

    func send(
        _ request: ReferenceFixtureRequest,
        operation: String,
        interaction: TrainerRequestInteraction = .barrier,
        announceSuccess: Bool = true,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        backendSession.send(
            request.command,
            connected: connected,
            params: request.params,
            operation: operation,
            interaction: interaction,
            announceSuccess: announceSuccess,
            started: started,
            reply: reply,
            completion: completion
        )
    }

    /// The rejected reply described an earlier target. Read the state again
    /// under the current one rather than keep showing what it replaced.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        applyProfileMetadata(payload)
        refreshFromHost()
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        guard let command = BackendManagementCommand(rawValue: reply.command), let payload = reply.result else { return false }
        switch command {
        case .manageNewerProfile: return false
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile:
            guard let profile = reply.decodeManagementResult(BackendProfileInventory.self) else { return false }
            // Inventory/shortcuts survive a stale target observation.
            profiles = profile.profiles.map {
                TrainerProfileEntry(id: $0.id.isEmpty ? $0.name : $0.id, name: $0.name, updatedAt: $0.updatedAt,
                                    newerSchemaVersion: $0.newerSchemaVersion, newerPayloadVersion: $0.newerPayloadVersion)
            }
            applyProfileShortcuts(payload)
        case .diagnostics:
            guard let report = reply.decodeManagementResult(BackendDiagnosticSummary.Nested.self) else { return false }
            if reply.isForCurrentTarget {
                diagnostics = report.diagnostics.checks.compactMap(TrainerDiagnosticCheck.init(wire:))
            }
        }
        if reply.isForCurrentTarget { applyBackendObservation(payload) }
        else { refreshFromHost() }
        return true
    }

    private func applyProfileMetadata(_ payload: [String: Any]) {
        if let rows = payload["profiles"],
           let data = try? JSONSerialization.data(withJSONObject: rows),
           let decoded = try? JSONDecoder().decode([TrainerProfileEntry].self, from: data)
        {
            profiles = decoded
        }
        applyProfileShortcuts(payload)
    }

    private func applyProfileShortcuts(_ payload: [String: Any]) {
        if let profileShortcuts = payload["shortcuts"] as? [String: Any] {
            switch shortcuts.applyProfile(profileShortcuts) {
            case .applied:
                profileShortcutWarning = nil
                installShortcuts()
            case .unsupportedLayoutVersion(let version):
                profileShortcutWarning = TrainerTextToken(
                    key: "referenceFixture.error.profileShortcutLayoutUnsupported",
                    arguments: [String(version)]
                )
            case .invalidLayoutVersion:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
            case .storageUnavailable:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
            }
        }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyProfileMetadata(payload)
        if let report = payload["diagnostics"] as? [String: Any],
           let checks = report["checks"] as? [[String: Any]]
        {
            diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
        }
        applyBackendObservation(payload)
    }

    private func applyBackendObservation(_ payload: [String: Any]) {
        if let connected = payload["connected"] as? Bool {
            if connected != self.connected {
                percentObservations.removeAll()
                editGeneration &+= 1
                gold = nil
            }
            self.connected = connected
        }
        for field in ReferencePercent.allCases {
            if let value = payload[field.definition.id] as? Double { percentObservations[field] = value }
        }
        if connected, let gold = payload["gold"] as? Int { self.gold = gold }
        if let active = payload["active"] as? Bool { self.active = connected && active }
        if !connected { active = false }
        if let enabled = payload["enabled"] as? Bool {
            self.enabled = enabled
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        percentObservations.removeAll()
        editGeneration &+= 1
        gold = nil
        diagnostics = []
    }

    func backendDidStop() {
        percentObservations.removeAll()
        editGeneration &+= 1
        gold = nil
        diagnostics = []
        connected = false
        enabled = false
        active = false
        // The requests the stopped backend held are gone.
        pendingFeature = nil
    }
}
