import Foundation
import Observation

/// The model of every game whose workbench its pack declares. It knows no
/// game: it shows the state the Worker reports, keeps requests that are still
/// in flight, and sends the declared commands.
@Observable
final class TrainerPackModel: TrainerHostModel {
    typealias Action = GamePackWorkbench.Action
    typealias Row = GamePackWorkbench.Row
    typealias Metric = GamePackWorkbench.Metric

    let workbench: GamePackWorkbench
    // A declaration is immutable. Flattening it also builds each editor's
    // action rows, so do that once, outside the report and rendering paths.
    let declaredRows: [Row]
    private let metrics: [Metric]
    private let speedRow: Row?
    @ObservationIgnored let services: TrainerModuleServices
    @ObservationIgnored let commands: TrainerCommandAdmissionTable
    @ObservationIgnored private var statusObserver: UUID?
    /// The Host announces only the first Worker. A replacement has to be asked too.
    @ObservationIgnored private var hadWorker = false
    @ObservationIgnored private var askedAfterStaleReply = false
    /// Nil for a pack that works offline only.
    @ObservationIgnored let lifecycle: TrainerWorkerLifecycleSource?
    @ObservationIgnored var following = TrainerPackFollowing() {
        didSet { if refreshWaits != following.manualRefreshWaits { refreshWaits = following.manualRefreshWaits } }
    }
    private var refreshWaits = false
    /// A Refresh that waits for earlier work is shown from the click, like one already in the queue.
    var waitingConnectionActivity: TrainerTextToken? { refreshWaits ? .init(key: "host.refreshStatus") : nil }
    @ObservationIgnored var launchReadiness = TrainerLaunchReadinessGate() {
        didSet { if launchWaits != launchReadiness.isPending { launchWaits = launchReadiness.isPending } }
    }
    private var launchWaits = false
    /// The last settings a Worker reported, for the one that replaces it.
    @ObservationIgnored private var settings: BackendFields?
    /// A normal Disable All may lose its live receipt after committing its
    /// desired reset. Never restore the earlier Host cache in that window.
    private var pendingLocalDisableAll = false
    @ObservationIgnored private var localDisableAllAttemptedWorker: UUID?
    @ObservationIgnored private var localDisableAllAttempts = 0
    var mayRestoreLiveIntent: Bool { !pendingLocalDisableAll }

    // MARK: Authority and presentation

    /// The session's status and the Worker's last complete report decide every
    /// receipt, owner and admission. Neither is observed, so neither can redraw
    /// the page. Views, and everything they call, read the values below instead:
    /// each one changes only when its own part of a status or report does.
    @ObservationIgnored private(set) var status: TrainerBackendStatus {
        didSet { publishStatus() }
    }
    @ObservationIgnored private(set) var state: WorkbenchState? {
        didSet { publishReport() }
    }

    // A status read or queued edit can change busy, operation and feedback
    // without changing what another control may do.
    private var admission: TrainerBackendAdmission
    private var blocksAction = false
    private var permitsRepeatableAction = false
    /// A request is under way. Core's own sheets wait for it.
    private(set) var isBusy = false
    /// The connection is changing, or the Worker has not answered yet.
    private var connectionHeld = false
    private var hasUnresolvedOutcome = false
    /// What Core's own sheets show about the last request that failed.
    private(set) var requestError: TrainerTextToken?

    private func publishStatus() {
        admission = status.admission
        blocksAction = status.blocksFollowingAction || status.hasRepeatableActions
        permitsRepeatableAction = status.permitsRepeatableAction
        isBusy = status.busy
        connectionHeld = status.connectionActivity != nil || status.busy && status.backendProtocolVersion == nil
        hasUnresolvedOutcome = status.unresolvedOutcome != nil
        requestError = status.error.isEmpty ? nil : status.errorText
    }

    private struct ResourceItemID: Hashable {
        let editor: String
        let item: String
    }
    private let reports = TrainerPackFields<WorkbenchState.Control>()
    private let lists = TrainerPackFields<[WorkbenchState.Choice]>()
    /// A resource panel's readings, apart from the panel itself: one changed
    /// amount concerns only the views that show that item.
    private let resourceReadings = TrainerKeyedFields<ResourceItemID, WorkbenchState.ResourceItem>()
    /// Which items have an amount, for a panel that starts with one of them.
    private let reportedResourceItems = TrainerPackFields<Set<String>>()
    private(set) var connected = false
    /// The Worker is attached to a game that is not ready yet.
    private(set) var waiting = false
    private var reportedScene: WorkbenchState.Scene?
    private var unavailableRoute = false
    private var reportedStatus: WorkbenchState.Text?
    private var reportedDetail: WorkbenchState.Text?
    private var reportedConnectionMode: WorkbenchState.ConnectionMode?
    private var reportedSessionIssues: [String: WorkbenchState.Text]?
    private var reportedIssues: [WorkbenchState.CurrentIssue]?

    private func publishReport() {
        connected = state?.connected == true
        waiting = state?.waiting == true
        reportedScene = state?.scene
        unavailableRoute = reportsUnavailableRoute
        reportedStatus = state?.status
        reportedDetail = state?.detail
        reportedConnectionMode = state?.connectionMode
        reportedSessionIssues = state?.sessionIssues
        reportedIssues = state?.currentIssues
        var controls = state?.controls ?? [:]
        var readings: [ResourceItemID: WorkbenchState.ResourceItem] = [:]
        var reported: [String: Set<String>] = [:]
        for editor in workbench.resourceEditors {
            guard let items = controls[editor.id]?.resource?.items else { continue }
            for (item, reading) in items { readings[.init(editor: editor.id, item: item)] = reading }
            if editor.preferReported { reported[editor.id] = Set(items.lazy.filter { $0.value.value != nil }.map(\.key)) }
            controls[editor.id]?.resource?.items = [:]
        }
        resourceReadings.replace(with: readings)
        reportedResourceItems.replace(with: reported)
        reports.replace(with: controls)
        lists.replace(with: state?.lists ?? [:])
    }

    /// A resource panel's control comes without its items: see `resourceReading`.
    func reportedControl(_ id: String) -> WorkbenchState.Control? { reports[id] }
    func reportedList(_ id: String) -> [WorkbenchState.Choice]? { lists[id] }

    private var unreadableState = false
    // Every reply has a new request ID. An editor without a reading
    // depends only on receipt availability and the admitted process.
    @ObservationIgnored private var acceptedWorkbenchReceiptID: String?
    private struct MetricReceipt: Equatable { let process: Int? }
    private var metricReceipt: MetricReceipt?
    private var currentMetricReceipt: MetricReceipt? {
        let receipt = metricReceipt
        // While validating a replacement, no receipt can authorize an edit.
        return acceptedWorkbenchReceiptID != nil ? receipt : nil
    }
    /// Changes when the readings stop describing the same Worker, game process or profile.
    private(set) var generation: UInt64 = 0
    /// A run/item/profile binding changes a control's identity independently
    /// of the Worker lifetime and the other controls on the page.
    private let bindingRevisions = TrainerPackFields<UInt64>()
    private struct LiveResourceCatalog: Equatable {
        let version: Data
        let catalog: GamePackWorkbench.ResourceCatalog?
        var verified = false
        var owner: UInt64 = 0
    }
    private var resourceOwner: UInt64 = 0
    @ObservationIgnored private var resourceConnected: Bool?
    private let liveResourceCatalogs = TrainerPackFields<LiveResourceCatalog>()
    private struct ResourceItemOffsets {
        let owner: UInt64?
        let version: Data?
        let byID: [String: Int]
    }
    @ObservationIgnored private var resourceItemOffsets: [String: ResourceItemOffsets] = [:]
    // Version identity is immutable within this current native/Worker owner,
    // including a retired read cache or a return to an earlier version token.
    @ObservationIgnored private var resourceCatalogEvidence: [String: [Data: GamePackWorkbench.ResourceCatalog]] = [:]
    private let resourceRevisions = TrainerKeyedFields<ResourceItemID, UInt64>()
    private let resourceLockRevisions = TrainerKeyedFields<ResourceItemID, UInt64>()
    private let resourceRefreshes = TrainerPackFields<UUID>()

    struct ResourceReveal: Equatable {
        let item: String
        let id = UUID()
    }
    private let resourceReveals = TrainerPackFields<ResourceReveal>()

    private let pendingToggles = TrainerPackFields<TrainerDesiredIntents<Bool>>()
    private var pendingSpeed: TrainerDesiredIntents<Double>?
    // Keep the newest admitted value for de-duplication and Reset. The field
    // itself continues to display the last observed reading, not this intent.
    private let pendingNumeric = TrainerPackFields<TrainerDesiredIntents<BackendValue?>>()
    private struct ResourceIntentKey: Hashable {
        let editor: String
        let item: Data
    }
    private let pendingResourceValues = TrainerKeyedFields<ResourceIntentKey, TrainerDesiredIntents<BackendValue?>>()
    private let pendingResourceLocks = TrainerKeyedFields<ResourceIntentKey, TrainerDesiredIntents<Bool>>()
    /// Native edits always belong to the exact observed scope. An explicit
    /// awaiting grant only authorizes a local draft until the first actual
    /// owner returns the same token in a fresh, admissible receipt.
    private struct MetricIntentScope {
        let generation: UInt64
        let observation: UUID
        var target: TrainerTargetObservation
        let connected: Bool
        let binding: BackendFields?
        let subject: String?
        let scene: WorkbenchState.Scene?
        let grant: WorkbenchState.PreEntry?
        var permitsLateLaunch: Bool
        var awaitingOwner: Bool { grant?.phase == .awaitingOwner }
    }
    private struct MaximumRequirement {
        let id: String
        let scope: MetricIntentScope
        let value: Double
    }
    private struct PendingMetricTarget {
        let value: Double
        var scope: MetricIntentScope
        /// Keep the staged entry until its one accepted outcome; another
        /// explicit input/lock on this card cannot overtake it.
        var submitted: UUID? = nil
        var awaitingMaximum: UUID? = nil
        var requiredMaximum: MaximumRequirement? = nil
    }
    private struct PendingMetricLock {
        var metricScope: MetricIntentScope
        var lockScope: MetricIntentScope
        var awaitingTarget: UUID? = nil
        var requiredTarget: Double? = nil
        var awaitingMaximum: UUID? = nil
        var requiredMaximum: MaximumRequirement? = nil
    }
    // Each card follows its own intents. Storing one always counts as a change.
    private let pendingMetricTargets = TrainerPackFields<PendingMetricTarget>(same: { $0 == nil && $1 == nil })
    private let pendingUnobservedLocks = TrainerPackFields<PendingMetricLock>(same: { $0 == nil && $1 == nil })

    private func cancelMetricIntents(_ metric: Metric, includingMaximum: Bool = true) {
        pendingMetricTargets[metric.id] = nil
        if let maximum = metric.maximumEdit, includingMaximum { pendingMetricTargets[maximum.id] = nil }
        if let lock = metric.lock { pendingUnobservedLocks[lock.id] = nil }
    }

