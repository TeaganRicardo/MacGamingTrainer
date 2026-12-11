import Foundation
import Observation
import TrainerCore

/// Observation tracks each stored property a view reads, so a change redraws
/// only the views that read it. The Host tracks only the `TrainerHostModel`
/// requirements. Mark bookkeeping that no view shows `@ObservationIgnored`.
///
/// The module cannot connect to Dead Cells yet. Its connection mode is
/// offline-only, so the Host shows no Connect or Launch button and never
/// connects on its own. No game value is ever observed; only the player's
/// desired settings (Infinite Health, Game Speed) can change.
@Observable
final class DeadCellsModel: TrainerHostModel {
    let connected = false
    /// What the backend last reported.
    private(set) var infiniteHealth = false
    private(set) var acknowledgedGameSpeed = DeadCellsGameSpeed.defaultValue
    /// Queued desired edits; each request settles only its own entry.
    private var pendingInfiniteHealth: TrainerDesiredIntents<Bool>?
    private var pendingGameSpeed: TrainerDesiredIntents<Double>?
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var profileShortcutWarning: TrainerTextToken?
    /// The session's status for views that show busy state or errors.
    private(set) var backendStatus: TrainerBackendStatus
    /// The admission part of the status, which controls read so that request
    /// churn does not redraw them.
    private(set) var admission: TrainerBackendAdmission
    var searchQuery = ""
    var numericControlsExpanded = false
    var equipmentSearch = ""
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false

    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    private var shortcuts: DeadCellsShortcutStore
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.shortcutRegistrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }

    private var backendSession: TrainerBackendSession { services.session }
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var busy: Bool { backendStatus.busy }

    // Language-neutral tokens resolved against the Host / module presentation layer.
    var statusTitle: TrainerTextToken { TrainerTextToken(key: "host.disconnected") }
    var connectionDetailText: TrainerTextToken { TrainerTextToken(key: "deadcells.status.connectionUnavailable") }
    var connectionMode: TrainerHostConnectionMode { .offlineOnly }
    var hostActionsEnabled: Bool { backendActionUnavailableKey == nil }
    var canAcceptRuntimeAction: Bool { !busy && !backendStatus.requiresTargetRestart }

    var backendActionUnavailableKey: String? {
        if !backendStatus.backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        if busy { return "deadcells.status.backendBusy" }
        return nil
    }

    /// Core answers from the command contract for the backend, target
    /// ownership and an unknown outcome. The module adds its own request lane.
    /// A control, its shortcut and its search result all read this.
    func unavailableReason(_ command: DeadCellsCommand) -> TrainerTextToken? {
        admission.issue(for: command, connected: connected)
            ?? (busy ? TrainerTextToken(key: "deadcells.status.backendBusy") : nil)
    }

    /// A desired edit queues behind requests in flight, so only Core's answer
    /// holds it back.
    var desiredUnavailableReason: TrainerTextToken? {
        admission.issue(for: DeadCellsCommand.setDesired, connected: connected)
    }

    /// Health, Cells and Gold are read from the game, which the module cannot
    /// reach, so they are never observed. Their cards, locks and search
    /// results all give this reason.
    let liveValueUnavailableReason = TrainerTextToken(key: "deadcells.status.connectionUnavailable")

    /// The newest queued value, else what the backend reported.
    var infiniteHealthEnabled: Bool { pendingInfiniteHealth?.visible ?? infiniteHealth }
    var gameSpeed: Double { pendingGameSpeed?.visible ?? acknowledgedGameSpeed }

    init(services: TrainerModuleServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.shortcuts = DeadCellsShortcutStore(defaults: defaults)
        backendStatus = services.backendStatus
        admission = services.backendStatus.admission
        statusObserver = services.session.observeStatus { [weak self] _, current in
            guard let self else { return }
            self.backendStatus = current
            if self.admission != current.admission { self.admission = current.admission }
        }
        installShortcuts()
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    /// The Host never asks an offline-only module to connect or disconnect.
    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}

    func backendDidStart() { refreshFromHost() }

    func refreshFromHost() {
        send(.status, operation: "host.refreshStatus", announceSuccess: false)
    }

    // MARK: Desired settings

    func setInfiniteHealth(_ value: Bool) {
        // Queue first: a request refused before it is sent settles here too.
        let entry = TrainerDesiredIntents<Bool>.Entry(id: UUID(), value: value)
        var intents = pendingInfiniteHealth ?? .init(acknowledged: infiniteHealth)
        intents.enqueue(entry)
        pendingInfiniteHealth = intents
        send(
            .setInfiniteHealth(value),
            operation: value ? "host.feature.enable" : "host.feature.disable",
            completion: { [weak self] _ in
                // The reply has been applied; only this request's entry retires.
                guard let self, var intents = self.pendingInfiniteHealth, intents.settle(entry.id) else { return }
                self.pendingInfiniteHealth = intents.pending.isEmpty ? nil : intents
            }
        )
    }

    @discardableResult
    func setGameSpeed(_ rawValue: Double, completion: ((Bool) -> Void)? = nil) -> Bool {
        let value = DeadCellsGameSpeed.normalized(rawValue)
        guard desiredUnavailableReason == nil, DeadCellsGameSpeed.range.contains(value),
              abs(gameSpeed - value) >= 0.0001 else { return false }
        let entry = TrainerDesiredIntents<Double>.Entry(id: UUID(), value: value)
        var intents = pendingGameSpeed ?? .init(acknowledged: acknowledgedGameSpeed)
        intents.enqueue(entry)
        pendingGameSpeed = intents
        send(
            .setGameSpeed(value),
            operation: "deadcells.status.updatingGameSpeed",
            announceSuccess: false,
            completion: { [weak self] success in
                if let self, var intents = self.pendingGameSpeed, intents.settle(entry.id) {
                    self.pendingGameSpeed = intents.pending.isEmpty ? nil : intents
                }
                completion?(success)
            }
        )
        return true
    }

    /// Validates a finished Game Speed field edit once; no keystroke commits.
    func gameSpeedCompletion(
        _ completion: TrainerTextField.Completion,
        localization: TrainerLocalizationStore
    ) -> String {
        guard completion.changed else { return completion.text }
        let current = DeadCellsGameSpeed.text(gameSpeed)
        if let reason = desiredUnavailableReason {
            return completion.rejected(message: localization.string(reason), restoring: current)
        }
        let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, DeadCellsGameSpeed.range.contains(value) else {
            return completion.rejected(message: localization.string("deadcells.error.gameSpeedRange"), restoring: current)
        }
        let normalized = DeadCellsGameSpeed.normalized(value)
        setGameSpeed(normalized)
        return DeadCellsGameSpeed.text(normalized)
    }

    func featurePresentation(_ cheat: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        let supported = cheat.id == DeadCellsCheats.infiniteHealth.id
        let unavailableReason = desiredUnavailableReason
        return TrainerFeaturePresentation(
            enabled: supported && infiniteHealthEnabled,
            supported: supported,
            connected: connected,
            active: false,
            dormant: false,
            activationPending: supported && pendingInfiniteHealth != nil,
            canActivate: connected,
            canEditDesired: unavailableReason == nil,
            unavailableReason: unavailableReason
        )
    }

    /// A planned function is not supported yet: its row cannot be used and
    /// gives its reason, the same as its search result.
    func plannedPresentation(_ function: DeadCellsPlannedFunction) -> TrainerFeaturePresentation {
        TrainerFeaturePresentation(
            enabled: false,
            supported: false,
            connected: connected,
            active: false,
            dormant: false,
            activationPending: false,
            canActivate: false,
            canEditDesired: false,
            unavailableReason: function.reason
        )
    }

    func toggle(_ cheat: TrainerCheatDefinition) {
        guard cheat.id == DeadCellsCheats.infiniteHealth.id else { return }
        setInfiniteHealth(!infiniteHealthEnabled)
    }

    func disableAll() {
        guard unavailableReason(.disableAll) == nil else { return }
        send(.disableAll, operation: "host.disableAll")
    }

    // MARK: Profiles and diagnostics

    func listProfiles() {
        send(.listProfiles, operation: "deadcells.manage.profiles", announceSuccess: false)
    }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        send(
            .saveProfile(name: name, shortcuts: shortcuts.payload()),
            operation: "deadcells.profile.saveCurrent",
            completion: completion
        )
    }

    func loadProfile(_ name: String) {
        guard unavailableReason(.loadProfile) == nil else { return }
        profileShortcutWarning = nil
        send(.loadProfile(name: name), operation: "deadcells.profile.load")
    }

    func deleteProfile(_ name: String) {
        send(.deleteProfile(name: name), operation: "host.delete")
    }

    func clearProfileShortcutWarning() {
        profileShortcutWarning = nil
    }

    func runDiagnostics() {
        send(.diagnostics, operation: "deadcells.manage.diagnostics", announceSuccess: false)
    }

    func openDiagnostics() {
        guard hostActionsEnabled else { return }
        diagnosticsPresented = true
        runDiagnostics()
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(
            .diagnostics,
            operation: "deadcells.diagnostics.export",
            announceSuccess: false,
            reply: { [weak self] reply in
                self?.services.exportDiagnosticReply(reply, report: { $0["diagnostics"] as? [String: Any] },
                                                     saveHandler: saveHandler)
            }
        )
    }

    private(set) var workshopExportBusy = false
    private(set) var workshopExportReceipt: URL?
    private(set) var workshopExportFailure: TrainerTextToken?

    func exportWorkshop(source: URL, destination: URL, health: Double) {
        guard !workshopExportBusy else { return }
        workshopExportBusy = true
        workshopExportReceipt = nil
        workshopExportFailure = nil
        send(.exportWorkshop(source: source, destination: destination, changes: ["health": health]),
             operation: "deadcells.workshop.title", announceSuccess: false,
             reply: { [weak self] reply in
                if reply.success, let folder = reply.result?["folder"] as? String {
                    self?.workshopExportReceipt = URL(fileURLWithPath: folder, isDirectory: true)
                } else if let failure = reply.failure {
                    self?.workshopExportFailure = TrainerTextToken(
                        key: failure.presentation, arguments: failure.presentationArguments
                    )
                }
             }, completion: { [weak self] succeeded in
                guard let self else { return }
                self.workshopExportBusy = false
                if (!succeeded || self.workshopExportReceipt == nil) && self.workshopExportFailure == nil {
                    self.workshopExportFailure = TrainerTextToken(key: "deadcells.workshop.exportFailed")
                }
             })
    }

    // MARK: Shortcuts

    func shortcutText(_ action: DeadCellsShortcutAction) -> String {
        shortcuts.chord(action).displayText
    }

    @discardableResult
    func setShortcut(_ action: DeadCellsShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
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
            DeadCellsShortcutStore.orderedActions.map {
                HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
            }
        )
    }

    private func performShortcut(_ rawValue: String) {
        guard !shortcutSettingsPresented, let action = DeadCellsShortcutAction(rawValue: rawValue) else {
            return
        }
        switch action {
        case .infiniteHealth:
            guard desiredUnavailableReason == nil else { return }
            setInfiniteHealth(!infiniteHealthEnabled)
        case .decreaseGameSpeed, .increaseGameSpeed:
            let delta = action == .decreaseGameSpeed ? -DeadCellsGameSpeed.step : DeadCellsGameSpeed.step
            let range = DeadCellsGameSpeed.range
            setGameSpeed(min(range.upperBound, max(range.lowerBound, gameSpeed + delta)))
        case .disableAll:
            disableAll()
        }
    }

    // MARK: Backend replies

    func send(
        _ request: DeadCellsRequest,
        operation: String,
        announceSuccess: Bool = true,
        reply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        backendSession.send(
            request.command,
            connected: connected,
            params: request.params,
            operation: operation,
            announceSuccess: announceSuccess,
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

    private func applyProfileMetadata(_ payload: [String: Any]) {
        if let rows = payload["profiles"],
           let data = try? JSONSerialization.data(withJSONObject: rows),
           let decoded = try? JSONDecoder().decode([TrainerProfileEntry].self, from: data)
        {
            profiles = decoded
        }
        if let profileShortcuts = payload["shortcuts"] as? [String: Any] {
            switch shortcuts.applyProfile(profileShortcuts) {
            case .applied:
                profileShortcutWarning = nil
                installShortcuts()
            case .unsupportedLayoutVersion(let version):
                profileShortcutWarning = TrainerTextToken(
                    key: "deadcells.error.profileShortcutLayoutUnsupported",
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
        if let desired = payload["desired"] as? [String: Any] {
            if let value = desired[DeadCellsCheats.infiniteHealth.id] as? Bool, value != infiniteHealth {
                infiniteHealth = value
            }
            if let value = (desired[DeadCellsCheats.gameSpeed.id] as? NSNumber)?.doubleValue,
               value != acknowledgedGameSpeed
            {
                acknowledgedGameSpeed = value
            }
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) { diagnostics = [] }

    func backendDidStop() {
        diagnostics = []
        // The stopped backend's desired settings and queued requests are gone.
        infiniteHealth = false
        acknowledgedGameSpeed = DeadCellsGameSpeed.defaultValue
        pendingInfiniteHealth = nil
        pendingGameSpeed = nil
    }
}