    func retirePendingMetricIntents(keepingAwaiting: Bool = false) {
        guard keepingAwaiting else {
            pendingMetricTargets.removeAll()
            pendingUnobservedLocks.removeAll()
            return
        }
        for metric in metrics {
            if let maximum = metric.maximumEdit, let pending = pendingMetricTargets[maximum.id],
               !pending.scope.awaitingOwner {
                cancelMetricIntents(metric)
            }
            if let pending = pendingMetricTargets[metric.id],
               !pending.scope.awaitingOwner || pending.awaitingMaximum != nil || pending.requiredMaximum != nil {
                cancelMetricIntents(metric, includingMaximum: false)
            }
            if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id],
               !pending.metricScope.awaitingOwner || !pending.lockScope.awaitingOwner
                || pending.awaitingMaximum != nil || pending.requiredMaximum != nil || pending.awaitingTarget != nil || pending.requiredTarget != nil {
                pendingUnobservedLocks[lock.id] = nil
            }
        }
    }

    /// A draft created before launch may follow exactly the first uniquely
    /// identified process, including its one late definitive launch event.
    /// A bound draft never follows a new target snapshot.
    func advanceAwaitingMetricTarget(to target: TrainerTargetObservation) {
        retirePendingMetricIntents(keepingAwaiting: true)
        func advance(_ scope: MetricIntentScope) -> MetricIntentScope? {
            guard scope.awaitingOwner else { return nil }
            guard scope.target != target else { return scope }
            var scope = scope
            let old = scope.target
            guard target.isRunning, let pid = target.processIdentifier,
                  target.runningProcessIdentifiers == [pid] else { return nil }
            if !old.isRunning, old.runningProcessIdentifiers.isEmpty, old.processIdentifier == nil {
                guard target.launchGeneration == old.launchGeneration || target.launchGeneration == old.launchGeneration &+ 1 else { return nil }
                scope.permitsLateLaunch = target.launchGeneration == old.launchGeneration
            } else {
                guard old.isRunning, old.processIdentifier == pid, old.runningProcessIdentifiers == [pid],
                      scope.permitsLateLaunch, target.launchGeneration == old.launchGeneration &+ 1 else { return nil }
                scope.permitsLateLaunch = false
            }
            scope.target = target
            return scope
        }
        for metric in metrics {
            if let maximum = metric.maximumEdit, let staged = pendingMetricTargets[maximum.id] {
                if let scope = advance(staged.scope) { pendingMetricTargets[maximum.id]?.scope = scope }
                else { cancelMetricIntents(metric) }
            }
            if let staged = pendingMetricTargets[metric.id] {
                if let scope = advance(staged.scope) { pendingMetricTargets[metric.id]?.scope = scope }
                else { cancelMetricIntents(metric, includingMaximum: false) }
            }
            if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id] {
                if let parent = advance(pending.metricScope), let owner = advance(pending.lockScope) {
                    pendingUnobservedLocks[lock.id]?.metricScope = parent
                    pendingUnobservedLocks[lock.id]?.lockScope = owner
                } else { pendingUnobservedLocks[lock.id] = nil }
            }
        }
    }
    /// What the player picked or typed for an input and has not sent, by input ID.
    let drafts = TrainerPackFields<String>.inputValues()
    let inputRevisions = TrainerPackFields<UInt64>()
    /// Native menu lifetime follows the input owner, not the changing choice list.
    let choiceMenuRevisions = TrainerPackFields<UInt64>()
    @ObservationIgnored var pickerReadouts: [TrainerPackPickerReadout.Key: TrainerPackPickerReadout] = [:]
    let adjustedInputs = TrainerPackFlags()
    let retainedChoiceValues = TrainerPackFields<String>.inputValues()
    let reviewedAdjustments = TrainerPackFlags()
    let editorSettingsSubjects = TrainerPackFields<String>.inputValues()
    /// What the player typed in a panel's search field, by the ID of the input it narrows.
    let searches = TrainerPackFields<Search>()
    let expandedSections = TrainerPackFlags()
    var searchQuery = ""
    @ObservationIgnored let searchIndex = TrainerPackSearchIndex()

    func controlGeneration(_ id: String) -> UInt64 {
        generation &+ (bindingRevisions[id] ?? 0)
    }

    let management = TrainerPackManagement()

    /// One ordinary destructive question belongs to one presentation, even
    /// if the exact same control and native owner ask it again.
    struct ActionQuestion: Identifiable {
        let id = UUID()
        let row: Row
        let intent: ActionIntent
        let generation: UInt64
        let target: TrainerTargetObservation
        /// An editor keeps what the player chose.
        let keepingInputs: Bool
    }
    private let actionQuestions = TrainerPackFields<ActionQuestion>(same: { $0?.id == $1?.id })
    /// There is at most one. A row reads only whether it is its own.
    func actionQuestion(for row: Row) -> ActionQuestion? { actionQuestions[row.id] }
    var actionQuestion: ActionQuestion? { actionQuestions.values.first?.value }

    /// A process can start and stop without ever connecting. Keep unrelated offline drafts.
    func retireMaintenance() {
        cancelMaintenance()
        for entry in workbench.management?.maintenance ?? [] {
            bindingRevisions.advance(entry.id)
        }
    }

    var shortcuts: TrainerPackShortcuts
    let shortcutDraft: TrainerShortcutDraft
    var shortcutSettingsPresented = false
    @ObservationIgnored let inlineShortcutCapture = TrainerShortcutCaptureController()
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    @ObservationIgnored private(set) lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] in
        if self?.shortcutRegistrationFailure != $0 { self?.shortcutRegistrationFailure = $0 }
    }) { [weak self] in self?.performShortcut($0) }

    /// The game build that the pack supports, as players can compare it.
    private let supportedGame: String
    /// macOS can ask the player before Apple's debugger reaches a translated game.
    /// A connection that takes longer than this may be waiting for that answer.
    @ObservationIgnored var approvalDelay: TimeInterval?

    init(workbench: GamePackWorkbench, commands: TrainerCommandAdmissionTable, services: TrainerModuleServices,
         supportedBuild: GamePackManifest.SupportedBuild? = nil,
         shortcutDraft: TrainerShortcutDraft = TrainerShortcutDraft()) {
        self.workbench = workbench
        supportedGame = TrainerTargetExecutable.build(version: supportedBuild?.buildVersion ?? supportedBuild?.bundleVersion,
                                                      steamBuild: supportedBuild?.steamBuildID)
        approvalDelay = supportedBuild?.architecture == "x86_64" ? 3 : nil
        declaredRows = workbench.rows
        speedRow = declaredRows.first { $0.kind == .speed }
        metrics = workbench.sections.flatMap(\.groups).flatMap { group -> [Metric] in
            if case .metrics(let metrics, _) = group { return metrics }
            return []
        }
        self.commands = commands
        self.services = services
        self.shortcutDraft = shortcutDraft
        shortcuts = TrainerPackShortcuts(workbench, draft: shortcutDraft)
        status = services.backendStatus
        admission = services.backendStatus.admission
        // A Worker with a declared workbench gets every process ID, and tells replaced games apart itself.
        lifecycle = workbench.session.connect.map { _ in
            TrainerWorkerLifecycleSource(session: services.session, preserveTargetPID: workbench.session.deferAutomaticConnectUntilReady == nil)
        }
        publishStatus()
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            let speedWasAdmitted = self.admitsSpeed
            if self.status != current { self.status = current }
            if current.outcomeRevision != previous.outcomeRevision {
                // Unrelated uncertain effects do not revoke an already
                // acknowledged desired plan (Dead Cells stores it in Host).
                self.retireReadings()
                self.hotkeys.invalidateHeldPresses()
                // Read, don't reconnect or apply a pending setting to settle an
                // unconfirmed effect. Later work uses the new owner report.
                let observed = self.services.targetObservation
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.following.ending, self.services.targetObservation == observed,
                          self.sessionIssue(.refresh) == nil else { return }
                    self.send(self.refreshAction, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
                }
            }
            if previous.targetOwnershipIssue == nil, current.targetOwnershipIssue != nil,
               self.pendingLocalDisableAll {
                // A local write may have escaped with this owner. Never let
                // its delayed retry overwrite another owner's desired plan.
                self.reportPendingLocalDisableAll()
                self.pendingLocalDisableAll = false
                self.settings = nil
            }
            if !current.backendAvailable || !current.protocolCompatible || current.requiresTargetRestart
                || current.targetOwnershipIssue != nil { self.retirePendingMetricIntents() }
            if speedWasAdmitted, !self.admitsSpeed { self.hotkeys.invalidateHeldPresses() }
            if self.hadWorker, !previous.backendAvailable, current.backendAvailable { self.restoreAndRefresh() }
            if self.workbench.session.refreshAfterSaveRestore,
               previous.busy, !current.busy, previous.operation.key == "host.save.operation.restore",
               current.backendAvailable, current.protocolCompatible, current.error.isEmpty {
                // Core settles the Save reply before asking the module for a
                // post-restore observation. Never refresh a refused restore.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.following.ending, self.status.error.isEmpty else { return }
                    self.refreshAutomaticallyFromHost()
                }
            }
            if !current.busy { self.askAfterSignal() }
        }
        followGame()
        installShortcuts()
        installPickerReadouts()
    }

    isolated deinit {
        stopFollowing()
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    // MARK: Host

    var connectionStatus: TrainerConnectionStatus {
        if launchWaits { return .loading }
        if let text = reportedStatus { return .module(text.token) }
        return connected ? .connected : .disconnected
    }
    var connectionDetailText: TrainerTextToken { reportedDetail?.token ?? statusTitle }
    var connectionMode: TrainerHostConnectionMode {
        guard workbench.session.observedReadiness else { return workbench.session.connect == nil ? .offlineOnly : .attachable }
        switch reportedConnectionMode {
        case .attachable: return .attachable
        case .launchOwned: return .launchOwned
        case .offlineOnly, nil: return .offlineOnly
        }
    }
    private var workerUsable: Bool { admission.backendAvailable && admission.protocolCompatible }
    /// Nothing is under way, so Core can send its own follow-ups.
    var transportActionsEnabled: Bool { workerUsable && !isBusy }
    /// The sidebar's requests need nothing from the page's settings, actions or
    /// saves, so they wait behind those. Only another one of their own holds them
    /// back, or a Worker that has not answered yet.
    private var connectionActionsEnabled: Bool { workerUsable && !connectionHeld && !refreshWaits }
    /// An unavailable native route may project disconnected readings while
    /// the player still needs to end the local session/automatic following.
    var localDisconnectAvailable: Bool {
        (readsWithoutLiveTarget
            || hadWorker && !workerUsable)
            && workbench.session.localDisconnect != nil && services.targetObservation.isRunning && !isHeld
    }

    private var primaryRole: WorkbenchState.SessionRole {
        if connected || localDisconnectAvailable { return .disconnect }
        return workbench.session.launch != nil && !services.targetObservation.isRunning ? .launch : .connect
    }
    var hostActionsEnabled: Bool {
        if localDisconnectAvailable {
            // Without a usable Worker only local Host following can be
            // released; never claim that native effects were removed.
            if !workerUsable { return !isBusy }
            return connectionActionsEnabled && sessionIssue(.disconnect) == nil
        }
        guard connectionActionsEnabled else { return false }
        guard workbench.session.observedReadiness else { return true }
        return connectionMode != .offlineOnly && sessionIssue(primaryRole) == nil
    }
    var hasPendingPagePresentation: Bool {
        shortcutSettingsPresented || management.profilesPresented || management.diagnosticsPresented
            || management.confirming != nil || actionQuestion != nil
    }

    var hostCurrentIssues: [TrainerCurrentIssue] {
        let keys = shortcutRegistrationFailure.map { [TrainerCurrentIssue(id: "host.shortcuts", text: $0.currentIssue)] } ?? []
        if unreadableState { return [.init(id: "workbench.state", text: .init(key: "host.workbench.unreadable"))] + keys }
        return (reportedIssues ?? []).compactMap {
            // Core already owns this admission blocker.
            if admission.requiresTargetRestart && $0.text.key == "host.status.restartRequired" { return nil }
            if hasUnresolvedOutcome && $0.text.key == "host.status.outcomeUnresolved" { return nil }
            if $0.id == WorkbenchState.CurrentIssue.unsupportedGameID {
                return .init(id: $0.id, text: unsupportedGame($0), title: .init(key: "host.gameBuild.title"), offersModules: true,
                             replacedKey: $0.text.key)
            }
            return .init(id: $0.id, text: $0.text.token, title: $0.title?.token)
        } + keys
    }

    /// Every game says the same when its build is not the supported one.
    private func unsupportedGame(_ issue: WorkbenchState.CurrentIssue) -> TrainerTextToken {
        guard !supportedGame.isEmpty else { return issue.text.token }
        let installed = issue.text.arguments?.first ?? ""
        // The same names mean changed files, not another version.
        return installed.isEmpty || installed == supportedGame
            ? .init(key: "host.gameBuild.changed", arguments: [supportedGame])
            : .init(key: "host.gameBuild.other", arguments: [installed, supportedGame])
    }

    private var reportedConnectRefusal: WorkbenchState.Text? {
        guard state?.connected == false else { return nil }
        return state?.sessionIssues?[WorkbenchState.SessionRole.connect.rawValue]
    }

    /// A successfully read unavailable-route report can precede a failing
    /// command in a fresh Host. Shared restart advisories are route evidence,
    /// not a new unknown write. A module that explicitly permits Connect to
    /// recover a retained receipt must keep that route available.
    private var reportsUnavailableRoute: Bool {
        guard state?.connected == false else { return false }
        let keys: Set<String> = ["host.status.restartRequired", "host.backend.error.sessionRestartRequired",
                                 "host.backend.error.targetRestartRequired"]
        if let refusal = reportedConnectRefusal { return keys.contains(refusal.key) }
        if workbench.session.observedReadiness { return false }
        return state?.status.map { keys.contains($0.key) } == true
            || state?.detail.map { keys.contains($0.key) } == true
            || state?.currentIssues?.contains { keys.contains($0.text.key) } == true
    }

    /// Being detached alone is not evidence that the ordinary Worker route is unsafe.
    var readsWithoutLiveTarget: Bool {
        admission.targetOwnershipIssue != nil || admission.requiresTargetRestart || unavailableRoute
    }

    private var refreshAction: Action {
        if readsWithoutLiveTarget || pendingLocalDisableAll, let passive = workbench.session.passiveRefresh { return passive }
        return workbench.session.refresh
    }

    func diagnosticsRequest() -> GamePackWorkbench.Request {
        if readsWithoutLiveTarget, let passive = workbench.management?.diagnostics?.passive { return passive.live }
        return .init(command: "diagnostics", params: [:], valueParam: nil)
    }

    private func localSessionAction(_ role: WorkbenchState.SessionRole) -> Action? {
        guard readsWithoutLiveTarget || role == .disconnect && localDisconnectAvailable
                || role == .disableAll && pendingLocalDisableAll else { return nil }
        switch role {
        case .disconnect: return workbench.session.localDisconnect
        case .disableAll: return workbench.session.localDisableAll
        default: return nil
        }
    }

    private func sessionAction(_ role: WorkbenchState.SessionRole) -> Action? {
        if let local = localSessionAction(role) { return local }
        let session = workbench.session
        switch role {
        case .refresh: return refreshAction
        case .connect: return session.connect
        case .disconnect: return session.disconnect
        case .launch: return session.launch
        case .disableAll: return session.disableAll
        }
    }

    func sessionIssue(_ role: WorkbenchState.SessionRole, afterBarrier: Bool = false) -> TrainerTextToken? {
        let session = workbench.session
        if pendingLocalDisableAll, role == .connect || role == .launch {
            return .init(key: "host.backend.error.intentClearUnconfirmed")
        }
        guard let action = sessionAction(role) else { return .notReported }
        if let refusal = issue(action, afterBarrier: afterBarrier) { return refusal }
        if localSessionAction(role) != nil || role == .refresh && (readsWithoutLiveTarget || pendingLocalDisableAll) && session.passiveRefresh != nil { return nil }
        if workbench.session.observedReadiness, role != .refresh, reportedConnectionMode == nil { return .notReported }
        guard let reported = reportedSessionIssues?[role.rawValue] else { return nil }
        if role == .connect, let issue = reportedIssues?.first(where: { $0.id == WorkbenchState.CurrentIssue.unsupportedGameID }) {
            return unsupportedGame(issue)
        }
        return reported.token
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard mayRestoreLiveIntent, let connect = workbench.session.connect, !following.ending, connectionActionsEnabled, sessionIssue(.connect) == nil,
              !workbench.session.observedReadiness || connectionMode == .attachable else { return }
        if reason == .manual {
            following.disconnected = nil
            following.runtimeReadiness = nil
            launchReadiness.cancel()
        }
        // macOS can report a launch late, after the player has connected and disconnected.
        if isHeld { return }
        if case .automatic(let targetJustLaunched) = reason, workbench.session.deferAutomaticConnectUntilReady != nil,
           let lifecycle, launchReadiness.deferUntilReady(targetJustLaunched: targetJustLaunched,
                                                                    canObserveLifecycle: lifecycle.canObserveLifecycle != false) {
            lifecycle.start()
            askAfterSignal()
            return
        }
        sendConnection(connect, role: .connect, operation: "host.connectGame")
    }

    /// A sidebar request can wait behind other work. Before it leaves, the card
    /// has to offer the same thing as when it was clicked.
    private func sendConnection(_ action: Action, role: WorkbenchState.SessionRole, operation: String,
                                failed: ((BackendFailure) -> Void)? = nil, completion: ((_ sent: Bool, _ success: Bool) -> Void)? = nil) {
        let wasConnected = connected
        var sent = false, finished = false
        send(action, operation: operation, activity: .connection, announceSuccess: false, canDispatch: { [weak self] in
            guard let self, !self.following.ending, self.connected == wasConnected,
                  role != .launch || !self.services.targetObservation.isRunning else { return false }
            if role == .connect {
                guard self.mayRestoreLiveIntent, !self.isHeld,
                      !self.workbench.session.observedReadiness || self.connectionMode == .attachable else { return false }
            }
            return self.sessionAction(role) == action && self.sessionIssue(role) == nil
        }, started: { [weak self] in
            sent = true
            guard role == .connect, let delay = self?.approvalDelay else { return }
            // As a warning it stays until the player comes back from the game.
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if !finished { self?.services.feedback.present("host.connect.approval", tone: .warning) }
            }
        }, failed: failed, completion: { [weak self] in
            finished = true
            if let feedback = self?.services.feedback, let notice = feedback.notice, notice.text.key == "host.connect.approval" {
                feedback.dismiss(notice.id)
            }
            completion?(sent, $0)
        })
    }

    func disconnectFromHost() {
        if localDisconnectAvailable && !workerUsable {
            guard !status.busy else { return }
            services.feedback.setLaunchUnconfirmed(false)
            following.disconnected = .init(process: services.targetObservation.processIdentifier)
            following.runtimeReadiness = nil
            launchReadiness.cancel()
            retire()
            services.feedback.present("host.backend.error.effectsUnconfirmed", tone: .warning)
            return
        }
        guard let disconnect = sessionAction(.disconnect), connectionActionsEnabled, sessionIssue(.disconnect) == nil,
              localSessionAction(.disconnect) != nil || !workbench.session.observedReadiness || connected && connectionMode == .attachable else { return }
        services.feedback.setLaunchUnconfirmed(false)
        retirePendingMetricIntents()
        let previous = following.disconnected
        let disconnected = TrainerPackFollowing.Disconnected(process: services.targetObservation.processIdentifier)
        following.disconnected = disconnected
        following.runtimeReadiness = nil
        launchReadiness.cancel()
        sendConnection(disconnect, role: .disconnect, operation: "host.disconnectGame", completion: { [weak self] sent, _ in
            guard let self, !sent, self.following.disconnected == disconnected else { return }
            // Earlier work can already have detached the same running game.
            // The explicit hold must still prevent following it back in.
            if !self.connected, self.services.targetObservation.isRunning, self.isHeld { return }
            self.following.disconnected = previous
        })
    }

    /// The Host refuses a second launch while the first one is under way.
    var launchActionFromHost: (@MainActor () -> Void)? {
        guard let launch = workbench.session.launch else { return nil }
        if workbench.session.observedReadiness && (connectionMode == .offlineOnly || sessionIssue(.launch) != nil) { return nil }
        return { [weak self] in
            guard let self, !self.following.ending, self.connectionActionsEnabled, self.sessionIssue(.launch) == nil,
                  !self.workbench.session.observedReadiness || self.connectionMode != .offlineOnly else { return }
            let target = self.services.targetObservation, session = self.services.session
            let worker = session.lifecycleID, observation = session.currentTargetObservationID
            let unconfirmed = { [weak self] in
                guard let self, !self.following.ending, !self.isHeld, !self.connected,
                      self.services.targetObservation == target, !target.isRunning,
                      self.services.session.lifecycleID == worker,
                      self.services.session.canFollowUpObservation(admittedObservation: observation) else { return }
                self.services.feedback.setLaunchUnconfirmed(true)
            }
            self.services.launchGame(afterExpiry: unconfirmed) { finished in
                self.following.disconnected = nil
                self.sendConnection(launch, role: .launch, operation: "host.launchGame", failed: { failure in
                    if failure.outcomeUnknown && !failure.earlierAction { unconfirmed() }
                }, completion: { [weak self] _, success in
                    finished(success)
                    self?.searchForLaunchedGame()
                })
            }
        }
    }

    /// Says why the card's button cannot work now. Otherwise the Host's own button applies.
    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        if localDisconnectAvailable {
            let title = TrainerTextToken(key: "host.disconnectGame")
            if workerUsable, let reason = sessionIssue(.disconnect) {
                return .unavailable(title: title, reason: reason)
            }
            return .action(title: title, enabled: hostActionsEnabled,
                           help: .init(key: "host.backend.error.effectsUnconfirmed"))
        }
        let session = workbench.session
        if session.observedReadiness, connectionMode == .offlineOnly,
           !connected, !services.targetObservation.isRunning { return nil }
        if waiting, !connected, !isHeld, services.targetObservation.isRunning {
            return .unavailable(title: statusTitle, reason: connectionDetailText)
        }
        let (action, title): (Action?, String) = connected ? (session.disconnect, "host.disconnectGame")
            : session.launch == nil || services.targetObservation.isRunning ? (session.connect, "host.connectGame")
            : (session.launch, "host.launchGame")
        guard action != nil, let reason = sessionIssue(primaryRole) else { return nil }
        return .unavailable(title: .init(key: title), reason: reason)
    }

    /// While another App owns the game, the Host uses a refresh to ask for it again.
    var canRefreshFromHost: Bool { connectionActionsEnabled && (admission.targetOwnershipIssue != nil || refreshIssue == nil) }
    var refreshIssue: TrainerTextToken? { sessionIssue(.refresh) ?? (connectionActionsEnabled ? nil : .busy) }

    func refreshFromHost() {
        if connectionActionsEnabled { refresh(.connection) }
    }

    func refreshAutomaticallyFromHost() {
        if transportActionsEnabled { refresh() }
    }

    func targetOwnershipAcquiredFromHost() {
        guard let reacquire = workbench.session.reacquire else {
            refreshFromHost()
            return
        }
        guard !following.ending, services.session.hasTargetOwnership else { return }
        status = services.backendStatus
        guard issue(reacquire) == nil else { return }
        // All readings and queued edits came from before the ownership handoff.
        // Do not let a passive cached status authorize a change before the
        // Worker has reloaded the durable settings under the new owner.
        services.session.invalidateTargetObservation()
        pendingLocalDisableAll = false
        settings = nil
        retire()
        launchReadiness.observeRuntimeReset()
        following.cancelQuestion()
        following.connects = false
        following.runtimeReadiness = nil
        send(reacquire, operation: "host.refreshStatus", activity: .connection, announceSuccess: false)
    }

    /// Waits behind the requests already sent.
    func refresh(_ activity: TrainerRequestActivity = .ordinary) {
        let clicked = activity == .connection
        guard !following.ending, !connectAgain(clicked: clicked) else { return }
        if let reason = sessionIssue(.refresh) {
            if clicked { services.feedback.present(reason, tone: .warning) }
            return
        }
        if following.runtimeReadiness == .readyToRead {
            // Let a reset or pre-readiness status already in the queue settle.
            // Do not invalidate its admission just because readiness arrived.
            guard !status.busy else {
                following.signalled = true
                if clicked { following.manualRefreshWaits = true }
                return
            }
            following.runtimeReadiness = .reading
        }
        sendRefresh(refreshAction, activity: activity, clicked: clicked, completion: { [weak self] _ in
            if self?.following.runtimeReadiness == .reading { self?.following.runtimeReadiness = .readyToRead }
        })
    }

    var disableAllIssue: TrainerTextToken? {
        if pendingLocalDisableAll, let local = workbench.session.localDisableAll { return issue(local, afterBarrier: true) }
        return workbench.session.disableAll == nil ? nil : sessionIssue(.disableAll, afterBarrier: true)
    }

    func disableAll() { disableAll(completion: nil) }

    func disableAll(reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)?) {
        let local = pendingLocalDisableAll ? workbench.session.localDisableAll : localSessionAction(.disableAll)
        guard let action = local ?? sessionAction(.disableAll), issue(action, afterBarrier: true) == nil,
              local != nil || disableAllIssue == nil else { completion?(false); return }
        retirePendingMetricIntents()
        // A missing live acknowledgement must not re-install old enable
        // settings. Preserve this local request until its desired reset is
        // acknowledged, independently from the game's native cleanup result.
        settings = nil
        pendingLocalDisableAll = workbench.session.localDisableAll != nil
        localDisableAllAttempts = local == nil ? 0 : 1
        localDisableAllAttemptedWorker = local == nil ? nil : services.session.lifecycleID
        send(action, operation: "host.disableAll", announceSuccess: local == nil,
             receiptExpectation: .disableAll, reply: reply, failed: failed, completion: { [weak self] success in
                 guard let self else { completion?(success); return }
                 if success { self.pendingLocalDisableAll = false }
                 else if !self.finishPendingLocalDisableAll(), !self.status.busy {
                     self.reportPendingLocalDisableAll()
                 }
                 completion?(success)
             })
    }

    /// Never replay the original native reset. Finish the idempotent local
    /// desired clear once per Worker, including at most one replacement if
    /// that command itself loses its acknowledgement.
    @discardableResult
    private func finishPendingLocalDisableAll() -> Bool {
        guard pendingLocalDisableAll, localDisableAllAttempts < 2, transportActionsEnabled,
              localDisableAllAttemptedWorker != services.session.lifecycleID,
              let local = workbench.session.localDisableAll,
              issue(local, afterBarrier: true) == nil else { return false }
        localDisableAllAttempts += 1
        localDisableAllAttemptedWorker = services.session.lifecycleID
        settings = nil
        send(local, operation: "host.disableAll", announceSuccess: false, completion: { [weak self] success in
            guard let self else { return }
            if success { self.pendingLocalDisableAll = false }
            else if !self.status.busy { self.reportPendingLocalDisableAll() }
            guard !self.following.ending, self.sessionIssue(.refresh) == nil else { return }
            self.send(self.refreshAction, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
        })
        return true
    }

    private func reportPendingLocalDisableAll() {
        guard pendingLocalDisableAll else { return }
        services.feedback.present("host.backend.error.intentClearUnconfirmed", tone: .warning)
    }

    /// Only a new Worker needs the settings, and before anything else.
    private func restoreAndRefresh() {
        guard !following.ending, transportActionsEnabled else { return }
        if finishPendingLocalDisableAll() { return }
        if pendingLocalDisableAll {
            // Do not let a report of the old settings or automatic Connect
            // re-enable them. Keep reading and allow the player to retry the
            // explicit local reset if acknowledgement remains unavailable.
            reportPendingLocalDisableAll()
            if sessionIssue(.refresh) == nil {
                send(refreshAction, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
            }
            return
        }
        if let settings, let restore = workbench.session.restore, issue(restore) == nil {
            send(restore, with: settings, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
        }
        refresh()
    }

    func backendDidStart() {
        hadWorker = true
        refreshAutomaticallyFromHost()
    }
    /// A disconnected report can keep its durable settings, but the old
    /// process observation must no longer authorize an automatic connection.
    func retireObservedReadiness() {
        state?.connectionMode = nil
        state?.sessionIssues = nil
    }

    func backendWillRestart() {
        services.feedback.setLaunchUnconfirmed(false)
        following.retireClick()
        retire()
    }
    func backendDidStop() {
        following.retireClick()
        retire()
    }

    func retire(newResourceOwner: Bool = true, keepingAwaiting: Bool = false) {
        acceptedWorkbenchReceiptID = nil
        metricReceipt = nil
        retireResourceCatalogAuthority(newOwner: newResourceOwner)
        following.runtimeReadiness = nil
        state = nil
        unreadableState = false
        management.diagnosticReport = []
        retireEdits(keepingAwaiting: keepingAwaiting)
    }

    /// Offline-intent rules distinguish independent preferences from live
    /// document, room and value owners. Keep confirmed preference values
    /// through an attached loading transition, never their native effect.
    private func keepDurableControls(in report: inout WorkbenchState) {
        func isDurable(_ action: Action) -> Bool {
            commands.rule(for: action.request(connected: true).command)?.supportsOfflineIntent == true
        }
        var kept: [String: WorkbenchState.Control] = [:]
        func keep(_ id: String, _ action: Action, toggle: Bool = false, speed: Bool = false, retainBinding: Bool = false, offline: Bool = false) {
            guard isDurable(action), let old = report.controls[id],
                  retainBinding || old.binding?.isEmpty != false else { return }
            let dormant: Bool?
            if toggle, case .bool(let desired)? = old.value { dormant = desired } else { dormant = nil }
            kept[id] = .init(value: old.value, active: toggle ? false : nil, issue: old.issue,
                             binding: retainBinding ? old.binding : nil, choices: old.choices, list: old.list,
                             selected: old.selected, dormant: dormant,
                             readback: speed || offline || old.readback != nil ? .init(kind: .setting) : nil,
                             inputEnabled: old.inputEnabled)
        }
        for row in declaredRows {
            switch row.kind {
            case .toggle: keep(row.id, row.action, toggle: true, retainBinding: true)
            case .select: keep(row.id, row.action, retainBinding: true)
            case .percent: keep(row.id, row.action, retainBinding: true)
            case .speed: keep(row.id, row.action, speed: true, retainBinding: true)
            case .action: break
            }
            if let multiplier = row.multiplier { keep(multiplier.id, multiplier.action) }
        }
        for group in workbench.sections.flatMap(\.groups) {
            guard case .metrics(let metrics, _) = group else { continue }
            for metric in metrics where metric.style != .vital && metric.maximumEdit == nil {
                if let edit = metric.edit { keep(metric.id, edit.action, offline: true) }
                if let lock = metric.lock { keep(lock.id, lock.action, toggle: true, offline: true) }
            }
        }
        // Only declared action inputs may remain as browse-only catalogs.
        // Their commands and selected runtime owners stay retired.
        for row in declaredRows {
            for input in row.inputs where input.kind == .choice && kept[input.id] == nil {
                var parentIDs: Set<String>?
                if let parent = input.dependsOn {
                    guard let leader = kept[parent] else { continue }
                    let choices = (leader.choices ?? []) + (leader.variants ?? [:]).values.flatMap { $0.choices ?? [] }
                    parentIDs = Set(choices.map(\.id))
                }
                kept[input.id] = report.browseChoiceControl(input.id, parentIDs: parentIDs)
            }
        }
        let usedLists = Set(kept.values.compactMap(\.list))
        report.controls = kept
        report.lists = report.lists?.filter { usedLists.contains($0.key) }
    }

    /// The game left what the readings describe, in the same process. The Worker is still connected to it,
    /// but no reply, queued action or edit from before may reach the page or the game.
    func retireReadings(statusText: WorkbenchState.Text? = nil, keepingAwaiting: Bool = false) {
        acceptedWorkbenchReceiptID = nil
        metricReceipt = nil
        retirePendingMetricIntents(keepingAwaiting: keepingAwaiting)
        services.session.invalidateTargetObservation()
        retireResourceCatalogAuthority()
        guard var state else { return }
        guard connected || waiting else {
            // A pending readiness event may outlive a detached report.
            if let statusText { state.status = statusText; self.state = state }
            return
        }
        if following.runtimeReadiness != nil {
            keepDurableControls(in: &state)
        } else {
            state.controls = [:]
            state.lists = nil
            // While the game loads, the status still says so.
            if connected { state.status = nil; state.detail = nil }
        }
        if let statusText { state.status = statusText }
        self.state = state
        management.diagnosticReport = []
        retireEdits(keepingAwaiting: keepingAwaiting)
    }

    /// What the player has not sent, a captured action and a held shortcut belong to the readings they started from.
    func retireEdits(keepingAwaiting: Bool = false) {
        pendingToggles.replace(with: [:])
        pendingSpeed = nil
        pendingNumeric.replace(with: [:])
        pendingResourceValues.removeAll()
        pendingResourceLocks.removeAll()
        retirePendingMetricIntents(keepingAwaiting: keepingAwaiting)
        resourceRefreshes.removeAll()
        drafts.replace(with: [:])
        searches.replace(with: [:])
        retireEditorDrafts()
        cancelMaintenance()
        cancelActionQuestion()
        generation &+= 1
    }

    /// Profiles and diagnostics arrive beside the state, which is applied as usual.
    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        applyManagementReply(reply)
        if reply.failure?.code == "observation_unavailable" {
            acceptedWorkbenchReceiptID = nil
            metricReceipt = nil
            retirePendingMetricIntents()
        }
        if reply.retiredByOutcome,
           let payload = reply.success ? reply.result : reply.state,
           let report = payload[WorkbenchState.payloadKey] as? [String: Any] {
            // The original action just lost live authority. Its independent
            // durable acknowledgement can settle, but not its old bindings.
            // The one read-only reconciliation was scheduled at retirement.
            if reply.isIndependentTargetReply, report["connected"] as? Bool == false {
                applyBackendPayload(payload, currentResourceReadings: false)
                if let notice = state?.notice, notice.tone == .warning {
                    services.feedback.suppressNextStatus(error: !reply.success)
                    services.feedback.present(notice.text.token, tone: .warning)
                }
            } else if let durable = report["settings"] as? [String: Any],
                      let acknowledged = try? durable.mapValues(BackendValue.init) {
                if !pendingLocalDisableAll { settings = acknowledged }
            }
            return true
        }
        let refreshCommands = Set(workbench.resourceEditors.compactMap(\.refresh)
            .flatMap { [$0.live, $0.offline].compactMap { $0 }.map(\.command) })
        if reply.success, reply.result?[WorkbenchState.payloadKey] != nil, !refreshCommands.contains(reply.command),
           services.session.acceptsCurrentReply(reply), services.session.canFollowUpObservation(admittedObservation: reply.admittedObservation) {
            let owner = services.targetObservation, admission = reply.admittedObservation
            // The session applies the full observation immediately after this callback.
            DispatchQueue.main.async { [weak self] in
                guard let self, owner == self.services.targetObservation,
                      self.services.session.canFollowUpObservation(admittedObservation: admission) else { return }
                self.refreshResources()
            }
        }
        if following.runtimeReadiness == .reading || following.runtimeReadiness == .awaiting, reply.success,
           reply.command == refreshAction.live.command, services.session.acceptsCurrentReply(reply),
           let report = reply.result?[WorkbenchState.payloadKey] as? [String: Any],
           following.runtimeReadiness == .reading || report["connected"] as? Bool == true
               && following.retiredScene?.ended(report["scene"] as? [String: Any]) == true {
            following.runtimeReadiness = nil
        }
        if !services.session.acceptsCurrentReply(reply),
           let payload = reply.success ? reply.result : reply.state, payload[WorkbenchState.payloadKey] != nil {
            if workbench.session.observedReadiness || following.runtimeReadiness != nil {
                // Keep the existing readiness retirement fence for the whole page.
                applyStaleBackendPayload(payload)
                return true
            }
            if reply.isForCurrentTarget, !workbench.resourceEditors.isEmpty {
                // Independent settings/management acknowledgements still settle.
                // Only their obsolete resource portion has no current authority.
                applyBackendPayload(payload, currentResourceReadings: false)
                refreshAfterStaleReport(payload)
                return true
            }
        }
        if services.session.acceptsCurrentReply(reply), let payload = reply.success ? reply.result : reply.state,
           payload[WorkbenchState.payloadKey] != nil {
            let notice = (payload[WorkbenchState.payloadKey] as? [String: Any])?["notice"] as? [String: Any]
            // Failure may present only a warning, never a success. The complete
            // report and the original transport outcome keep their authority.
            guard reply.success || notice?["tone"] as? String == "warning" else { return false }
            applyBackendPayload(payload, currentResourceReadings: true, acceptingMetricGrants: reply.success)
            if reply.success, !unreadableState, state != nil {
                acceptedWorkbenchReceiptID = reply.requestID
                metricReceipt = MetricReceipt(process: reply.processTargetIdentifier)
                // The model has finished applying this report, and the receipt
                // callback/queue gets to settle before any deferred intent.
                DispatchQueue.main.async { [weak self] in self?.flushPendingMetricIntents(after: reply) }
            } else {
                metricReceipt = nil
            }
            if let notice = state?.notice, !unreadableState {
                let tone: TrainerFeedbackTone = switch notice.tone {
                case .success: .success
                case .information: .information
                case .warning: .warning
                }
                services.feedback.suppressNextStatus(error: !reply.success)
                services.feedback.present(notice.text.token, tone: tone)
            }
            return true
        }
        return false
    }

    /// A transport-successful reply is not necessarily an admissible complete workbench receipt.
    func acceptsWorkbenchReceipt(_ reply: BackendReply) -> Bool {
        reply.success && services.session.acceptsCurrentReply(reply) && acceptedWorkbenchReceiptID == reply.requestID
    }

    func receiptFeedback(_ reply: BackendReply, expecting expectation: WorkbenchState.ReceiptExpectation) -> WorkbenchState.ShortcutFeedback {
        guard acceptsWorkbenchReceipt(reply) else { return .unconfirmed }
        let evidence: WorkbenchState.ReceiptExpectation
        if case .action = expectation, commands.rule(for: reply.command)?.pureObservation == true { evidence = .observation }
        else { evidence = expectation }
        let result = reply.result
        return evidence.confirm(result?[WorkbenchState.payloadKey] as? [String: Any],
            independent: reply.isIndependentTargetReply, awaitingRuntime: following.runtimeReadiness != nil,
            profileResult: result)
    }

    private func presentOperationFeedback(_ reply: BackendReply, expecting expectation: WorkbenchState.ReceiptExpectation,
                                          announceSuccess: Bool) {
        let outcome = receiptFeedback(reply, expecting: expectation)
        if acceptsWorkbenchReceipt(reply), let notice = state?.notice {
            // Keep specific warnings and action/observation notices. A
            // positive notice cannot turn a contradictory typed receipt into
            // success (a compatible older Pack may report another action).
            if outcome != .unconfirmed || notice.tone == .warning { return }
            switch expectation {
            case .action, .observation, .disableAll: return
            case .value, .resource, .toggle, .speed, .profile: break
            }
        }
        if !announceSuccess {
            // The speed field and a custom metric notice may present their
            // own confirmed value. An unconfirmed edit still needs a warning.
            switch expectation {
            case .speed: guard outcome == .deferred || outcome == .unconfirmed else { return }
            case .value, .resource, .toggle: guard outcome == .unconfirmed else { return }
            case .action, .observation, .profile, .disableAll: return
            }
        }
        if case .profile = expectation, outcome == .completed || outcome == .deferred {
            services.feedback.present("host.profile.notice.loaded", tone: outcome == .completed ? .success : .information)
            return
        }
        switch outcome {
        case .completed, .enabled, .disabled:
            services.feedback.present("host.backend.notice.completed", tone: .success)
        case .deferred:
            services.feedback.present("host.backend.notice.deferred", tone: .information)
        case .unconfirmed:
            services.feedback.present("host.backend.notice.unconfirmed", tone: .warning)
        }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, currentResourceReadings: true)
    }

    private func applyBackendPayload(_ payload: [String: Any], currentResourceReadings: Bool,
                                     acceptingMetricGrants: Bool = false) {
        defer { settlePickers() }
        acceptedWorkbenchReceiptID = nil
        // A successful replacement will publish its final eligibility when
        // validation completes. Never publish a transient loss in between.
        if !acceptingMetricGrants { metricReceipt = nil }
        guard var report = payload[WorkbenchState.payloadKey] else { return }
        if !currentResourceReadings, var raw = report as? [String: Any],
           var controls = raw["controls"] as? [String: Any] {
            for editor in workbench.resourceEditors { controls.removeValue(forKey: editor.id) }
            raw["controls"] = controls
            report = raw
        }
        do {
            var next = try TrainerJSON.decode(WorkbenchState.self, exact: report)
            let controls = (report as! [String: Any])["controls"] as! [String: [String: Any]]
            for (id, raw) in controls {
                // A null setting and an omitted native reading are distinct.
                if raw["value"] is NSNull { next.controls[id]!.value = .null }
                let control = next.controls[id]!
                if let readback = control.readback, let value = readback.value,
                   (readback.kind != .configured && readback.kind != .coefficient) || value.numberText == nil {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid reported coefficient for \(id)"))
                }
                if [control.ceiling, control.minimum, control.maximum].compactMap({ $0 }).contains(where: { $0.numberText == nil }) {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid reported bounds for \(id)"))
                }
            }
            if !currentResourceReadings {
                next.connected = connected
                next.waiting = state?.waiting
                for editor in workbench.resourceEditors { next.controls[editor.id] = state?.controls[editor.id] }
            }
            var catalogs = liveResourceCatalogs.values
            let ownerChanged = currentResourceReadings && resourceConnected.map { $0 != next.connected } == true
            let owner = resourceOwner &+ (ownerChanged ? 1 : 0)
            var catalogEvidence = ownerChanged ? [:] : resourceCatalogEvidence
            if ownerChanged {
                for id in Array(catalogs.keys) { catalogs[id]!.verified = false }
            }
            for editor in workbench.resourceEditors where currentResourceReadings {
                guard var report = next.controls[editor.id]?.resource else { continue }
                let raw = controls[editor.id]!["resource"] as! [String: Any]
                let catalog = try reconcileResourceCatalog(editor, report: &report, raw: raw, catalogs: &catalogs, evidence: &catalogEvidence, owner: owner)
                if let catalog, !catalog.containsReadings(report) {
                    if editor.catalog != nil || raw["catalog"] != nil { throw resourceError(editor, "unknown item ID") }
                    // A cache miss must not turn a stale address into a write.
                    catalogs[editor.id]?.verified = false
                    report.items = [:]
                    report.refreshNeeded = true
                }
                next.controls[editor.id]!.resource = report
            }
            try next.check(for: workbench)
            let metricGrantReport = acceptingMetricGrants ? next : nil
            if following.runtimeReadiness != nil, next.connected {
                // Reset acknowledgements and same-process setting replies do
                // not establish a new native scene. Keep their durable settings
                // and session outcome, not the retired runtime controls.
                keepDurableControls(in: &next)
                next.scene = nil
                next.waiting = true
                next.status = state?.status
            }
            next.gameVersion = WorkbenchState.identityToken(next.gameVersion)
            next.runtimeRevision = WorkbenchState.identityToken(next.runtimeRevision)
            if next.connected {
                services.logSink.updateCurrentSessionRuntimeIdentity(gameVersion: next.gameVersion,
                                                                    runtimeRevision: next.runtimeRevision)
            }
            let connectedChanged = next.connected != connected
            let oldScopes = connectedChanged ? [:] : editorInputScopes()
            let parentOwners = pickerParentOwners(in: declaredRows)
            let retainedSelections = connectedChanged ? [:] : ownerRetainedSelections(in: next)
            var retiredEditors = Set<String>()
            if connectedChanged {
                pendingNumeric.replace(with: [:])
                pendingResourceValues.removeAll()
                pendingResourceLocks.removeAll()
                retirePendingMetricIntents(keepingAwaiting: acceptingMetricGrants)
                drafts.replace(with: [:])
                searches.replace(with: [:])
                retireEditorDrafts()
                generation &+= 1
            }
            if let previous = state {
                let retiringMetricIDs = Set(metrics.flatMap { [$0.id, $0.maximumEdit?.id].compactMap { $0 } })
                let retiringLockIDs = Set(metrics.compactMap { $0.lock?.id })
                for id in Set(previous.controls.keys).union(next.controls.keys) {
                    let old = previous.controls[id], new = next.controls[id]
                    if old?.issue == nil, new?.issue != nil, id == speedRow?.id {
                        // A refusal can arrive and clear between repeat ticks.
                        // End this press without replacing the text editor.
                        hotkeys.invalidateHeldPresses()
                    }
                    if (old == nil) != (new == nil) || old?.subject?.identity != new?.subject?.identity
                        || !WorkbenchState.Control.sameBinding(old?.binding, new?.binding)
                        || !WorkbenchState.Control.sameBinding(old?.selectionOwner, new?.selectionOwner)
                        || old?.preEntry != new?.preEntry
                        || (old?.inputEnabled != false) != (new?.inputEnabled != false)
                        || (old?.lockVisible != false) != (new?.lockVisible != false)
                        // A draft/native editor that started from a reading may
                        // never become an unobserved future-owner intent on blur.
                        || (retiringMetricIDs.contains(id) && old?.value?.numberText != nil && new?.value?.numberText == nil)
                        || (retiringLockIDs.contains(id) && old?.value != nil && old?.value != .null
                            && (new?.value == nil || new?.value == .null))
                        || (previous.scene != next.scene && (retiringMetricIDs.contains(id) || retiringLockIDs.contains(id))) {
                        // An input that goes and comes back may belong to another item, like its action.
                        if let editor = workbench.editors.first(where: { editor in
                            editor.inputs.contains(where: { $0.id == id }) || editor.rows.contains(where: { $0.id == id })
                        }) {
                            if retiredEditors.insert(editor.id).inserted {
                                for row in editor.rows {
                                    bindingRevisions.advance(row.id)
                                    pendingNumeric[row.id] = nil
                                    dropDrafts(of: row.id)
                                }
                                for input in editor.inputs where input.preference == nil {
                                    retainedChoiceValues[input.preferenceKey] = nil
                                }
                            }
                        } else {
                            let owner = declaredRows.first { $0.inputs.contains { $0.id == id } }?.id ?? id
                            bindingRevisions.advance(owner)
                            pendingToggles[owner] = nil
                            pendingNumeric[owner] = nil
                            if owner == speedRow?.id { pendingSpeed = nil }
                            dropDrafts(of: owner)
                        }
                    } else if previous.frozenChoices(id) != next.frozenChoices(id),
                              let owner = declaredRows.first(where: { $0.inputs.contains { $0.id == id } })?.id {
                        // Only this input changed ownership; do not forget which group was picked.
                        bindingRevisions.advance(owner)
                        drafts[id] = nil
                    }
                }
            }
            for editor in workbench.resourceEditors {
                let old = state?.controls[editor.id]?.resource, new = next.controls[editor.id]?.resource
                let before = state?.controls[editor.id], after = next.controls[editor.id]
                if liveResourceCatalogs.values[editor.id] != catalogs[editor.id] ||
                    (old == nil) != (new == nil) ||
                    before?.issue != after?.issue {
                    bindingRevisions.advance(editor.id)
                    pendingResourceValues.removeAll { $0.editor == editor.id }
                    pendingResourceLocks.removeAll { $0.editor == editor.id }
                }
                for item in Set(old?.items.keys.map { $0 } ?? []).union(new?.items.keys.map { $0 } ?? []) {
                    let previous = old?.items[item], current = new?.items[item]
                    if previous?.locked != current?.locked {
                        resourceLockRevisions.advance(.init(editor: editor.id, item: item))
                    }
                    if (previous == nil) != (current == nil) || previous?.issue != current?.issue ||
                        !WorkbenchState.Control.sameBinding(previous?.binding, current?.binding) ||
                        (previous?.value == nil) != (current?.value == nil) {
                        resourceRevisions.advance(.init(editor: editor.id, item: item))
                        let key = ResourceIntentKey(editor: editor.id, item: Data(item.utf8))
                        pendingResourceValues[key] = nil
                        pendingResourceLocks[key] = nil
                    }
                }
            }
            liveResourceCatalogs.replace(with: catalogs)
            if currentResourceReadings {
                resourceOwner = owner
                resourceConnected = next.connected
                resourceCatalogEvidence = catalogEvidence
            }
            if let question = management.confirming,
               question.generation != controlGeneration(question.entry.id) || next.controls[question.entry.id]?.issue != nil {
                cancelMaintenance()
            }
            if next.waiting == true, !waiting { following.connects = true }
            if !pendingLocalDisableAll { settings = next.settings ?? settings }
            for input in declaredRows.flatMap(\.inputs) where input.retainsOwnerChoice {
                retainedChoiceValues[input.preferenceKey] = retainedSelections[input.preferenceKey]
                // A missing owner or a retired selected option may not reappear
                // as a cached draft, even with unchanged action bindings.
                if retainedSelections[input.preferenceKey] == nil { drafts[input.id] = nil }
            }
            if state != next {
                state = next
                findChoices()
                retireChangedEditorScopes(oldScopes, excluding: retiredEditors)
            }
            if !connectedChanged { retireChangedPickerParents(parentOwners, in: declaredRows) }
            unreadableState = false
            retireInvalidMetricIntents(awaitingReport: metricGrantReport)
            if let asked = actionQuestion,
               asked.generation != controlGeneration(asked.row.id) || next.controls[asked.row.id]?.issue != nil
                || asked.intent != actionIntent(asked.row) {
                cancelActionQuestion(asked.id)
            }
            unreadableState = false
            if currentResourceReadings { askedAfterStaleReply = false }
        } catch {
            invalidateReport("Unreadable workbench state: \(error)")
        }
    }

    private func invalidateReport(_ diagnostic: String) {
        retire(newResourceOwner: false)
        unreadableState = true
        services.logSink.append(diagnostic)
    }

    /// A reply about an earlier process is not shown, but its command may have
    /// changed a setting. Ask once: a second stale answer means that the Host and
    /// the Worker see different processes, and asking again would never end.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        acceptedWorkbenchReceiptID = nil
        metricReceipt = nil
        // An expected first-process acquisition may have retired a racing
        // request. Its reply grants no authority; the next complete current
        // receipt must still echo the token to claim the draft.
        retirePendingMetricIntents(keepingAwaiting: true)
        refreshAfterStaleReport(payload)
    }

    private func refreshAfterStaleReport(_ payload: [String: Any]) {
        if following.runtimeReadiness != nil {
            if following.runtimeReadiness == .readyToRead {
                following.signalled = true
                askAfterSignal()
            }
            return
        }
        guard payload[WorkbenchState.payloadKey] != nil, following.hasQuestion || !askedAfterStaleReply,
              transportActionsEnabled else { return }
        // A signal that retired the reply is no such disagreement. This question answers it too.
        if !following.hasQuestion { askedAfterStaleReply = true }
        refresh(following.takeQuestion())
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        let selected = readsWithoutLiveTarget ? workbench.session.localQuit ?? workbench.session.quit : workbench.session.quit
        guard let quit = selected, status.backendAvailable, issue(quit) == nil else { completion(); return }
        send(quit, operation: "host.disableAll", announceSuccess: false, completion: { _ in completion() })
    }

    // MARK: Resource editors

    func retireResourceCatalogAuthority(newOwner: Bool = true) {
        if newOwner {
            resourceOwner &+= 1
            resourceConnected = nil
            resourceCatalogEvidence = [:]
        }
        for editor in workbench.resourceEditors {
            // Retain only directory metadata: even a sealed static directory
            // does not authorize readings or writes after owner retirement.
            liveResourceCatalogs[editor.id]?.verified = false
            state?.controls[editor.id]?.resource?.items = [:]
            state?.controls[editor.id]?.binding = nil
            bindingRevisions.advance(editor.id)
        }
        pendingResourceValues.removeAll()
        pendingResourceLocks.removeAll()
        resourceRefreshes.removeAll()
    }

    private func resourceError(_ editor: GamePackWorkbench.ResourceEditor, _ detail: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Resource \(editor.id): \(detail)"))
    }

    private func reconcileResourceCatalog(_ editor: GamePackWorkbench.ResourceEditor,
                                          report: inout WorkbenchState.ResourceObservation, raw: [String: Any],
                                          catalogs: inout [String: LiveResourceCatalog],
                                          evidence: inout [String: [Data: GamePackWorkbench.ResourceCatalog]],
                                          owner: UInt64) throws -> GamePackWorkbench.ResourceCatalog? {
        if let staticCatalog = workbench.catalog(for: editor) {
            guard report.catalog == nil, report.catalogVersion == nil else { throw resourceError(editor, "unexpected dynamic catalog") }
            return staticCatalog
        }
        if let token = report.catalogVersion {
            let version = Data(token.utf8)
            guard !version.isEmpty else { throw resourceError(editor, "empty catalog version") }
            if report.catalog != nil {
                // Preserve the original parameter kinds; JSONSerialization by itself
                // can erase the distinction between an integer and an integral real.
                guard case .object(let catalog) = try BackendValue(raw["catalog"]!),
                      case .array(let items)? = catalog["items"] else { throw resourceError(editor, "invalid catalog") }
                for item in items {
                    guard case .object(let item) = item, case .object(let params)? = item["params"],
                          params.values.allSatisfy({ value in
                              switch value {
                              case .bool, .string, .integer: true
                              case .unsigned(let value): Int(exactly: value) != nil
                              default: false
                              }
                          }) else { throw resourceError(editor, "invalid catalog parameter") }
                }
                let data = try JSONSerialization.data(withJSONObject: raw["catalog"]!)
                let directory = try GamePackWorkbench.ResourceCatalog.validated(data, editor: editor)
                if let previous = evidence[editor.id]?[version], !previous.matches(directory) {
                    throw resourceError(editor, "catalog changed without a new version")
                }
                evidence[editor.id, default: [:]][version] = directory
                catalogs[editor.id] = .init(version: version, catalog: directory, verified: true, owner: owner)
                report.catalog = nil // Subsequent readings do not need to retain the directory.
            } else if catalogs[editor.id]?.version != version {
                catalogs[editor.id] = .init(version: version, catalog: evidence[editor.id]?[version], owner: owner)
            }
            if catalogs[editor.id]?.verified != true || catalogs[editor.id]?.owner != owner {
                report.items = [:]
                report.refreshNeeded = true
            }
            return catalogs[editor.id]?.catalog
        }
        guard report.catalog == nil else { throw resourceError(editor, "unversioned catalog") }
        catalogs[editor.id]?.verified = false
        if !report.items.isEmpty {
            report.items = [:]
            report.refreshNeeded = true
        }
        // Keep names while detached. Without a version and current readings no
        // address from this cache can be used as authority for an edit.
        return catalogs[editor.id]?.catalog
    }

    func resourceCatalog(_ editor: GamePackWorkbench.ResourceEditor) -> GamePackWorkbench.ResourceCatalog? {
        workbench.catalog(for: editor) ?? liveResourceCatalogs[editor.id]?.catalog
    }

    /// Which directory the items are from, not what they hold.
    struct ResourceCatalogIdentity: Hashable {
        let owner: UInt64
        let panelGeneration: UInt64
        let version: Data?
    }

    func resourceCatalogIdentity(_ editor: GamePackWorkbench.ResourceEditor) -> ResourceCatalogIdentity {
        .init(owner: resourceOwner, panelGeneration: controlGeneration(editor.id), version: editor.catalog == nil ? liveResourceCatalogs[editor.id]?.version : nil)
    }

    /// Search is a local destination. It never refreshes the Worker or authorizes an edit.
    func revealResource(_ editor: GamePackWorkbench.ResourceEditor, item: String) {
        guard resourceCatalog(editor)?.items.contains(where: { $0.id == item }) == true else { return }
        resourceReveals[editor.id] = .init(item: item)
    }

    func resourceReveal(_ editor: GamePackWorkbench.ResourceEditor) -> ResourceReveal? { resourceReveals[editor.id] }

    func consumeResourceReveal(_ editor: GamePackWorkbench.ResourceEditor, _ reveal: ResourceReveal) -> String? {
        guard resourceReveals[editor.id] == reveal else { return nil }
        resourceReveals.removeValue(forKey: editor.id)
        return resourceCatalog(editor)?.items.contains(where: { $0.id == reveal.item }) == true ? reveal.item : nil
    }

    func resourceGeneration(_ editor: GamePackWorkbench.ResourceEditor, item: String) -> UInt64 {
        controlGeneration(editor.id) &+ (resourceRevisions[.init(editor: editor.id, item: item)] ?? 0)
    }

    func resourceLockGeneration(_ editor: GamePackWorkbench.ResourceEditor, item: String) -> UInt64 {
        resourceGeneration(editor, item: item) &+ (resourceLockRevisions[.init(editor: editor.id, item: item)] ?? 0)
    }

    func resourceReading(_ editor: GamePackWorkbench.ResourceEditor, item: String) -> WorkbenchState.ResourceItem? {
        resourceReadings[.init(editor: editor.id, item: item)]
    }

    func hasAmount(_ item: String, in editor: GamePackWorkbench.ResourceEditor) -> Bool {
        reportedResourceItems[editor.id]?.contains(item) == true
    }

    func resourcePanelIssue(_ editor: GamePackWorkbench.ResourceEditor) -> TrainerTextToken? {
        let amountReason = issue(editor.action, afterBarrier: true)
        if let amountReason, editor.lock.map({ issue($0, afterBarrier: true) != nil }) != false { return amountReason }
        guard let control = reportedControl(editor.id), let readings = control.resource else { return .notReported }
        if let reason = control.issue { return reason.token }
        if readings.refreshNeeded == true || resourceRefreshes[editor.id] != nil { return .busy }
        return resourceCatalog(editor)?.items.contains {
            resourceIssue(editor, item: $0.id) == nil ||
                (editor.lock != nil && resourceIssue(editor, item: $0.id, lock: true) == nil)
        } == true ? nil : readings.missingIssue?.token ?? .notReported
    }

    // Search can ask about every item in one pass. A sealed directory is
    // fixed, and a Worker directory is immutable within its owner and version.
    // Check that identity at use time, even during a report's notifications.
    private func resourceEntry(_ editor: GamePackWorkbench.ResourceEditor, item: String) -> GamePackWorkbench.ResourceCatalog.Item? {
        guard let items = resourceCatalog(editor)?.items else { return nil }
        // Panel readiness and the default selection often need only the first item.
        if let first = items.first, first.id == item { return first }
        let live = editor.catalog == nil ? liveResourceCatalogs[editor.id] : nil
        let index: ResourceItemOffsets
        if let current = resourceItemOffsets[editor.id], current.owner == live?.owner, current.version == live?.version {
            index = current
        } else {
            // Validation guarantees unique IDs. Keep offsets only, so the
            // actual parameters always come from the current directory.
            index = .init(owner: live?.owner, version: live?.version,
                          byID: Dictionary(uniqueKeysWithValues: items.indices.lazy.map { (items[$0].id, $0) }))
            resourceItemOffsets[editor.id] = index
        }
        guard let offset = index.byID[item], items.indices.contains(offset), items[offset].id == item else { return nil }
        return items[offset]
    }

    private func resourceParameters(_ editor: GamePackWorkbench.ResourceEditor, item: String, action: Action) -> [String: Any]? {
        guard let entry = resourceEntry(editor, item: item),
              let panel = reportedControl(editor.id), let observed = resourceReading(editor, item: item) else { return nil }
        let request = action.request(connected: connected)
        var params: [String: Any] = request.params.mapValues(\.foundation)
        for (key, value) in entry.params {
            guard params[key] == nil, key != request.valueParam else { return nil }
            params[key] = value.foundation
        }
        for binding in [panel.binding, observed.binding].compactMap({ $0 }) {
            for (key, value) in binding {
                guard params[key] == nil, key != request.valueParam else { return nil }
                params[key] = value.foundation
            }
        }
        return params
    }

    func resourceIssue(_ editor: GamePackWorkbench.ResourceEditor, item: String, lock: Bool = false, afterBarrier: Bool = true) -> TrainerTextToken? {
        let action = lock ? editor.lock : editor.action
        guard let action else { return .notReported }
        if let issue = issue(action, afterBarrier: afterBarrier) { return issue }
        guard let panel = reportedControl(editor.id), let observation = panel.resource else { return .notReported }
        if let issue = panel.issue { return issue.token }
        if observation.refreshNeeded == true || resourceRefreshes[editor.id] != nil { return .busy }
        if editor.catalog == nil {
            guard let catalog = liveResourceCatalogs[editor.id], catalog.verified, catalog.owner == resourceOwner,
                  observation.catalogVersion?.utf8.elementsEqual(catalog.version) == true else { return .notReported }
        }
        guard let reading = resourceReading(editor, item: item) else { return observation.missingIssue?.token ?? .notReported }
        if let issue = reading.issue { return issue.token }
        if lock {
            guard reading.locked != nil else { return .notReported }
        } else {
            guard let value = reading.value else { return .notReported }
            guard editor.count.holds(value) else { return .precision }
        }
        guard resourceParameters(editor, item: item, action: action) != nil else { return .init(key: "host.workbench.unreadable") }
        return nil
    }

    func setResource(_ editor: GamePackWorkbench.ResourceEditor, item: String, to value: Double, generation: UInt64) {
        guard editor.count.bounds(capacity: nil)?.contains(value) == true,
              !editor.count.whole || value.rounded() == value else { return }
        let key = ResourceIntentKey(editor: editor.id, item: Data(item.utf8))
        let observed = resourceReading(editor, item: item)?.value
        let expected = BackendValue(number: value)
        guard !Self.sameNumericValue(pendingResourceValues[key]?.visible ?? observed, expected) else { return }
        let followsEdit = pendingResourceValues[key] != nil
        let request = TrainerDesiredIntents.enqueue(expected, in: &pendingResourceValues[key], acknowledged: observed)
        changeResource(editor, item: item, value: expected, lock: false, generation: generation,
                       when: { followsEdit || !Self.sameNumericValue($0?.value, expected) },
                       completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingResourceValues[key]) }
        })
    }

    func resourceLockPresentation(_ editor: GamePackWorkbench.ResourceEditor, item: String) -> TrainerFeaturePresentation {
        let reading = resourceReading(editor, item: item)
        let key = ResourceIntentKey(editor: editor.id, item: Data(item.utf8))
        return .init(acknowledged: reading?.locked == true, pending: pendingResourceLocks[key],
                     supported: reading?.locked != nil, connected: connected, observedActive: reading?.active == true,
                     canActivate: connected, unavailableReason: resourceIssue(editor, item: item, lock: true))
    }

    func toggleResourceLock(_ editor: GamePackWorkbench.ResourceEditor, item: String, locked: Bool, generation: UInt64) {
        let key = ResourceIntentKey(editor: editor.id, item: Data(item.utf8))
        guard pendingResourceLocks[key] == nil else { return }
        let request = TrainerDesiredIntents.enqueue(!locked, in: &pendingResourceLocks[key], acknowledged: locked)
        changeResource(editor, item: item, value: .bool(!locked), lock: true, generation: generation, when: { $0?.locked == locked },
                       completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingResourceLocks[key]) }
        })
    }

    /// A queued resource action keeps its exact owner and required reading,
    /// whether it edits the amount or toggles the lock.
    private func changeResource(_ editor: GamePackWorkbench.ResourceEditor, item: String, value: BackendValue,
                                lock: Bool, generation: UInt64, when matches: @escaping (WorkbenchState.ResourceItem?) -> Bool,
                                completion: @escaping (Bool) -> Void) {
        func admitted(_ model: TrainerPackModel, afterBarrier: Bool) -> Bool {
            let current = lock ? model.resourceLockGeneration(editor, item: item) : model.resourceGeneration(editor, item: item)
            return generation == current && model.resourceIssue(editor, item: item, lock: lock, afterBarrier: afterBarrier) == nil
                && matches(model.resourceReading(editor, item: item))
        }
        let action = lock ? editor.lock : editor.action
        guard admitted(self, afterBarrier: true), let action,
              var params = resourceParameters(editor, item: item, action: action) else { completion(false); return }
        let request = action.request(connected: connected)
        params[request.valueParam!] = value.foundation
        send(request.command, params: params, operation: editor.title, interaction: lock ? .barrier : .queuedEdit,
             receiptExpectation: .resource(editor.id, item: item, expected: value, lock: lock), canDispatch: { [weak self] in
            guard let self, !self.following.ending else { return false }
            return admitted(self, afterBarrier: false)
        }, completion: completion)
    }

    private func refreshResources() {
        for editor in workbench.resourceEditors { refreshResource(editor) }
    }

    private func refreshResource(_ editor: GamePackWorkbench.ResourceEditor, forNewOwner: Bool = false) {
        guard !following.ending, state?.controls[editor.id]?.resource?.refreshNeeded == true, resourceRefreshes[editor.id] == nil,
              let refresh = editor.refresh, issue(refresh) == nil,
              // A read of the running game has nothing to ask before Connect, whose
              // reply starts it. Its refusal would only flash in the sidebar.
              connected || commands.rule(for: refresh.request(connected: false).command)?.requiresTrustedTarget(connected: false) != true
        else { return }
        let token = UUID(), owner = state?.controls[editor.id]?.binding, target = services.targetObservation
        resourceRefreshes[editor.id] = token
        let request = refresh.request(connected: connected)
        send(request.command, params: request.params.mapValues(\.foundation), operation: editor.title,
             interaction: .observation, announceSuccess: false, coalesceKey: "pack.resource.\(editor.id)", completion: { [weak self] success in
            guard let self, self.resourceRefreshes[editor.id] == token else { return }
            self.resourceRefreshes[editor.id] = nil
            // Another owner can arrive while its predecessor is read. It gets one read of its own.
            if success, !forNewOwner, target == self.services.targetObservation,
               !WorkbenchState.Control.sameBinding(owner, self.state?.controls[editor.id]?.binding) {
                self.refreshResource(editor, forNewOwner: true)
            }
        })
    }

    // MARK: Controls

    /// Core answers for the Worker, target ownership and an unknown outcome.
    /// A control, its lock button, its shortcut and its search result all read this.
    func issue(_ action: Action, afterBarrier: Bool = false) -> TrainerTextToken? {
        issue(action.request(connected: connected).command, afterBarrier: afterBarrier)
    }

    func issue(_ command: String, afterBarrier: Bool, repeatable: Bool = false) -> TrainerTextToken? {
        if let failure = admission.issue(forCommandName: command, using: commands, connected: connected) { return failure }
        guard afterBarrier else { return nil }
        return (repeatable ? !permitsRepeatableAction : blocksAction) ? .busy : nil
    }

    /// Only explicit, owned runtime one-shots may join this FIFO. A modal
    /// choice on the same button still reserves the ordinary barrier.
    private func repeatableAction(_ row: Row) -> Bool {
        guard row.repeatable || row.repeatableChoice != nil,
              connected, !binding(row.id).isEmpty,
              commands.rule(for: row.action.request(connected: true).command)?.requiresTrustedTarget(connected: true) == true else { return false }
        let intent = actionIntent(row)
        guard (!intent.latched || reviewedAdjustments.contains(row.id)), !intent.destructive else { return false }
        if let id = row.repeatableChoice, let input = row.inputs.first(where: { $0.id == id }),
           case .string(let selected) = value(of: input, in: row) {
            return choices(input, in: row).contains { $0.id == selected && $0.repeatable == true && $0.isEnabled }
        }
        return row.repeatable
    }

    /// An edit in flight can pause a hold. A control refusal retires it.
    var admitsSpeed: Bool {
        guard let row = speedRow, let control = reportedControl(row.id), control.issue == nil else { return false }
        return issue(row.action) == nil
    }

    /// Why a control cannot be used. A control the Worker does not report stays
    /// unavailable: Core never assumes a value for it.
    func unavailableReason(_ id: String, _ action: Action?, inputs: [Input] = [], hasReading: Bool, repeatable: Bool = false) -> TrainerTextToken? {
        if let action, let issue = issue(action.request(connected: connected).command, afterBarrier: true, repeatable: repeatable) { return issue }
        guard let control = reportedControl(id) else { return .notReported }
        if let issue = control.issue { return issue.token }
        guard hasReading else { return .notReported }
        if let request = action?.request(connected: connected), let binding = control.binding {
            // The binding belongs to the Worker. No constant, input or new value
            // is allowed to replace a parameter carrying its identity.
            let sent = Array(request.params.keys) + inputs.map(\.param) + [request.valueParam].compactMap { $0 }
            if sent.contains(where: { binding[$0] != nil }) { return TrainerTextToken(key: "host.workbench.unreadable") }
        }
        return nil
    }

    func pendingMetricTarget(_ id: String) -> Double? { pendingMetricTargets[id]?.value }

    private func metricScope(_ id: String) -> MetricIntentScope? {
        guard let control = reportedControl(id) else { return nil }
        let target = services.targetObservation
        return .init(generation: controlGeneration(id), observation: services.session.currentTargetObservationID,
                     target: target, connected: connected, binding: control.binding, subject: control.subject?.id,
                     scene: reportedScene, grant: control.preEntry, permitsLateLaunch: target.launchGeneration == 0)
    }

    private var deferredMetricAdmission: Bool {
        !following.ending && !unreadableState && !pendingLocalDisableAll
            && workerUsable && !readsWithoutLiveTarget
            && !isHeld
    }

    private func scopeIsCurrent(_ scope: MetricIntentScope, id: String, independent: Bool = false) -> Bool {
        guard (!scope.awaitingOwner || independent), !following.ending, !unreadableState,
              workerUsable,
              independent || deferredMetricAdmission, let now = metricScope(id), now.generation == scope.generation,
              now.observation == scope.observation, now.target == scope.target, now.connected == scope.connected,
              now.subject == scope.subject, now.scene == scope.scene, now.grant == scope.grant,
              (now.binding == nil) == (scope.binding == nil),
              WorkbenchState.Control.sameBinding(now.binding, scope.binding),
              reportedControl(id)?.inputEnabled != false, reportedControl(id)?.issue == nil else { return false }
        return true
    }

    private func awaitingGrantMatches(_ scope: MetricIntentScope, id: String, report: WorkbenchState) -> Bool {
        guard scope.awaitingOwner, deferredMetricAdmission, scope.target == services.targetObservation,
              let control = report.controls[id], control.subject == nil, control.issue == nil,
              control.inputEnabled != false, control.preEntry?.token == scope.grant?.token else { return false }
        return true
    }

    private func compatibleMetricScopes(_ first: MetricIntentScope, _ second: MetricIntentScope) -> Bool {
        if first.awaitingOwner || second.awaitingOwner || first.grant != nil || second.grant != nil {
            guard let token = first.grant?.token, token == second.grant?.token else { return false }
        }
        return first.target == second.target && (first.awaitingOwner || second.awaitingOwner || first.scene == second.scene)
    }

    private var hasAcceptedMetricProcess: Bool {
        guard let pid = services.targetObservation.processIdentifier,
              services.targetObservation.runningProcessIdentifiers == [pid] else { return false }
        return currentMetricReceipt?.process == Int(pid)
    }

    private func durableOfflineMetric(_ id: String, action: Action) -> Bool {
        !connected && reportedControl(id)?.binding?.isEmpty != false
            && reportedControl(id)?.subject == nil
            && commands.rule(for: action.request(connected: false).command)?.supportsOfflineIntent == true
    }

    private func explicitUnsetSetting(_ id: String) -> Bool {
        guard connected, hasAcceptedMetricProcess, deferredMetricAdmission,
              let control = reportedControl(id) else { return false }
        return control.preEntry?.phase == .eligibleOwner && control.binding?.isEmpty == false
            && control.value == .null && control.readback?.kind == .setting
    }

    /// Bound-owner local staging and positive acquisition drafts share the
    /// same entry point. Explicit durable commands still settle directly.
    private func preEntryIssue(_ id: String, action: Action) -> TrainerTextToken? {
        guard !following.ending, !unreadableState, currentMetricReceipt != nil, let control = reportedControl(id) else { return .notReported }
        if let issue = control.issue { return issue.token }
        guard control.inputEnabled != false else { return .notReported }
        if let issue = issue(action, afterBarrier: true) { return issue }
        let request = action.request(connected: connected)
        if durableOfflineMetric(id, action: action) { return nil }
        guard deferredMetricAdmission else { return .notReported }
        if control.preEntry?.phase == .awaitingOwner {
            let target = services.targetObservation
            if target.isRunning {
                guard let pid = target.processIdentifier, target.runningProcessIdentifiers == [pid] else { return .notReported }
            } else if !target.runningProcessIdentifiers.isEmpty || target.processIdentifier != nil { return .notReported }
            // Verify the actual eventual live command too, not just an
            // alternate offline route. No binding or command is sent yet.
            let live = action.request(connected: true)
            return admission.issue(forCommandName: live.command, using: commands, connected: true)
        }
        guard connected, let binding = control.binding, !binding.isEmpty,
              control.preEntry?.phase != .eligibleOwner || hasAcceptedMetricProcess else { return .notReported }
        let sent = Array(request.params.keys) + [request.valueParam].compactMap { $0 }
        return sent.contains(where: { binding[$0] != nil }) ? .init(key: "host.workbench.unreadable") : nil
    }

    func metricEditIssue(_ metric: Metric) -> TrainerTextToken? {
        guard !following.ending, let edit = metric.edit, reportedControl(metric.id)?.inputEnabled != false else { return .notReported }
        if pendingMetricTargets[metric.id]?.submitted != nil { return .busy }
        if reading(metric) != nil {
            return unavailableReason(metric.id, edit.action, hasReading: true) ?? editReason(metric)
        }
        return preEntryIssue(metric.id, action: edit.action)
    }

    func unavailableReason(_ metric: Metric) -> TrainerTextToken? {
        unavailableReason(metric.id, metric.edit?.action, hasReading: reading(metric) != nil)
            ?? editReason(metric)
    }

    func unavailableReason(_ row: Row) -> TrainerTextToken? {
        if case .action = row.kind, following.ending { return .busy }
        let hasReading = switch row.kind {
        case .toggle: chosen(row.id) != nil
        case .percent(let percent): reading(row.id) != nil || (percent.resetsToNative && reportedControl(row.id)?.value == .null)
        case .speed: reading(row.id) != nil
        case .action, .select: true // These need a control report, not a scalar value.
        }
        if let reason = unavailableReason(row.id, row.action, inputs: row.inputs, hasReading: hasReading,
                                          repeatable: repeatableAction(row)) { return reason }
        switch row.kind {
        case .toggle: return nil
        case .percent(let percent) where percent.resetsToNative && reportedControl(row.id)?.value == .null: return nil
        // A declared reset is the game's own rate, also when it lies outside the range the player can type.
        case .percent(let percent) where percent.reset != nil && number(row.id) == percent.reset: return nil
        case .percent, .speed: return percentage(row)?.isEditable == true ? nil : .precision
        case .select: return choices(row.id).isEmpty ? .nothingToChoose : nil
        case .action(_, let inputs):
            if let subject = row.subjectInput {
                if let issue = selectedSubjectAction(row)?.issue { return issue.token }
                guard selectedSubjectAction(row)?.hidden != true, let input = inputs.first(where: { $0.id == subject }),
                      case .string(let selected) = value(of: input, in: row),
                      reportedControl(row.id)?.admitsSubject(selected) == true else { return .nothingToChoose }
            }
            return inputs.lazy.compactMap {
                if self.inputOmitted($0, in: row) { return nil }
                return self.resolvedInput($0, in: row)?.issue?.token
                    ?? self.unavailableReason($0.id, nil, hasReading: true) ?? self.missingReason($0, in: row)
            }.first ?? (changesNothing(row) ? .unchanged : nil)
        }
    }

    /// Nil without a reading that a `Double` holds exactly. That is neither zero nor a default.
    func number(_ id: String) -> Double? { reportedControl(id)?.value?.number }

    private func chosen(_ id: String) -> Bool? {
        if case .bool(let value)? = reportedControl(id)?.value { value } else { nil }
    }

    func togglePresentation(_ row: Row) -> TrainerFeaturePresentation {
        togglePresentation(id: row.id, reason: unavailableReason(row))
    }

    func lockPresentation(_ lock: Metric.Lock) -> TrainerFeaturePresentation {
        let preArmed = pendingUnobservedLocks[lock.id] != nil
        if !preArmed, chosen(lock.id) != nil {
            return togglePresentation(id: lock.id, reason: lockIssue(lock))
        }
        if let pending = pendingToggles[lock.id] {
            return TrainerFeaturePresentation(acknowledged: false, pending: pending, connected: connected,
                                              observedActive: false, dormant: true, canActivate: false, unavailableReason: .busy)
        }
        let reason = unobservedLockIssue(lock)
        return TrainerFeaturePresentation(
            acknowledged: preArmed, pending: nil, supported: preArmed || reason == nil,
            connected: connected, observedActive: false, dormant: preArmed,
            canActivate: false, unavailableReason: preArmed ? nil : reason
        )
    }

    private func liveLockIssue(_ lock: Metric.Lock) -> TrainerTextToken? {
        guard !following.ending, reportedControl(lock.id)?.inputEnabled != false,
              let metric = metrics.first(where: { $0.lock?.id == lock.id }),
              reportedControl(metric.id)?.lockVisible != false else { return .notReported }
        return unavailableReason(lock.id, lock.action, hasReading: chosen(lock.id) != nil)
    }

    private func unobservedLockIssue(_ lock: Metric.Lock) -> TrainerTextToken? {
        guard let metric = metrics.first(where: { $0.lock?.id == lock.id }), let control = reportedControl(metric.id),
              control.inputEnabled != false, control.lockVisible != false else { return .notReported }
        if let issue = control.issue { return issue.token }
        guard let edit = metric.edit else { return .notReported }
        if reading(metric) == nil, let issue = preEntryIssue(metric.id, action: edit.action) { return issue }
        if let parent = metricScope(metric.id), let owner = metricScope(lock.id) {
            guard compatibleMetricScopes(parent, owner) else { return .notReported }
            if let maximum = metric.maximumEdit.flatMap({ pendingMetricTargets[$0.id] }),
               !compatibleMetricScopes(parent, maximum.scope) { return .notReported }
        }
        // An explicitly unset configuration has no target to lock unless the
        // user enters one. Missing ordinary native readings can wait for one.
        if explicitUnsetSetting(metric.id), pendingMetricTargets[metric.id] == nil { return .notReported }
        return preEntryIssue(lock.id, action: lock.action)
    }

    private func hasPendingNumeric(_ metric: Metric) -> Bool {
        pendingMetricTargets[metric.id] != nil || metric.maximumEdit.map { pendingMetricTargets[$0.id] != nil } == true
    }

    private func usesObservedLock(_ lock: Metric.Lock, metric: Metric) -> Bool {
        let visible = pendingToggles[lock.id]?.visible ?? chosen(lock.id)
        return chosen(lock.id) != nil && (visible == true || (!hasPendingNumeric(metric) && reading(metric) != nil))
    }

    private func lockIssue(_ lock: Metric.Lock) -> TrainerTextToken? {
        guard let metric = metrics.first(where: { $0.lock?.id == lock.id }) else { return .notReported }
        return usesObservedLock(lock, metric: metric) ? liveLockIssue(lock) : unobservedLockIssue(lock)
    }

    private func togglePresentation(id: String, reason: TrainerTextToken?) -> TrainerFeaturePresentation {
        let chosen = chosen(id)
        return TrainerFeaturePresentation(
            acknowledged: chosen ?? false,
            pending: pendingToggles[id],
            // Without a reading the switch is dimmed, not shown as off.
            supported: chosen != nil,
            connected: connected,
            observedActive: reportedControl(id)?.active == true,
            dormant: reportedControl(id)?.dormant == true,
            canActivate: connected,
            unavailableReason: reason
        )
    }

    func toggle(_ row: Row, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        toggle(row.id, action: row.action, title: row.title, generation: generation,
               reason: unavailableReason(row), reply: reply, failed: failed, completion: completion)
    }

    func toggle(_ lock: Metric.Lock, title: String, generation: UInt64) {
        guard !following.ending, generation == controlGeneration(lock.id),
              let metric = metrics.first(where: { $0.lock?.id == lock.id }) else { return }
        if pendingUnobservedLocks.removeValue(forKey: lock.id) != nil { return }
        if usesObservedLock(lock, metric: metric) {
            toggle(lock.id, action: lock.action, title: title, generation: generation, reason: liveLockIssue(lock))
            return
        }
        guard unobservedLockIssue(lock) == nil, let parentScope = metricScope(metric.id), let lockScope = metricScope(lock.id) else { return }
        if durableOfflineMetric(lock.id, action: lock.action), !hasPendingNumeric(metric) {
            // The manifest explicitly admits a durable offline command. Do
            // not defer an unbound write to the next connected target.
            guard pendingToggles[lock.id] == nil else { return }
            sendToggleIntent(lock.id, action: lock.action, title: title, desired: true, acknowledged: false,
                             canDispatch: { [weak self] in
                self?.scopeIsCurrent(lockScope, id: lock.id, independent: true) == true
                    && self?.scopeIsCurrent(parentScope, id: metric.id, independent: true) == true
            })
            return
        }
        let maximum = metric.maximumEdit.flatMap { pendingMetricTargets[$0.id] }
        let target = pendingMetricTargets[metric.id]
        pendingUnobservedLocks[lock.id] = .init(metricScope: parentScope, lockScope: lockScope,
            awaitingTarget: target?.submitted, requiredTarget: target?.submitted != nil ? target?.value : nil,
            awaitingMaximum: maximum?.submitted, requiredMaximum: target?.requiredMaximum)
    }

    private func maximumIsCurrent(_ requirement: MaximumRequirement) -> Bool {
        scopeIsCurrent(requirement.scope, id: requirement.id)
            && number(requirement.id)?.bitPattern == requirement.value.bitPattern
    }

    private func lockScopeIsCurrent(_ pending: PendingMetricLock, metric: Metric, lock: Metric.Lock) -> Bool {
        scopeIsCurrent(pending.metricScope, id: metric.id) && scopeIsCurrent(pending.lockScope, id: lock.id)
            && state?.controls[metric.id]?.lockVisible != false
            && (pending.requiredMaximum.map(maximumIsCurrent) ?? true)
    }

    private func retireInvalidMetricIntents(awaitingReport: WorkbenchState? = nil) {
        func valid(_ scope: MetricIntentScope, _ id: String) -> Bool {
            if scope.awaitingOwner {
                return awaitingReport.map { awaitingGrantMatches(scope, id: id, report: $0) } ?? false
            }
            return scopeIsCurrent(scope, id: id)
        }
        for metric in metrics {
            if let maximum = metric.maximumEdit, let staged = pendingMetricTargets[maximum.id],
               !valid(staged.scope, maximum.id) {
                cancelMetricIntents(metric)
            }
            if let target = pendingMetricTargets[metric.id],
               !valid(target.scope, metric.id) || target.requiredMaximum.map(maximumIsCurrent) == false {
                cancelMetricIntents(metric, includingMaximum: false)
            }
            if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id],
               !valid(pending.metricScope, metric.id) || !valid(pending.lockScope, lock.id)
                || (awaitingReport ?? state)?.controls[metric.id]?.lockVisible == false
                || pending.requiredMaximum.map(maximumIsCurrent) == false {
                pendingUnobservedLocks[lock.id] = nil
            }
        }
    }

    /// Claim only the matching first owner in the accepted process-scoped
    /// receipt. A report about a different scope cannot donate today's binding
    /// to yesterday's draft. An eligible setting may still be explicitly unset.
    private func claimAwaitingMetricIntents(after receipt: BackendReply) {
        guard let state, let pid = services.targetObservation.processIdentifier,
              services.targetObservation.runningProcessIdentifiers == [pid],
              receipt.processTargetIdentifier == Int(pid) else { return }
        func claim(_ scope: MetricIntentScope, id: String) -> MetricIntentScope {
            guard scope.awaitingOwner, awaitingGrantMatches(scope, id: id, report: state),
                  state.controls[id]?.preEntry?.phase == .eligibleOwner,
                  let actual = metricScope(id), actual.binding?.isEmpty == false else { return scope }
            return actual
        }
        for metric in metrics {
            if let maximum = metric.maximumEdit, let pending = pendingMetricTargets[maximum.id] {
                pendingMetricTargets[maximum.id]?.scope = claim(pending.scope, id: maximum.id)
            }
            if let pending = pendingMetricTargets[metric.id] {
                pendingMetricTargets[metric.id]?.scope = claim(pending.scope, id: metric.id)
            }
            if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id] {
                pendingUnobservedLocks[lock.id]?.metricScope = claim(pending.metricScope, id: metric.id)
                pendingUnobservedLocks[lock.id]?.lockScope = claim(pending.lockScope, id: lock.id)
            }
        }
    }

    /// A maximum edit is an independent control and receipt. Don't release
    /// a paired current value or lock merely because its maximum was sent.
    private func dispatchMaximum(_ maximum: Metric.MaximumEdit, metric: Metric, staged: PendingMetricTarget) {
        let requirement = MaximumRequirement(id: maximum.id, scope: staged.scope, value: staged.value)
        if number(maximum.id)?.bitPattern == staged.value.bitPattern {
            pendingMetricTargets[maximum.id] = nil
            pendingMetricTargets[metric.id]?.requiredMaximum = requirement
            if let lock = metric.lock { pendingUnobservedLocks[lock.id]?.requiredMaximum = requirement }
            return
        }
        let ticket = UUID()
        pendingMetricTargets[maximum.id] = staged
        pendingMetricTargets[maximum.id]?.submitted = ticket
        pendingMetricTargets[metric.id]?.awaitingMaximum = ticket
        if let lock = metric.lock { pendingUnobservedLocks[lock.id]?.awaitingMaximum = ticket }
        var confirmed = false
        set(maximum.id, maximum.action, to: staged.value, operation: metric.title, canDispatch: { [weak self] in
            guard let self else { return false }
            return self.scopeIsCurrent(staged.scope, id: maximum.id) && self.maximumRejection(maximum, value: staged.value) == nil
        }, reply: { [weak self] reply in
            guard let self, self.acceptsWorkbenchReceipt(reply), !reply.isIndependentTargetReply,
                  self.maximumIsCurrent(requirement) else { return }
            confirmed = true
        }, completion: { [weak self] success in
            guard let self, self.pendingMetricTargets[maximum.id]?.submitted == ticket else { return }
            self.pendingMetricTargets[maximum.id] = nil
            let valid = success && confirmed && self.maximumIsCurrent(requirement)
            if self.pendingMetricTargets[metric.id]?.awaitingMaximum == ticket {
                if valid {
                    self.pendingMetricTargets[metric.id]?.awaitingMaximum = nil
                    self.pendingMetricTargets[metric.id]?.requiredMaximum = requirement
                } else { self.cancelMetricIntents(metric, includingMaximum: false) }
            }
            if let lock = metric.lock, self.pendingUnobservedLocks[lock.id]?.awaitingMaximum == ticket {
                if valid {
                    self.pendingUnobservedLocks[lock.id]?.awaitingMaximum = nil
                    self.pendingUnobservedLocks[lock.id]?.requiredMaximum = requirement
                } else { self.pendingUnobservedLocks[lock.id] = nil }
            }
        })
    }

    /// Only a fresh successful complete receipt can release staged native
    /// work. Consume at most one command, and require its actual readback
    /// before a dependent maximum/current/lock can proceed.
    private func flushPendingMetricIntents(after receipt: BackendReply) {
        guard deferredMetricAdmission, !pendingMetricTargets.isEmpty || !pendingUnobservedLocks.isEmpty,
              acceptsWorkbenchReceipt(receipt), services.session.canCommitEdit(after: receipt),
              following.runtimeReadiness == nil, connected, !receipt.isIndependentTargetReply else { return }
        claimAwaitingMetricIntents(after: receipt)
        retireInvalidMetricIntents(awaitingReport: state)
        for metric in metrics {
            if let maximum = metric.maximumEdit, let staged = pendingMetricTargets[maximum.id] {
                guard staged.submitted == nil, scopeIsCurrent(staged.scope, id: maximum.id), reading(maximum.id) != nil else { continue }
                if let rejection = maximumRejection(maximum, value: staged.value) {
                    cancelMetricIntents(metric)
                    services.feedback.present(rejection, tone: .warning)
                    continue
                }
                guard maximumIssue(maximum) == nil else { continue }
                let alreadyConfirmed = number(maximum.id)?.bitPattern == staged.value.bitPattern
                dispatchMaximum(maximum, metric: metric, staged: staged)
                if !alreadyConfirmed { return }
            }
            if let staged = pendingMetricTargets[metric.id] {
                guard staged.submitted == nil, staged.awaitingMaximum == nil,
                      staged.requiredMaximum.map(maximumIsCurrent) != false,
                      reading(metric) != nil || explicitUnsetSetting(metric.id), let edit = metric.edit,
                      scopeIsCurrent(staged.scope, id: metric.id) else { continue }
                if let rejection = metricValueRejection(metric, value: staged.value) ?? editReason(metric) {
                    cancelMetricIntents(metric, includingMaximum: false)
                    services.feedback.present(rejection, tone: .warning)
                    continue
                }
                guard metricEditIssue(metric) == nil else { continue }
                if let lock = metric.lock { pendingUnobservedLocks[lock.id]?.requiredTarget = staged.value }
                if number(metric.id)?.bitPattern != staged.value.bitPattern {
                    let ticket = UUID()
                    pendingMetricTargets[metric.id]?.submitted = ticket
                    if let lock = metric.lock { pendingUnobservedLocks[lock.id]?.awaitingTarget = ticket }
                    let stillCurrent: () -> Bool = { [weak self] in
                        guard let self else { return false }
                        return self.scopeIsCurrent(staged.scope, id: metric.id)
                            && staged.requiredMaximum.map(self.maximumIsCurrent) != false
                    }
                    var confirmed = false
                    setObservedMetric(metric, edit: edit, value: staged.value, generation: staged.scope.generation,
                                      canDispatch: stillCurrent, reply: { [weak self] reply in
                        guard let self, stillCurrent(), self.acceptsWorkbenchReceipt(reply), !reply.isIndependentTargetReply,
                              self.number(metric.id)?.bitPattern == staged.value.bitPattern else { return }
                        confirmed = true
                    }, completion: { [weak self] success in
                        guard let self, self.pendingMetricTargets[metric.id]?.submitted == ticket else { return }
                        self.pendingMetricTargets[metric.id] = nil
                        if let lock = metric.lock, self.pendingUnobservedLocks[lock.id]?.awaitingTarget == ticket {
                            if success, confirmed, stillCurrent() {
                                self.pendingUnobservedLocks[lock.id]?.awaitingTarget = nil
                            } else { self.pendingUnobservedLocks[lock.id] = nil }
                        }
                    })
                    return
                }
                pendingMetricTargets[metric.id] = nil
            }
            if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id],
               pending.awaitingMaximum == nil, pending.awaitingTarget == nil, !hasPendingNumeric(metric),
               reading(metric) != nil, let current = chosen(lock.id), liveLockIssue(lock) == nil,
               lockScopeIsCurrent(pending, metric: metric, lock: lock) {
                pendingUnobservedLocks[lock.id] = nil
                let unchanged: () -> Bool = { [weak self] in
                    guard let self, self.lockScopeIsCurrent(pending, metric: metric, lock: lock) else { return false }
                    return pending.requiredTarget.map { self.number(metric.id)?.bitPattern == $0.bitPattern } ?? true
                }
                guard unchanged() else { continue }
                if !current {
                    sendToggleIntent(lock.id, action: lock.action, title: metric.title, desired: true,
                                     acknowledged: current, canDispatch: unchanged)
                    return
                }
            }
        }
    }

    /// A refresh can refuse this control or assign its first binding while
    /// the request waits. An unrelated refusal never blocks a separate clear.
    private func admittedControl(_ id: String, generation: UInt64) -> WorkbenchState.Control? {
        guard generation == controlGeneration(id), let control = state?.controls[id],
              control.issue == nil else { return nil }
        return control
    }

    private enum RequiredReading { case none, toggle, number, numberOrNative }

    private func checkBinding(_ id: String, generation: UInt64, reading: RequiredReading = .none) -> () -> Bool {
        { [weak self] in
            guard let control = self?.admittedControl(id, generation: generation) else { return false }
            switch reading {
            case .none: return true
            case .toggle:
                guard case .bool? = control.value else { return false }
                return true
            case .number: return control.value?.number != nil
            case .numberOrNative: return control.value == .null || control.value?.number != nil
            }
        }
    }

    /// Feedback for an unsent edit belongs only to the control that queued it.
    func queuedEditOwner(_ id: String) -> (() -> Bool)? {
        guard !services.session.hasNothingPending else { return nil }
        let generation = controlGeneration(id), target = services.targetObservation
        let worker = services.session.lifecycleID, observation = services.session.currentTargetObservationID
        return { [weak self] in
            guard let self, !self.following.ending, self.state?.controls[id] != nil else { return false }
            return self.controlGeneration(id) == generation && self.services.targetObservation == target
                && self.services.session.lifecycleID == worker
                && self.services.session.canFollowUpObservation(admittedObservation: observation)
        }
    }

    private func reportingCancelledEdit(_ id: String, check: @escaping () -> Bool, failed: ((BackendFailure) -> Void)?)
        -> (check: () -> Bool, failed: ((BackendFailure) -> Void)?) {
        guard let current = queuedEditOwner(id) else { return (check, failed) }
        let prior = services.feedback.notice?.id
        var refused = false
        return ({
            // A transport cancellation need not have consulted this edit at all.
            refused = !check()
            return !refused
        }, { [weak self] failure in
            defer { failed?(failure) }
            guard refused, failure.code == "backend_cancelled", current(), let self,
                  self.status.error.isEmpty, self.status.unresolvedOutcome == nil else { return }
            if let notice = self.services.feedback.notice, notice.id != prior, case .warning = notice.tone { return }
            self.services.feedback.present("host.workbench.requestNotSent", tone: .warning)
        })
    }

    private func toggle(_ id: String, action: Action, title: String, generation: UInt64,
                        reason: TrainerTextToken?, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(id), let chosen = chosen(id), reason == nil else { completion?(false); return }
        let edit = reportingCancelledEdit(id, check: checkBinding(id, generation: generation, reading: .toggle), failed: failed)
        sendToggleIntent(id, action: action, title: title, desired: !(pendingToggles[id]?.visible ?? chosen),
                         acknowledged: chosen, canDispatch: edit.check, reply: reply, failed: edit.failed, completion: completion)
    }

    private func sendToggleIntent(_ id: String, action: Action, title: String, desired: Bool, acknowledged: Bool,
                                  canDispatch: (() -> Bool)? = nil, reply: ((BackendReply) -> Void)? = nil,
                                  failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        let request = TrainerDesiredIntents.enqueue(desired, in: &pendingToggles[id], acknowledged: acknowledged)
        send(action, with: binding(id), value: desired, operation: title, interaction: .queuedEdit,
             receiptExpectation: .toggle(id, expected: desired), canDispatch: canDispatch, reply: reply, failed: failed, completion: { [weak self] success in
            // The reply has been applied; only this request's entry retires.
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingToggles[id]) }
            completion?(success)
        })
    }

    /// A displayed ordinary action cannot bypass its question.
    func askAction(_ row: Row, intent: ActionIntent, generation: UInt64, keepingInputs: Bool = false) {
        guard row.confirmation != nil, !following.ending, generation == controlGeneration(row.id),
              intent == actionIntent(row), unavailableReason(row) == nil else { return }
        services.refreshTargetPresence()
        guard !following.ending, generation == controlGeneration(row.id),
              intent == actionIntent(row), unavailableReason(row) == nil else { return }
        actionQuestions.replace(with: [row.id: .init(row: row, intent: intent, generation: generation, target: services.targetObservation,
                                                         keepingInputs: keepingInputs)])
    }

    /// Consume the exact live question before dispatch. A cancel from a
    /// replaced presentation cannot clear or authorize the new question.
    func answerActionQuestion(_ id: UUID, approved: Bool) {
        guard let asked = actionQuestion, asked.id == id else { return }
        actionQuestions.removeAll()
        guard approved, !following.ending else { return }
        services.refreshTargetPresence()
        guard asked.target == services.targetObservation else { return }
        dispatchAction(asked.row, intent: asked.intent, generation: asked.generation, keepingInputs: asked.keepingInputs)
    }

    func cancelActionQuestion(_ id: UUID? = nil) {
        guard let asked = actionQuestion, id == nil || asked.id == id else { return }
        actionQuestions.removeAll()
    }

    /// Send an action with its inputs. A panel keeps them, so the player can take the same item again.
    func perform(_ row: Row, intent: ActionIntent, generation: UInt64, keepingInputs: Bool = false,
                 reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard row.confirmation == nil else { completion?(false); return }
        dispatchAction(row, intent: intent, generation: generation, keepingInputs: keepingInputs,
                       reply: reply, failed: failed, completion: completion)
    }

    private func dispatchAction(_ row: Row, intent: ActionIntent, generation: UInt64, keepingInputs: Bool,
                                reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil,
                                completion: ((Bool) -> Void)? = nil) {
        guard !following.ending, generation == controlGeneration(row.id),
              intent == actionIntent(row), unavailableReason(row) == nil else {
            completion?(false)
            return
        }
        let settings = activateSettings(for: row)
        if settings.switched && unavailableReason(row) != nil { completion?(false); return }
        if row.confirmAdjustment != nil, settings.needsReview || needsAdjustmentReview(row),
           !reviewedAdjustments.contains(row.id) {
            reviewedAdjustments.insert(row.id)
            completion?(false)
            return
        }
        var values: BackendFields = [:]
        for input in row.inputs where !inputOmitted(input, in: row) {
            values[input.param] = value(of: input, in: row)
        }
        reviewedAdjustments.remove(row.id)
        adjustedInputs.subtract(row.inputs.map(\.id))
        for input in row.inputs where input.retainChoice {
            if case .string(let chosen) = value(of: input, in: row),
               !input.retainsOwnerChoice || state?.canRetainSelection(chosen, inputID: input.id) == true {
                retainedChoiceValues[input.preferenceKey] = chosen
            }
        }
        // Re-evaluate the submitted inputs only if an earlier receipt can
        // change them before dispatch. Immediate actions already checked them.
        let current = services.session.hasNothingPending
            ? checkBinding(row.id, generation: generation)
            : checkAction(row, generation: generation, sending: values)
        let edit = reportingCancelledEdit(row.id, check: current, failed: failed)
        send(row.action, with: binding(row.id), inputs: values.mapValues(\.foundation), operation: row.title,
             interaction: repeatableAction(row) ? .repeatableAction : .barrier,
             canDispatch: edit.check, reply: reply, failed: edit.failed, completion: completion)
        if !keepingInputs && !row.retainsSelection { dropDrafts(of: row.id) }
        // Editor mutations consume the values they edit, not the selected subject.
        // Acquisition inputs have no changed fields and intentionally stay as typed.
        for id in row.changedInputs ?? [] {
            dropDrafts(of: id)
            inputRevisions.advance(id)
        }
    }

    /// Even a refresh for the same owner can retire an option or acknowledge it first.
    private func canSelect(_ choice: String, in row: Row, generation: UInt64) -> Bool {
        guard let control = admittedControl(row.id, generation: generation),
              control.value?.sameWireIdentity(as: .string(choice)) != true else { return false }
        return choices(row.id).contains { $0.isEnabled && $0.id.utf8.elementsEqual(choice.utf8) }
    }

    /// The choice may change what other controls describe, so they wait for the answer.
    func select(_ choice: String, in row: Row, generation: UInt64) {
        guard canSelect(choice, in: row, generation: generation), unavailableReason(row) == nil else { return }
        send(row.action, with: binding(row.id), value: choice, operation: row.title,
             receiptExpectation: .value(row.id, expected: .string(choice)), canDispatch: { [weak self] in self?.canSelect(choice, in: row, generation: generation) == true })
    }

    func reading(_ metric: Metric) -> BackendValue? { reading(metric.id) }

    func reading(_ id: String) -> BackendValue? {
        guard let value = reportedControl(id)?.value, value.numberText != nil else { return nil }
        return value
    }

    /// An editor accepts only values that their exact text brings back unchanged.
    /// Any other reading still shows every whole digit; it is never rounded through Double.
    private func editReason(_ metric: Metric) -> TrainerTextToken? {
        guard let edit = metric.edit, let value = reading(metric.id) else { return nil }
        switch edit.bounds {
        case .count(let count):
            if metric.style == .clock {
                guard let seconds = value.number, seconds.isFinite, abs(seconds) <= 999_999 else { return .precision }
            } else if !count.holds(value) { return .precision }
            let control = reportedControl(metric.id)
            return count.bounds(capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling) == nil ? .capacityTooLow : nil
        case .percent(let percent): return percent.field.reading(value)?.isEditable == true
            ? percent.floorIssue(reportedControl(metric.id)?.minimum) : .precision
        }
    }

    /// What the percentage or game speed field of a row shows.
    func percentage(_ row: Row) -> (text: String, isEditable: Bool)? {
        let field = if case .percent(let percent) = row.kind { percent.field } else { row.speedField }
        return reading(row.id).flatMap(field.reading)
    }

    func clearIssue(_ relative: Metric.Relative) -> TrainerTextToken? {
        unavailableReason(relative.clear.id, relative.clear.action, hasReading: true)
    }
    func clear(_ relative: Metric.Relative, title: String, generation: UInt64) {
        guard generation == controlGeneration(relative.clear.id), clearIssue(relative) == nil else { return }
        send(relative.clear.action, with: binding(relative.clear.id), operation: title, interaction: .queuedEdit,
             canDispatch: checkBinding(relative.clear.id, generation: generation))
    }
    func resetNative(_ row: Row, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(row.id), case .percent(let percent) = row.kind,
              percent.resetsToNative, unavailableReason(row) == nil else { completion?(false); return }
        // A same-owner earlier edit may install an override before this clear.
        // Without one, a refresh that already restored native remains a no-op.
        let reading: RequiredReading = pendingNumeric[row.id] == nil ? .number : .numberOrNative
        sendValueIntent(row.id, row.action, value: .null, operation: row.title,
                        canDispatch: checkBinding(row.id, generation: generation, reading: reading),
                        reply: reply, completion: completion)
    }
    func pairedIssue(_ paired: GamePackWorkbench.PairedAction) -> TrainerTextToken? {
        if following.ending || isBusy || !services.session.hasNothingPending { return .busy }
        return unavailableReason(paired.id, paired.action, hasReading: true)
    }
    func performPaired(_ paired: GamePackWorkbench.PairedAction, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        // Every Generate entry point uses the last confirmed probability;
        // a pending request could replace it before this action executes.
        guard generation == controlGeneration(paired.id), pairedIssue(paired) == nil else { completion?(false); return }
        send(paired.action, with: binding(paired.id), operation: paired.button, reply: reply, failed: failed, completion: completion)
    }
    func commitPairedProbability(_ row: Row, value: BackendValue, generation: UInt64,
                                 actionGeneration: UInt64, page: TrainerGamePageVisibility?) {
        guard let paired = row.pairedAction, page?.isVisible != false, generation == controlGeneration(row.id),
              actionGeneration == controlGeneration(paired.id), pairedIssue(paired) == nil else { return }
        let target = services.targetObservation
        let reported = state?.controls[row.id]?.value
        if value == .null ? reported == .null : value.number != nil && reported?.number == value.number {
            performPaired(paired, generation: actionGeneration); return
        }
        var confirmed: BackendReply?
        let receipt: (BackendReply) -> Void = { [weak self] reply in
            guard let self, !self.following.ending, self.acceptsWorkbenchReceipt(reply),
                  self.services.session.canCommitEdit(after: reply),
                  self.services.targetObservation == target else { return }
            // The next Generate uses a proven exact saved probability, not
            // an already-applied game effect. The shared classifier accepts a
            // durable setting but rejects a missing/mismatched/unknown receipt.
            let outcome = self.receiptFeedback(reply, expecting: .value(row.id, expected: value))
            guard outcome == .completed || outcome == .deferred else { return }
            confirmed = reply
        }
        let follow: (Bool) -> Void = { [weak self] success in
            guard success, let confirmed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.following.ending, page?.isVisible != false, self.services.targetObservation == target,
                      self.acceptsWorkbenchReceipt(confirmed), self.services.session.canCommitEdit(after: confirmed),
                      generation == self.controlGeneration(row.id), actionGeneration == self.controlGeneration(paired.id) else { return }
                let reported = self.state?.controls[row.id]?.value
                guard value == .null ? reported == .null : value.number != nil && reported?.number == value.number else { return }
                self.performPaired(paired, generation: actionGeneration)
            }
        }
        if value == .null { resetNative(row, generation: generation, reply: receipt, completion: follow) }
        else if let number = value.number { set(row, to: number, generation: generation, reply: receipt, completion: follow) }
    }
    func multiplierIssue(_ multiplier: GamePackWorkbench.Multiplier) -> TrainerTextToken? {
        if let issue = unavailableReason(multiplier.id, multiplier.action, hasReading: reading(multiplier.id) != nil) { return issue }
        return reading(multiplier.id).flatMap(multiplier.percent.field.reading)?.isEditable == true ? nil : .precision
    }
    func setMultiplier(_ multiplier: GamePackWorkbench.Multiplier, to value: Double, title: String, generation: UInt64) {
        guard generation == controlGeneration(multiplier.id), multiplierIssue(multiplier) == nil,
              (try? multiplier.percent.field.parse(multiplier.percent.field.editable(value), locale: Locale(identifier: "en_US_POSIX"))) == value else { return }
        set(multiplier.id, multiplier.action, to: value, operation: title)
    }
    func speedReadback(_ row: Row) -> TrainerValueReadback {
        guard let control = reportedControl(row.id), reading(row.id) != nil else { return .unavailable }
        guard let report = control.readback else { return connected ? .coefficient : .setting }
        switch report.kind {
        case .setting: return .setting
        case .coefficient: return .coefficient
        case .previous: return .previous
        case .unavailable: return .unavailable
        case .configured: return .configured(reportedCoefficient: report.value.flatMap(row.speedField.reading).map { $0.text + "%" })
        }
    }

    /// A staged maximum changes the limits that a later current write will
    /// have. At local entry use the declaration only; after the maximum is
    /// actually confirmed, the native bounds are authoritative again.
    func metricDraftLimits(_ metric: Metric) -> (capacity: Int?, floor: BackendValue?, ceiling: BackendValue?) {
        let waitsForMaximum = metric.maximumEdit.map { pendingMetricTargets[$0.id] != nil } == true
            || pendingMetricTargets[metric.id]?.awaitingMaximum != nil
            || metric.lock.map({ pendingUnobservedLocks[$0.id]?.awaitingMaximum != nil }) == true
        if waitsForMaximum { return (nil, nil, nil) }
        let control = reportedControl(metric.id)
        return (control?.capacity, control?.minimum, control?.ceiling)
    }

    private func metricValueRejection(_ metric: Metric, value: Double, draft: Bool = false) -> TrainerTextToken? {
        guard let edit = metric.edit else { return .notReported }
        let control = state?.controls[metric.id]
        let limits = draft ? metricDraftLimits(metric) : (capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling)
        switch edit.bounds {
        case .count(let count):
            return count.accepts(value, capacity: limits.capacity, floor: limits.floor, ceiling: limits.ceiling) ? nil
                : count.rejection(capacity: limits.capacity, floor: limits.floor, ceiling: limits.ceiling)
        case .percent(let percent):
            return percent.accepts(value, floor: limits.floor) ? nil : .init(key: "host.percent.invalid")
        }
    }

    func set(_ metric: Metric, to value: Double, generation: UInt64) {
        guard generation == controlGeneration(metric.id), let edit = metric.edit, metricEditIssue(metric) == nil,
              metricValueRejection(metric, value: value, draft: true) == nil, let scope = metricScope(metric.id) else { return }
        let pendingMaximum = metric.maximumEdit.flatMap { pendingMetricTargets[$0.id] }
        if let pendingMaximum, !compatibleMetricScopes(scope, pendingMaximum.scope) { return }
        // A changed local target supersedes a pre-armed lock for the previous
        // target, but the new explicit input may wait behind its own maximum.
        let awaitingMaximum = pendingMaximum?.submitted ?? pendingMetricTargets[metric.id]?.awaitingMaximum
            ?? metric.lock.flatMap { pendingUnobservedLocks[$0.id]?.awaitingMaximum }
        if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id],
           pending.awaitingTarget != nil || pending.requiredTarget != nil {
            pendingUnobservedLocks[lock.id] = nil
        }
        let durableOffline = durableOfflineMetric(metric.id, action: edit.action)
        if let awaitingMaximum {
            pendingMetricTargets[metric.id] = .init(value: value, scope: scope, awaitingMaximum: awaitingMaximum)
            if let lock = metric.lock { pendingUnobservedLocks[lock.id] = nil }
            return
        }
        if !durableOffline, scope.awaitingOwner || pendingMaximum != nil || reading(metric) == nil && connected && !explicitUnsetSetting(metric.id) {
            pendingMetricTargets[metric.id] = .init(value: value, scope: scope)
            return
        }
        pendingMetricTargets[metric.id] = nil
        if let lock = metric.lock { pendingUnobservedLocks[lock.id] = nil }
        if reading(metric) == nil {
            // Explicitly admitted detached setting or a real configured,
            // uninitialized setting of the bound owner. Never a guessed zero.
            setObservedMetric(metric, edit: edit, value: value, generation: generation,
                              canDispatch: { [weak self] in
                guard let self else { return false }
                return self.scopeIsCurrent(scope, id: metric.id, independent: durableOffline)
                    && (durableOffline || self.explicitUnsetSetting(metric.id))
            })
        } else {
            setObservedMetric(metric, edit: edit, value: value, generation: generation)
        }
    }

    /// A queued write must still be editable after a same-owner refresh.
    /// The caller also rechecks its own bounds and any pre-entry grant.
    private func admitsMetricEdit(_ id: String, generation: UInt64) -> Bool {
        guard let control = admittedControl(id, generation: generation) else { return false }
        return control.inputEnabled != false
    }

    private func setObservedMetric(_ metric: Metric, edit: Metric.Edit, value: Double, generation: UInt64,
                                   canDispatch: (() -> Bool)? = nil, reply: ((BackendReply) -> Void)? = nil,
                                   completion: ((Bool) -> Void)? = nil) {
        let valid: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.admitsMetricEdit(metric.id, generation: generation) && self.metricValueRejection(metric, value: value) == nil
        }
        if case .percent(let percent) = edit.bounds {
            if let feedback = edit.receiptFeedback {
                guard !Self.sameNumericValue(newestNumeric(metric.id), BackendValue(number: value)) else { completion?(false); return }
                let owner = binding(metric.id), live = connected
                let target = services.targetObservation
                let current: () -> Bool = { [weak self] in
                    guard let self else { return false }
                    return canDispatch?() != false && self.controlGeneration(metric.id) == generation && self.binding(metric.id) == owner
                        && self.connected == live && self.services.targetObservation == target
                }
                let arguments = [metric.title, percent.field.display(value)]
                func notice(_ key: String) -> TrainerTextToken {
                    TrainerTextToken(key: key, arguments: arguments).resolvingSharedControlArgument(at: 0)
                }
                var waitingNotice: UUID?
                set(metric.id, edit.action, to: value, operation: metric.title, announceSuccess: false,
                    canDispatch: { valid() && current() }, started: { [weak self] in
                        guard let self, current() else { return }
                        self.services.feedback.present(notice(feedback.waiting), tone: .information)
                        waitingNotice = self.services.feedback.notice?.id
                    }, reply: { [weak self] result in
                        reply?(result)
                        guard let self, current() else { return }
                        let confirmed = self.receiptFeedback(result, expecting: .value(metric.id, expected: BackendValue(number: value)))
                        if confirmed == .completed || confirmed == .deferred {
                            self.services.feedback.present(notice(confirmed == .completed ? feedback.applied : feedback.saved),
                                                           tone: confirmed == .completed ? .success : .information)
                        }
                    }, completion: { [weak self] success in
                        if let waitingNotice { self?.services.feedback.dismiss(waitingNotice) }
                        completion?(success)
                    })
                return
            }
        }
        set(metric.id, edit.action, to: value, operation: metric.title,
            canDispatch: { valid() && canDispatch?() != false }, reply: reply, completion: completion)
    }

    private func maximumRejection(_ maximum: Metric.MaximumEdit, value: Double) -> TrainerTextToken? {
        let control = state?.controls[maximum.id]
        return maximum.count.accepts(value, capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling) ? nil
            : maximum.count.rejection(capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling)
    }

    func maximumIssue(_ maximum: Metric.MaximumEdit) -> TrainerTextToken? {
        let control = reportedControl(maximum.id)
        guard control?.inputEnabled != false else { return .notReported }
        if pendingMetricTargets[maximum.id]?.submitted != nil { return .busy }
        if let metric = metrics.first(where: { $0.maximumEdit?.id == maximum.id }),
           pendingMetricTargets[metric.id]?.submitted != nil || pendingMetricTargets[metric.id]?.awaitingMaximum != nil
            || metric.lock.map({ pendingUnobservedLocks[$0.id]?.awaitingMaximum != nil }) == true {
            return .busy
        }
        if let value = reading(maximum.id) {
            if let issue = unavailableReason(maximum.id, maximum.action, hasReading: true) { return issue }
            guard maximum.count.holds(value) else { return .precision }
        } else if let issue = preEntryIssue(maximum.id, action: maximum.action) { return issue }
        return maximum.count.bounds(capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling) == nil ? .capacityTooLow : nil
    }

    func set(_ maximum: Metric.MaximumEdit, to value: Double, title: String, generation: UInt64) {
        guard generation == controlGeneration(maximum.id), maximumIssue(maximum) == nil,
              maximumRejection(maximum, value: value) == nil, let scope = metricScope(maximum.id),
              let metric = metrics.first(where: { $0.maximumEdit?.id == maximum.id }) else { return }
        if let target = pendingMetricTargets[metric.id], !compatibleMetricScopes(scope, target.scope) { return }
        if let lock = metric.lock, let pending = pendingUnobservedLocks[lock.id],
           !compatibleMetricScopes(scope, pending.metricScope) || pending.awaitingTarget != nil
            || pending.requiredTarget != nil || pending.requiredMaximum != nil {
            pendingUnobservedLocks[lock.id] = nil
        }
        let staged = PendingMetricTarget(value: value, scope: scope)
        let durableOffline = durableOfflineMetric(maximum.id, action: maximum.action)
        if !durableOffline, scope.awaitingOwner || reading(maximum.id) == nil && connected {
            pendingMetricTargets[maximum.id] = staged
            return
        }
        if connected, hasPendingNumeric(metric) || metric.lock.map({ pendingUnobservedLocks[$0.id] != nil }) == true {
            dispatchMaximum(maximum, metric: metric, staged: staged)
        } else {
            pendingMetricTargets[maximum.id] = nil
            let unobserved = reading(maximum.id) == nil
            set(maximum.id, maximum.action, to: value, operation: title, canDispatch: { [weak self] in
                guard let self, self.admitsMetricEdit(maximum.id, generation: generation),
                      self.maximumRejection(maximum, value: value) == nil else { return false }
                return !unobserved || self.scopeIsCurrent(scope, id: maximum.id, independent: durableOffline)
            })
        }
    }

    func set(_ row: Row, to value: Double, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(row.id), unavailableReason(row) == nil else { completion?(false); return }
        if row.kind == .speed, (try? row.speedField.parse(row.speedField.editable(value), locale: Locale(identifier: "en_US_POSIX"))) != value {
            completion?(false); return
        }
        guard row.kind == .speed, let acknowledged = number(row.id) else {
            let native = if case .percent(let percent) = row.kind { percent.resetsToNative } else { false }
            set(row.id, row.action, to: value, operation: row.title,
                canDispatch: checkBinding(row.id, generation: generation, reading: native ? .numberOrNative : .number),
                reply: reply, failed: failed, completion: completion)
            return
        }
        guard newestSpeed(row) != value else { completion?(false); return }
        let request = TrainerDesiredIntents.enqueue(value, in: &pendingSpeed, acknowledged: acknowledged)
        let edit = reportingCancelledEdit(row.id, check: checkBinding(row.id, generation: generation, reading: .number), failed: failed)
        // The slider already shows the outcome of each step.
        send(row.action, with: binding(row.id), value: BackendValue(number: value).foundation, operation: row.title,
             interaction: .queuedEdit, announceSuccess: false,
             receiptExpectation: .speed(row.id, requested: value, singlePrecision: workbench.shortcuts?.speedPrecision == .float32), canDispatch: edit.check,
             reply: reply, failed: edit.failed, completion: { [weak self] success in
            // The reply has been applied; only this request's entry retires.
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingSpeed) }
            completion?(success)
        })
    }

    /// The speed the next step starts from: the newest one asked for, else the reported one. The page shows only the reported one.
    func newestSpeed(_ row: Row) -> Double? { pendingSpeed?.visible ?? number(row.id) }

    private func set(_ id: String, _ action: Action, to value: Double, operation: String,
                     announceSuccess: Bool = true, canDispatch: (() -> Bool)? = nil, started: (() -> Void)? = nil,
                     reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        // Deferred and pre-entry edits supply their own owner checks.
        let check = canDispatch ?? checkBinding(id, generation: controlGeneration(id), reading: .number)
        sendValueIntent(id, action, value: BackendValue(number: value), operation: operation,
                        announceSuccess: announceSuccess, canDispatch: check, started: started,
                        reply: reply, failed: failed, completion: completion)
    }

    func newestNumeric(_ id: String) -> BackendValue? {
        if let pending = pendingNumeric[id] { return pending.visible }
        return reportedControl(id)?.value
    }

    private static func sameNumericValue(_ reading: BackendValue?, _ requested: BackendValue) -> Bool {
        if requested == .null { return reading == .null }
        guard let expected = requested.number else { return false }
        return reading?.number?.bitPattern == expected.bitPattern
    }

    private func sendValueIntent(_ id: String, _ action: Action, value: BackendValue, operation: String,
                                 announceSuccess: Bool = true, canDispatch: (() -> Bool)?, started: (() -> Void)? = nil,
                                 reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil,
                                 completion: ((Bool) -> Void)? = nil) {
        guard !Self.sameNumericValue(newestNumeric(id), value) else { completion?(false); return }
        let edit = reportingCancelledEdit(id, check: canDispatch ?? { true }, failed: failed)
        let relative = metrics.contains(where: { $0.id == id && $0.relative != nil })
        let request = TrainerDesiredIntents.enqueue(value, in: &pendingNumeric[id], acknowledged: reportedControl(id)?.value)
        send(action, with: binding(id), value: value.foundation, operation: operation,
             interaction: .queuedEdit, announceSuccess: announceSuccess, receiptExpectation: .value(id, expected: value, relative: relative),
             canDispatch: edit.check, started: started, reply: reply, failed: edit.failed, completion: { [weak self] success in
                 if let self { TrainerDesiredIntents.settle(request, in: &self.pendingNumeric[id]) }
                 completion?(success)
             })
    }

    func binding(_ id: String) -> BackendFields { reportedControl(id)?.binding ?? [:] }

    /// `fields` go back to the Worker as it reported them.
    func send(
        _ action: Action, with fields: BackendFields = [:], value: Any? = nil, inputs: [String: Any] = [:], operation: String,
        interaction: TrainerRequestInteraction = .barrier, activity: TrainerRequestActivity = .ordinary, announceSuccess: Bool = true,
        receiptExpectation: WorkbenchState.ReceiptExpectation = .action,
        canDispatch: (() -> Bool)? = nil, started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        let request = action.request(connected: connected)
        // Admission above rejects any overlap between binding and declared parameters.
        var params = fields.mapValues(\.foundation)
        for (name, constant) in request.params { params[name] = constant.foundation }
        params.merge(inputs) { $1 }
        if let name = request.valueParam { params[name] = value }
        let connects = action == workbench.session.connect
        var sentConnect = false
        send(request.command, params: params, operation: operation, interaction: interaction, activity: activity, announceSuccess: announceSuccess,
             receiptExpectation: receiptExpectation, canDispatch: canDispatch, started: {
                sentConnect = connects
                started?()
             }, reply: reply, failed: failed, completion: { [weak self] in
            // Only a dispatched Connect answers whether the game was ready.
            if sentConnect { self?.following.connects = false }
            completion?($0)
        })
    }

    /// Every command that reads or changes what the page shows answers with the complete state.
    func send(
        _ command: String, params: [String: Any], operation: String, interaction: TrainerRequestInteraction = .barrier,
        activity: TrainerRequestActivity = .ordinary, announceSuccess: Bool = true,
        receiptExpectation: WorkbenchState.ReceiptExpectation = .action,
        coalesceKey: String? = nil, canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        let replyCallback = reply
        // New explicit durable intent supersedes an older unacknowledged
        // clear. Never run that clear after the newer setting has reached
        // the Worker. Observation-derived retirement is not a user edit.
        let newDesiredIntent = interaction != .observation && commands.rule(for: command)?.supportsOfflineIntent == true
            && command != workbench.session.disableAll?.request(connected: connected).command
            && command != workbench.session.localDisableAll?.request(connected: connected).command
        services.session.send(
            commandName: command, using: commands, connected: connected, params: params, operation: operation,
            interaction: interaction, activity: activity, coalesceKey: coalesceKey, announceSuccess: false,
            canDispatch: canDispatch, started: { [weak self] in
                if let self, self.pendingLocalDisableAll, newDesiredIntent {
                    self.pendingLocalDisableAll = false
                }
                started?()
            }, reply: { [weak self] reply in
                // This callback runs even when a successful reply has no result.
                // Other session replies (hello, management, failures) are not
                // workbench commands and need not include the report.
                if reply.success, reply.isForCurrentTarget, reply.result?[WorkbenchState.payloadKey] == nil {
                    self?.invalidateReport("Workbench command \(command) returned no state.")
                }
                // A definite refusal can itself retire the resource owner.
                // Re-observe the target, then let the normal successful status
                // receipt request the fresh catalog/amounts. A failed status
                // or resource read never schedules another observation.
                if let self, interaction != .observation, !reply.success, let failure = reply.failure,
                   !failure.outcomeUnknown, !failure.earlierAction,
                   reply.state?[WorkbenchState.payloadKey] != nil,
                   self.services.session.acceptsCurrentReply(reply),
                   self.services.session.canFollowUpObservation(admittedObservation: reply.admittedObservation),
                   self.workbench.resourceEditors.contains(where: {
                       self.state?.controls[$0.id]?.resource?.refreshNeeded == true
                   }) {
                    let owner = self.services.targetObservation, admission = reply.admittedObservation
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.services.targetObservation == owner, !self.status.requiresTargetRestart,
                              self.services.session.canFollowUpObservation(admittedObservation: admission),
                              self.workbench.resourceEditors.contains(where: {
                                  self.state?.controls[$0.id]?.resource?.refreshNeeded == true
                              }) else { return }
                        self.refresh()
                    }
                }
                if let self, reply.success, self.services.session.acceptsCurrentReply(reply) {
                    self.presentOperationFeedback(reply, expecting: receiptExpectation, announceSuccess: announceSuccess)
                }
                replyCallback?(reply)
            },
            failed: failed,
            completion: { [weak self] success in
                completion?(success)
                self?.connectIfNewlyWaiting()
            }
        )
    }
}

private extension GamePackWorkbench.ResourceCatalog {
    func containsReadings(_ report: WorkbenchState.ResourceObservation) -> Bool {
        guard !report.items.isEmpty else { return true }
        // Catalog validation guarantees unique IDs. Match each reading once
        // without building another lookup table on every refresh.
        var found = 0
        for item in items {
            guard let index = report.items.index(forKey: item.id) else { continue }
            guard item.id.utf8.elementsEqual(report.items[index].key.utf8) else { return false }
            found += 1
            if found == report.items.count { return true }
        }
        return false
    }

    /// Ordinary equality is appropriate for display labels. The IDs used to
    /// look up readings and the parameters sent to the Worker are opaque.
    func matches(_ other: Self) -> Bool {
        guard self == other else { return false }
        return zip(items, other.items).allSatisfy { a, b in
            guard a.id.utf8.elementsEqual(b.id.utf8) else { return false }
            return a.params.allSatisfy { key, value in
                guard let index = b.params.index(forKey: key),
                      key.utf8.elementsEqual(b.params[index].key.utf8) else { return false }
                if case let (.string(lhs), .string(rhs)) = (value, b.params[index].value) {
                    return lhs.utf8.elementsEqual(rhs.utf8)
                }
                return true
            }
        }
    }
}

extension WorkbenchState.Text {
    var token: TrainerTextToken { TrainerTextToken(key: key, arguments: arguments ?? []) }
}

extension GamePackWorkbench.Constant {
    var foundation: Any {
        switch self {
        case .bool(let value): value
        case .integer(let value): value
        case .string(let value): value
        }
    }
}

extension TrainerTextToken {
    static let busy = TrainerTextToken(key: "host.workbench.busy")
    static let notReported = TrainerTextToken(key: "host.workbench.notReported")
    static let precision = TrainerTextToken(key: "host.workbench.precision")
    static let capacityTooLow = TrainerTextToken(key: "host.workbench.capacityTooLow")
    fileprivate static let unchanged = TrainerTextToken(key: "host.workbench.unchanged")
    static let nothingToChoose = TrainerTextToken(key: "host.workbench.nothingToChoose")
}
