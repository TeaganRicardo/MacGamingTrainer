import AppKit
import Combine
import Observation
import SwiftUI

@MainActor
final class TrainerGamePageVisibility: ObservableObject {
    @Published private(set) var isVisible = true

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
    }
}

private struct TrainerGamePageVisibilityKey: EnvironmentKey {
    static let defaultValue: TrainerGamePageVisibility? = nil
}

extension EnvironmentValues {
    var trainerGamePageVisibility: TrainerGamePageVisibility? {
        get { self[TrainerGamePageVisibilityKey.self] }
        set { self[TrainerGamePageVisibilityKey.self] = newValue }
    }
}

/// Subscribe to visibility at the narrowest view that actually needs it.
/// The retained game-page root receives only the stable reference, so switching
/// modules does not invalidate every control in both full workbench trees.
package struct TrainerGamePageVisibilityGate<Content: View>: View {
    @Environment(\.trainerGamePageVisibility) private var visibility
    let content: (Bool) -> Content

    package init(@ViewBuilder content: @escaping (Bool) -> Content) {
        self.content = content
    }

    @ViewBuilder
    package var body: some View {
        if let visibility {
            TrainerObservedGamePageVisibility(visibility: visibility, content: content)
        } else {
            content(true)
        }
    }
}

private struct TrainerObservedGamePageVisibility<Content: View>: View {
    @ObservedObject var visibility: TrainerGamePageVisibility
    let content: (Bool) -> Content

    var body: some View { content(visibility.isVisible) }
}

package struct TrainerGamePageVisibilityObserver: View {
    let onChange: (Bool) -> Void

    package init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    package var body: some View {
        TrainerGamePageVisibilityGate { visible in
            Color.clear
                .frame(width: 0, height: 0)
                .onChange(of: visible, initial: true) { _, value in onChange(value) }
        }
    }
}

extension View {
    /// Retained workbench pages dismiss their own presented actions when the
    /// Host hides the page. Observe only the visibility gate, not the page tree.
    /// Separate alert owners can retire their optional payload with `additional`.
    package func trainerDismissOnPageHidden(
        _ presentations: [Binding<Bool>], additional: @escaping () -> Void = {}
    ) -> some View {
        background {
            TrainerGamePageVisibilityObserver { visible in
                guard !visible else { return }
                for presentation in presentations where presentation.wrappedValue {
                    presentation.wrappedValue = false
                }
                additional()
            }
        }
    }
}

@MainActor
package final class TrainerGameContext<Module: TrainerGameWorkbench>: ObservableObject {
    let identity: TrainerGameIdentity
    package let model: Module.Model
    let services: TrainerModuleServices
    let session: TrainerBackendSession
    var feedback: TrainerFeedbackCenter { services.feedback }
    var diagnostics: TrainerDiagnosticsService { services.diagnostics }
    let targetMonitor: TrainerTargetProcessMonitor
    var saveManager: TrainerSaveManagerModel { services.saveManager }
    let toolWindows = TrainerToolWindowStore()
    let navigation = TrainerSectionNavigation()
    let pageVisibility = TrainerGamePageVisibility()
    private var connectionPolicy = TrainerConnectionPolicy()
    private var subscriptions: Set<AnyCancellable> = []
    private var lastKnownTargetProcessIdentifier: pid_t?
    private var lockedTargetProcessIdentifier: pid_t?
    /// The restart lock began before any game process was seen, so it names none.
    private var lockedBeforeTarget = false
    private var previousBackendAvailable: Bool
    private var previousConnected: Bool
    private var terminationRequested = false
    private let backendScriptURL: URL?
    private var backendStartAttempted = false
    private var packVersionLease: TrainerPackStore.VersionLease?
    private let registeredStores = NSHashTable<TrainerLocalizationStore>.weakObjects()

    init(
        identity: TrainerGameIdentity,
        session: TrainerBackendSession,
        backendScriptURL: URL? = nil,
        logSink: TrainerLogSink? = nil,
        targetMonitor: TrainerTargetProcessMonitor? = nil,
        localization: TrainerLocalizationStore? = nil,
        startsBackendOnDemand: Bool = false,
        packVersionLease: TrainerPackStore.VersionLease? = nil,
        makeModel: (TrainerModuleServices) -> Module.Model
    ) {
        self.identity = identity
        self.packVersionLease = packVersionLease
        let descriptor = identity.descriptor
        self.backendScriptURL = backendScriptURL
        let monitor = targetMonitor ?? TrainerTargetProcessMonitor(
            processName: descriptor.targetProcessName,
            bundleIdentifier: descriptor.targetBundleIdentifier,
            executablePathSuffix: descriptor.targetExecutablePathSuffix
        )
        self.targetMonitor = monitor
        self.session = session
        services = TrainerModuleServices(
            descriptor: descriptor, session: session,
            logSink: logSink ?? TrainerLogSink(gameID: descriptor.id),
            targetObservation: monitor.targetObservation,
            refreshTargetPresence: monitor.refresh
        )
        model = makeModel(services)
        services.feedback.setIssueProvider(observing: model) { [weak model] in
            model?.hostCurrentIssues ?? []
        }
        let target = services.targetObservation
        lastKnownTargetProcessIdentifier = target.processIdentifier
        previousBackendAvailable = false
        previousConnected = model.connected
        notifyTargetLifetime(target)
        connectionPolicy.observeTarget(running: target.isRunning, launchGeneration: target.launchGeneration)
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.modelChanged()
        }.store(in: &subscriptions)
        if model is any Observation.Observable { trackHostState() }
        let statusObserver = session.observeStatus { [weak self] previous, current in
            if let self {
                if current.requiresTargetRestart, !previous.requiresTargetRestart {
                    let lockedPID = self.lockedTargetProcessIdentifier
                        ?? self.services.targetObservation.processIdentifier
                        ?? self.lastKnownTargetProcessIdentifier
                    self.lockedTargetProcessIdentifier = lockedPID
                    self.lockedBeforeTarget = lockedPID == nil
                } else if !current.requiresTargetRestart, previous.requiresTargetRestart {
                    self.lockedTargetProcessIdentifier = nil
                    self.lockedBeforeTarget = false
                }
            }
            if previous.backendProtocolVersion == nil, current.backendProtocolVersion != nil,
               current.backendAvailable, current.protocolCompatible {
                self?.connectionPolicy.backendBecameReady()
            }
            // Session status can become idle mid-reply. Reconcile only after
            // the payload and receipt have reached their owners.
            DispatchQueue.main.async { [weak self] in self?.modelChanged() }
        }
        AnyCancellable { @Sendable [weak session] in
            Task { @MainActor in session?.removeStatusObserver(statusObserver) }
        }.store(in: &subscriptions)
        monitor.$targetObservation.dropFirst().sink { [weak self] observed in
            self?.targetChanged(observed)
        }.store(in: &subscriptions)
        monitor.$activationGeneration.dropFirst().sink { [weak self] _ in
            guard self?.terminationRequested == false else { return }
            self?.connectionPolicy.targetActivated()
        }.store(in: &subscriptions)
        // Save Manager data belongs to its tool window. Only its busy state
        // affects Host termination and needs to update the Host.
        saveManager.$busy.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        // A change of the game can wait for the player to clear the last unconfirmed write.
        saveManager.$unconfirmedWrites.map(\.isEmpty).removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        // A change of the game can wait for its last tool window to close.
        toolWindows.$hasOpenWindows.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.applicationBecameActive()
        }.store(in: &subscriptions)
        if let localization {
            registerPresentation(localization)
        }
        if session.isStarted {
            backendStartAttempted = true
            modelChanged()
        } else if !startsBackendOnDemand || target.isRunning
                    // A restore staged in an earlier session is applied once the
                    // worker is available and the game is stopped (`modelChanged`).
                    // Start for it at launch, so the game cannot load its old save.
                    || descriptor.supportsSaveManagement && TrainerSaveManagerModel.restoreIsStaged(gameID: descriptor.id) {
            startBackendIfNeeded()
        }
    }

    var backendStatus: TrainerBackendStatus { services.backendStatus }
    var canTerminate: Bool {
        #if MGT_DEVELOPMENT_WORKER
        if session.preparingWorker { return false }
        #endif
        return !backendStatus.busy && !saveManager.busy && toolWindows.canCloseAll
    }

    /// The App starts a game's worker the first time it is needed, not at
    /// launch (#1205): when its page is selected, which every Host action
    /// requires, when its target process is observed running, or at launch
    /// for a restore staged on disk. It starts once; later recovery is
    /// `restartBackend`. A worker that starts late is not a new game process,
    /// so starting one leaves the target lifetime and its trust gate alone.
    func startBackendIfNeeded() {
        guard !terminationRequested, startBackend() else { return }
        model.backendDidStart()
    }

    private func startBackend() -> Bool {
        guard !backendStartAttempted else { return false }
        backendStartAttempted = true
        let logSink = services.logSink
        do {
            try session.start(
                descriptor: services.descriptor,
                recoversLostOutcomes: identity.recoversLostOutcomes,
                backendScriptURL: backendScriptURL,
                applyPayload: { [weak model] in model?.applyBackendPayload($0) },
                resetGameState: { [weak model, feedback = services.feedback] in
                    feedback.clearNotice()
                    model?.backendDidStop()
                },
                log: { logSink.append($0) },
                backendLog: { logSink.append($0, source: "BACKEND") },
                unscopedBackendLog: { logSink.appendUnscopedBackend($0) },
                targetPresence: { [weak services] in
                    guard let observed = services?.targetObservation else { return (false, nil) }
                    return (observed.isRunning, observed.processIdentifier.map(Int.init))
                },
                applyStalePayload: { [weak self] payload, isProcess in
                    if isProcess { self?.connectionPolicy.retainTargetExitRefresh() }
                    self?.model.applyStaleBackendPayload(payload)
                },
                applyDecodedReply: { [weak self] reply in
                    guard let self, self.model.applyDecodedBackendReply(reply) else { return false }
                    if !reply.isForCurrentTarget, reply.targetScope.isProcess {
                        self.connectionPolicy.retainTargetExitRefresh()
                    }
                    return true
                },
                outcomeRecovered: { [weak self] in
                    // A status read before the proof can still say that the game
                    // needs a restart. Ask now, so that a pending automatic
                    // connect waits for the current state.
                    guard let self, !self.terminationRequested else { return }
                    self.model.refreshFromHost()
                }
            )
            return true
        } catch {
            // The session publishes the startup failure and records diagnostics.
            return false
        }
    }

    /// Host-owned backend recovery eligibility for both the automatic restart
    /// opportunity and the connection card's restart action. It reads the
    /// session directly instead of a module request gate such as
    /// `hostActionsEnabled`, which is false precisely while the backend is
    /// unavailable. An incompatible protocol would fail again with the same
    /// backend, and quit owns the session from its first step. Restarting the
    /// worker never clears the session's unknown-outcome target trust gate.
    /// A session whose startup never recorded a configuration cannot restart.
    var backendRestartAllowed: Bool {
        let status = backendStatus
        return !terminationRequested && session.canRestart && !status.busy && status.protocolCompatible
    }

    func restartBackend() {
        restartBackend(resetRecoveryBudget: true)
    }

    private func restartBackend(resetRecoveryBudget: Bool) {
        guard backendRestartAllowed else { return }
        if resetRecoveryBudget { connectionPolicy.userWillRestartBackend() }
        model.backendWillRestart()
        session.restart()
    }

    /// The sidebar connection card's single production composition. The module
    /// request gate governs connect/launch/refresh; restart uses Host eligibility.
    func connectionStatusCard(onLaunch: (@MainActor () -> Void)?) -> TrainerConnectionStatusCard {
        let perform: @MainActor () -> Void = { [weak self] in self?.performCardPrimaryAction(onLaunch: onLaunch) }
        var hostOverride: TrainerHostPrimaryActionState?
        if let issue = session.targetOwnershipIssue, !model.localDisconnectAvailable {
            hostOverride = .unavailable(title: TrainerTextToken(key: "host.liveSession.unavailable"), reason: issue)
        } else if launchPending {
            hostOverride = .action(title: TrainerTextToken(key: "host.launchingGame"), enabled: false)
        }
        return TrainerConnectionStatusCard(
            connected: model.connected,
            backendAvailable: backendStatus.backendAvailable,
            actionsEnabled: model.hostActionsEnabled,
            refreshEnabled: model.canRefreshFromHost,
            restartEnabled: backendRestartAllowed,
            onRefresh: { [weak self] in self?.performCardRefreshAction() },
            onPrimary: perform,
            onRestart: restartBackend,
            targetRunning: services.targetObservation.isRunning,
            onLaunch: onLaunch == nil ? nil : perform,
            connectionMode: model.connectionMode,
            localDisconnect: model.localDisconnectAvailable,
            primaryActionOverride: hostOverride ?? model.primaryConnectionAction,
            onPrimaryOverride: perform
        )
    }

    private var launchPending: Bool { services.launch.isPending && !services.targetObservation.isRunning }

    private func performCardPrimaryAction(onLaunch: (@MainActor () -> Void)?) {
        if model.localDisconnectAvailable {
            performConnectionAction()
            return
        }
        guard !terminationRequested, backendStatus.backendAvailable, model.hostActionsEnabled, !launchPending,
              session.targetOwnershipIssue == nil, model.connectionMode != .offlineOnly else { return }
        if let override = model.primaryConnectionAction {
            guard case .action(_, true, _, let perform) = override else { return }
            if let perform {
                perform()
                return
            }
        }
        if !model.connected && !services.targetObservation.isRunning, let onLaunch {
            onLaunch()
        } else {
            performConnectionAction()
        }
    }

    private func performCardRefreshAction() {
        guard !terminationRequested, backendStatus.backendAvailable, model.canRefreshFromHost else { return }
        if session.targetOwnershipIssue != nil {
            session.refreshTargetOwnership()
            feedback.syncCurrentIssues()
            if session.hasTargetOwnership { model.targetOwnershipAcquiredFromHost() }
            objectWillChange.send()
        } else {
            targetMonitor.refresh()
            model.refreshFromHost()
        }
    }

    func performConnectionAction() {
        guard !terminationRequested, model.hostActionsEnabled else { return }
        if model.localDisconnectAvailable {
            connectionPolicy.userWillDisconnect()
            model.disconnectFromHost()
            return
        }
        guard backendStatus.backendAvailable,
              session.targetOwnershipIssue == nil, model.connectionMode != .offlineOnly else { return }
        if model.connected {
            connectionPolicy.userWillDisconnect()
            model.disconnectFromHost()
        } else {
            connectionPolicy.userWillConnect()
            model.connectFromHost(reason: .manual)
        }
    }

    private var saveManagementUnavailableReason: TrainerTextToken? {
        // An unconfirmed write can be cleared without the Worker. Otherwise one that
        // no longer starts could never give way to its update.
        let status = backendStatus
        if !terminationRequested, !status.busy, !saveManager.unconfirmedWrites.isEmpty { return nil }
        if !status.backendAvailable { return .init(key: "host.backend.error.unavailable") }
        if !status.protocolCompatible { return .init(key: "host.backend.error.protocolMismatch") }
        if terminationRequested || !model.canAcceptManagementActionsFromHost {
            return .init(key: "host.backend.error.unavailable")
        }
        return nil
    }

    var canOpenSaveManagementFromHost: Bool { saveManagementUnavailableReason == nil }

    func openSaveManagement(localization: TrainerLocalizationStore, theme: TrainerTheme) {
        guard identity.descriptor.supportsSaveManagement, canOpenSaveManagementFromHost else { return }
        toolWindows.open(
            id: "host-save-management",
            title: localization.localized("host.saveManagement"),
            localization: localization,
            theme: theme
        ) {
            self.saveManager.refresh()
            let editor = self.backupEditor(localization: localization, theme: theme)
            return TrainerToolWindowContent(canClose: { !self.saveManager.busy }) {
                TrainerSaveManagerView(model: self.saveManager, managedBackupEditor: editor)
            }
        }
    }

    /// A game that offers no Save Editor cannot open a backup in one either.
    func backupEditor(
        localization: TrainerLocalizationStore, theme: TrainerTheme = .standard
    ) -> (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        guard let open = Module.managedBackupEditor,
              resolvedManagementCatalog(localization: localization, theme: theme)?.saveEditor != nil else { return nil }
        return { snapshot in open(self.model, snapshot) }
    }

    package func resolvedManagementCatalog(
        localization: TrainerLocalizationStore,
        theme: TrainerTheme = .standard
    ) -> TrainerManagementCatalog? {
        var catalog = Module.makeManagementCatalog(
            model: model,
            localization: localization,
            toolWindows: toolWindows.actions(localization: localization, theme: theme)
        ) ?? TrainerManagementCatalog()
        if let refresh = catalog.refresh {
            catalog.refresh = TrainerManagementAction(.refreshStatus, localization: localization,
                searchAliasKeys: refresh.searchAliasKeys, searchUnavailableReason: { refresh.searchUnavailableReason },
                enabled: { refresh.isEnabled }) { [weak self] in
                guard let self else { return }
                if self.session.hasTargetOwnership {
                    refresh.perform()
                } else {
                    self.performCardRefreshAction()
                }
            }
            catalog.refresh?.actionPause = refresh.actionPause
        }
        let saveManagementAction: TrainerManagementAction? = identity.descriptor.supportsSaveManagement
            ? TrainerManagementAction(
                .saveManagement,
                localization: localization,
                searchUnavailableReason: { [weak self] in self?.saveManagementUnavailableReason },
                enabled: { [weak self] in self?.canOpenSaveManagementFromHost ?? false },
                action: { [weak self] in self?.openSaveManagement(localization: localization, theme: theme) }
            )
            : nil
        return catalog.resolvingHostDefaults(
            localization: localization,
            diagnostics: services.diagnostics,
            saveManagement: saveManagementAction
        )
    }

    package func managementGroups(
        localization: TrainerLocalizationStore,
        theme: TrainerTheme = .standard
    ) -> [TrainerManagementGroup] {
        resolvedManagementCatalog(localization: localization, theme: theme)?.groups ?? []
    }

    package func resolvedWorkbenchSearch(
        localization: TrainerLocalizationStore,
        theme: TrainerTheme = .standard
    ) -> TrainerWorkbenchSearchCatalog? {
        let management = TrainerManagementGroupSource(changes: objectWillChange) { [weak self] in
            self?.managementGroups(localization: localization, theme: theme) ?? []
        }
        return Module.resolvedWorkbenchSearch(model: model, management: management)
    }

    func registerPresentation(_ localization: TrainerLocalizationStore) {
        guard !identity.presentationKeyPrefix.isEmpty else { return }
        guard !registeredStores.contains(localization) else { return }
        let registered = localization.registerModulePresentation(
            prefix: identity.presentationKeyPrefix, resolver: identity.presentationText)
        precondition(registered, "Invalid or overlapping module presentation prefix: \(identity.presentationKeyPrefix)")
        registeredStores.add(localization)
    }

    /// Whether an unknown outcome still locks the running game against writes.
    var runningTargetNeedsRestart: Bool {
        targetMonitor.refresh()
        return backendStatus.requiresTargetRestart && services.targetObservation.isRunning
    }

    var restartLock: TrainerRestartLock? {
        backendStatus.requiresTargetRestart
            ? TrainerRestartLock(process: lockedTargetProcessIdentifier ?? lastKnownTargetProcessIdentifier)
            : nil
    }

    /// Continue the lock of the context that controlled this game before, unless
    /// the game has restarted since. The usual lifetime evidence releases it.
    func inherit(_ lock: TrainerRestartLock) {
        if let current = lastKnownTargetProcessIdentifier, current != lock.process { return }
        lastKnownTargetProcessIdentifier = lock.process
        lockedTargetProcessIdentifier = lock.process
        lockedBeforeTarget = lock.process == nil
        session.requireTargetRestart()
    }

    /// Give up what the game's next version needs, once this one has stopped.
    /// A closing view can hold this context a little longer.
    func release(_ localization: TrainerLocalizationStore) {
        subscriptions.removeAll()
        session.releaseTargetOwnership()
        packVersionLease = nil
        services.logSink.flush()
        guard registeredStores.contains(localization) else { return }
        registeredStores.remove(localization)
        localization.unregisterModulePresentation(prefix: identity.presentationKeyPrefix)
    }

    /// An `@Observable` model never publishes `objectWillChange`. Track only
    /// the `TrainerHostModel` requirements, so state that only the module page
    /// shows never reaches the Host, and a host-state change reconciles as a
    /// legacy publish does.
    private func trackHostState() {
        withObservationTracking {
            _ = (model.connected, model.connectionStatus, model.connectionDetailText, model.hostActionsEnabled,
                 model.canRefreshFromHost, model.canAcceptManagementActionsFromHost, model.connectionMode,
                 model.primaryConnectionAction, model.localDisconnectAvailable, model.hostCurrentIssues, model.launchActionFromHost, services.launch.isPending)
        } onChange: { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Reconciliation can synchronously change more host state.
                self.trackHostState()
                self.feedback.syncCurrentIssues()
                self.modelChanged()
            }
        }
    }

    private func modelChanged() {
        guard !terminationRequested else { objectWillChange.send(); return }
        let backendAvailable = backendStatus.backendAvailable
        if backendAvailable != previousBackendAvailable {
            previousBackendAvailable = backendAvailable
            if backendAvailable {
                connectionPolicy.backendBecameAvailable()
                if services.descriptor.supportsSaveManagement, !services.targetObservation.isRunning {
                    saveManager.applyStagedIfPossible()
                }
            } else {
                connectionPolicy.backendBecameUnavailable()
            }
        }
        if model.connected != previousConnected {
            previousConnected = model.connected
            connectionPolicy.connectionChanged(connected: model.connected)
        }
        reconcileAutomaticConnection()
        objectWillChange.send()
    }

    private func targetChanged(_ observed: TrainerTargetObservation) {
        let previous = services.targetObservation
        guard previous != observed else { return }
        // Bytes already waiting in the worker pipe still belong to the old
        // observation. Flush before rotating the sink; later retired bytes
        // carry their request ID and stay out of the new bundle.
        session.flushDiagnostics()
        services.targetObservation = observed
        // Already-admitted replies still settle during quit. Keep validating
        // their observations without scheduling any new lifecycle work.
        guard !terminationRequested else {
            // A lock that is already held belongs to the process before this one.
            if !backendStatus.requiresTargetRestart, let pid = observed.processIdentifier {
                lastKnownTargetProcessIdentifier = pid
            }
            session.invalidateTargetObservation()
            return
        }
        let launched = observed.launchGeneration != previous.launchGeneration
        let pidChanged = previous.processIdentifier != observed.processIdentifier
        let lockedPID = backendStatus.requiresTargetRestart ? lockedTargetProcessIdentifier : nil
        let lockedStillRunning = lockedPID.map { observed.runningProcessIdentifiers.contains($0) } == true
        let replacement = !lockedStillRunning && lastKnownTargetProcessIdentifier != nil
            && observed.processIdentifier != nil
            && lastKnownTargetProcessIdentifier != observed.processIdentifier
        // macOS can list a game seconds before it reports the launch. That late report is about
        // the process already known here, so it proves no restart, unless the lock is older.
        let alreadyKnown = observed.processIdentifier != nil &&
            lastKnownTargetProcessIdentifier == observed.processIdentifier &&
            !(lockedBeforeTarget && backendStatus.requiresTargetRestart)
        if !lockedStillRunning, let pid = observed.processIdentifier { lastKnownTargetProcessIdentifier = pid }
        if previous.isRunning && observed.isRunning && pidChanged && !launched {
            connectionPolicy.targetStateChanged(running: false, allowAutomaticConnect: false)
        }
        connectionPolicy.observeTarget(
            running: observed.isRunning, launchGeneration: observed.launchGeneration,
            allowDiscoveryConnect: false
        )
        if model.connected { connectionPolicy.retainTargetExitRefresh() }
        notifyTargetLifetime(observed)
        if !lockedStillRunning && (replacement || (launched && !alreadyKnown)) {
            session.targetLifetimeChanged()
        } else {
            session.invalidateTargetObservation()
        }
        // After the lifetime update, so the worker's first reads belong to it.
        if observed.isRunning { startBackendIfNeeded() }
        if !observed.isRunning, services.descriptor.supportsSaveManagement, backendStatus.backendAvailable {
            saveManager.applyStagedIfPossible()
        }
        reconcileAutomaticConnection()
        objectWillChange.send()
    }

    private func notifyTargetLifetime(_ observation: TrainerTargetObservation) {
        services.logSink.targetLifetimeChanged(running: observation.isRunning, identity: .init(
            processName: services.descriptor.targetProcessName,
            bundleIdentifier: services.descriptor.targetBundleIdentifier,
            processIdentifier: observation.processIdentifier
        ))
        model.hostTargetLifetimeChanged(observation: observation)
    }

    private func applicationBecameActive() {
        guard !terminationRequested else { return }
        targetMonitor.refresh()
        connectionPolicy.observeTarget(
            running: targetMonitor.isRunning, launchGeneration: targetMonitor.launchGeneration,
            allowDiscoveryConnect: false
        )
        reconcileAutomaticConnection()
        model.hostDidBecomeActive()
    }

    private func reconcileAutomaticConnection() {
        guard !terminationRequested, session.targetOwnershipIssue == nil else { return }
        let status = backendStatus
        switch connectionPolicy.nextAutomaticAction(
            foreground: NSApp?.isActive == true,
            backendAvailable: status.backendAvailable, busy: status.busy,
            connected: model.connected, actionsEnabled: model.hostActionsEnabled,
            recoveryAllowed: backendRestartAllowed, requiresTargetRestart: status.requiresTargetRestart,
            connectionMode: model.connectionMode
        ) {
        case .refreshAfterTargetExit:
            model.refreshFromHost()
        case .restartBackend:
            restartBackend(resetRecoveryBudget: false)
        case .connect(let targetJustLaunched):
            model.connectFromHost(reason: .automatic(targetJustLaunched: targetJustLaunched))
        case .none:
            break
        }
    }

    func beginTermination() {
        terminationRequested = true
        // A clean quit must reset settings left by an earlier session even
        // if this one never selected the game. Start only the transport so
        // quit can use the module reset without running its startup reads.
        if !backendStartAttempted, session.targetOwnershipIssue == nil, hasSettingsToResetOnQuit {
            _ = startBackend()
        }
        model.beginTerminationFromHost()
        session.beginTermination()
        toolWindows.setInteractionEnabled(false)
    }

    private var hasSettingsToResetOnQuit: Bool {
        let root = BackendDataLayout.root()
        return identity.quitResetSettingsPaths.contains {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        let stop = { [session, logSink = services.logSink] in
            session.flushDiagnostics()
            session.stop(suppressTerminationError: true)
            logSink.flush()
            completion()
        }
        if session.targetOwnershipIssue == nil {
            model.prepareForTermination(completion: stop)
        } else {
            stop()
        }
    }
}

extension TrainerGameContext where Module: TrainerGameModule {
    package convenience init() {
        self.init(session: TrainerBackendSession(bundledFor: Module.descriptor, acquireTargetOwnership: {
            try TrainerTargetOwnership.acquire(for: Module.descriptor)
        }), startsBackendOnDemand: true)
    }

    package convenience init(localization: TrainerLocalizationStore) {
        self.init()
        registerPresentation(localization)
    }

    convenience init(
        session: TrainerBackendSession,
        backendScriptURL: URL? = nil,
        logSink: TrainerLogSink? = nil,
        targetMonitor: TrainerTargetProcessMonitor? = nil,
        localization: TrainerLocalizationStore? = nil,
        startsBackendOnDemand: Bool = false,
        makeModel: ((TrainerModuleServices) -> Module.Model)? = nil
    ) {
        self.init(identity: TrainerGameIdentity(Module.self), session: session, backendScriptURL: backendScriptURL,
                  logSink: logSink, targetMonitor: targetMonitor, localization: localization,
                  startsBackendOnDemand: startsBackendOnDemand, makeModel: makeModel ?? Module.makeModel)
    }
}

/// The unknown-outcome lock of a context that has left, with the last game
/// process it had seen when the lock began.
struct TrainerRestartLock {
    let process: pid_t?
}

@MainActor
package final class AnyTrainerGameContext: ObservableObject, Identifiable {
    package nonisolated let descriptor: GameModuleDescriptor
    package nonisolated var id: String { descriptor.id }
    /// Empty for a module built into the App.
    package let moduleVersion: String
    fileprivate let presentationKeyPrefix: String
    let content: AnyView
    private let sidebarCard: (Bool, @escaping () -> Void) -> AnyView
    private let setPageVisible: (Bool) -> Void
    private let storage: Any
    private let managementGroupsValue: (TrainerLocalizationStore) -> [TrainerManagementGroup]
    private let connectedValue: () -> Bool
    private let canTerminateValue: () -> Bool
    private let terminate: (@escaping () -> Void) -> Void
    private let readToolCloseStamps: () -> TrainerToolCloseApprovals
    private let approveWindowClose: (TrainerToolCloseApprovals, @escaping (TrainerToolCloseApprovals?) -> Void) -> Void
    private let closeWindows: () -> Void
    private let registerPresentationResolver: (TrainerLocalizationStore) -> Void
    #if MGT_DEVELOPMENT_WORKER
    fileprivate let replaceWorker: @MainActor (Bool) async throws -> Void
    #endif
    private let startBackend: () -> Void
    fileprivate let workerIsStarted: () -> Bool
    fileprivate let runningTargetNeedsRestart: () -> Bool
    fileprivate let launchIsPending: () -> Bool
    fileprivate let hasOpenToolWindows: () -> Bool
    fileprivate let hasUnconfirmedSaveWrite: () -> Bool
    fileprivate let ownsToolWindow: (NSWindow) -> Bool
    fileprivate let targetIsRunning: () -> Bool
    private let backendStatusValue: () -> TrainerBackendStatus
    fileprivate let restartLock: () -> TrainerRestartLock?
    fileprivate let inherit: (TrainerRestartLock) -> Void
    fileprivate let release: (TrainerLocalizationStore) -> Void
    private var subscription: AnyCancellable?

    package init<Module>(_ context: TrainerGameContext<Module>, version: String = "") {
        descriptor = context.identity.descriptor
        moduleVersion = version
        presentationKeyPrefix = context.identity.presentationKeyPrefix
        storage = context
        managementGroupsValue = { context.managementGroups(localization: $0) }
        content = AnyView(TrainerHostView(context: context))
        sidebarCard = { selected, onSelect in
            AnyView(TrainerHostSidebarCard(context: context, selected: selected, onSelect: onSelect))
        }
        setPageVisible = { visible in
            context.pageVisibility.setVisible(visible)
            context.navigation.setVisible(visible)
        }
        connectedValue = { context.model.connected }
        canTerminateValue = { context.canTerminate }
        terminate = context.prepareForTermination
        readToolCloseStamps = { context.toolWindows.closeStamps }
        approveWindowClose = context.toolWindows.approveApplicationClose
        closeWindows = context.toolWindows.closeAll
        suspendInteraction = context.beginTermination
        registerPresentationResolver = context.registerPresentation
        startBackend = context.startBackendIfNeeded
        workerIsStarted = { context.session.isStarted }
        runningTargetNeedsRestart = { context.runningTargetNeedsRestart }
        launchIsPending = { context.services.launch.isPending }
        restartLock = { context.restartLock }
        hasOpenToolWindows = { context.toolWindows.hasOpenWindows }
        hasUnconfirmedSaveWrite = { !context.saveManager.unconfirmedWrites.isEmpty }
        ownsToolWindow = context.toolWindows.owns
        targetIsRunning = { context.targetMonitor.refresh(); return context.services.targetObservation.isRunning }
        backendStatusValue = { context.backendStatus }
        inherit = context.inherit
        release = context.release
        #if MGT_DEVELOPMENT_WORKER
        replaceWorker = { rollback in
            // Quit may be waiting for a build that failed before any status change.
            defer { context.objectWillChange.send() }
            let times = try await context.session.replaceDevelopmentWorker(
                rollback: rollback,
                workspaceOpen: { context.saveManager.busy || context.toolWindows.hasOpenWindows },
                willRestart: context.model.backendWillRestart
            )
            context.model.backendDidStart()
            context.services.logSink.append("Development worker replaced: \(times)")
        }
        #endif
        subscription = context.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var connected: Bool { connectedValue() }
    var canTerminate: Bool { canTerminateValue() }
    var backendStatus: TrainerBackendStatus { backendStatusValue() }

    func makeSidebarCard(selected: Bool, onSelect: @escaping () -> Void) -> AnyView {
        sidebarCard(selected, onSelect)
    }
    func pageVisibilityChanged(_ visible: Bool) { setPageVisible(visible) }
    func startBackendIfNeeded() { startBackend() }
    func managementGroups(localization: TrainerLocalizationStore) -> [TrainerManagementGroup] {
        managementGroupsValue(localization)
    }

    package func typed<Module: TrainerGameWorkbench>(as module: Module.Type) -> TrainerGameContext<Module>? {
        storage as? TrainerGameContext<Module>
    }

    func prepareForTermination(completion: @escaping () -> Void) { terminate(completion) }
    var toolCloseStamps: TrainerToolCloseApprovals { readToolCloseStamps() }
    func approveClosingToolWindows(
        keeping previous: TrainerToolCloseApprovals,
        completion: @escaping (TrainerToolCloseApprovals?) -> Void
    ) {
        approveWindowClose(previous, completion)
    }
    func closeToolWindows() { closeWindows() }
    private let suspendInteraction: () -> Void
    func suspendUserActions() { suspendInteraction() }
    func registerPresentation(_ localization: TrainerLocalizationStore) {
        registerPresentationResolver(localization)
    }
}

/// One version of a game's module to add while the App runs. Its identity is
/// checked before `makeContext` runs, because a new context can start its worker.
@MainActor
package struct TrainerModuleVersion {
    let id: String
    let version: String
    let presentationKeyPrefix: String
    let makeContext: () -> AnyTrainerGameContext

    package init<Module: TrainerGameModule>(_ version: String, makeContext: @escaping @MainActor () -> TrainerGameContext<Module>) {
        id = Module.descriptor.id
        self.version = version
        presentationKeyPrefix = Module.presentationKeyPrefix
        self.makeContext = { AnyTrainerGameContext(makeContext(), version: version) }
    }

    /// A pack is read and checked before this; only opening it is left.
    init(_ pack: TrainerGamePack, defaults: UserDefaults, shortcutStorageAllowed: Bool = true, allowShortcutPersistence: Bool = true) {
        id = pack.identity.descriptor.id
        version = pack.version
        presentationKeyPrefix = pack.identity.presentationKeyPrefix
        makeContext = { AnyTrainerGameContext(
            TrainerGameContext<TrainerPackGame>(pack: pack, defaults: defaults, shortcutStorageAllowed: shortcutStorageAllowed,
                allowShortcutPersistence: allowShortcutPersistence),
            version: pack.version) }
    }
}

/// Why the set of games did not change. Every game keeps working, and the
/// caller can try again when the reason is gone.
package enum TrainerGameChangeRefusal: Equatable {
    case quitting, anotherChangeRunning, alreadyInstalled, notInstalled
    /// Malformed, or overlaps the keys of the Host or another game.
    case presentationPrefix
    case connected
    /// A request, save operation or tool window is still working.
    case busy
    /// An unknown outcome locks the running game until it restarts.
    case targetRestartRequired
    /// The player kept a tool window that has unsaved work.
    case toolWindowKept
    /// The caller could not record the change.
    case notRecorded
}

/// Why a game's module cannot change right now. It never names another game.
package enum TrainerGameHold: Equatable {
    case quitting, changing, targetRestartRequired, connected, busy, toolWindow, editing
    /// The running game may hold code that only its exit replaces.
    case gameRunning
    /// The player has not cleared the warning about a save write with an unknown
    /// outcome. Only this version's Save Management shows it.
    case saveUnconfirmed
}

@MainActor
package final class TrainerApplicationCoordinator: ObservableObject {
    @Published package private(set) var contexts: [AnyTrainerGameContext]
    @Published package var selectedGameID: String? {
        didSet {
            // Cancel pending navigation synchronously, before SwiftUI updates
            // visibility. A captured old-page callback cannot scroll it later.
            contexts.forEach { $0.pageVisibilityChanged($0.id == selectedGameID) }
            if let selectedGameID, !mountedGameIDs.contains(selectedGameID) { mountedGameIDs.insert(selectedGameID) }
            context(id: selectedGameID)?.startBackendIfNeeded()
            if !terminationRequested { GlobalHotkeys.selectGame(selectedGameID) }
        }
    }
    /// Games whose page has been selected since launch. A page is built on its
    /// first selection and then stays mounted, so launch builds one page and a
    /// page the player returns to keeps its drafts. Selection also starts the
    /// game's worker, so launch starts one for the selected game.
    @Published package private(set) var mountedGameIDs: Set<String>
    private let localization: TrainerLocalizationStore
    private var subscriptions: [String: AnyCancellable] = [:]
    @Published package private(set) var terminationRequested = false
    private var approvingTermination = false
    /// The game that is shutting down to be replaced or removed.
    @Published private(set) var stoppingGameID: String?
    private var changingGames = false
    private var quitAfterChange: (() -> Void)?
    private var restartLocks: [String: TrainerRestartLock] = [:]
    /// Every game on quit, or the one being replaced or removed.
    private var stoppingContexts: [AnyTrainerGameContext] = []
    private var terminationCompletion: (() -> Void)?
    private var nextTerminationIndex = 0
    private var finalizingContext = false
    private var finalizationStarted = false

    package init(contexts: [AnyTrainerGameContext], localization: TrainerLocalizationStore) {
        self.contexts = contexts
        self.localization = localization
        contexts.forEach { $0.registerPresentation(localization) }
        selectedGameID = contexts.first?.id
        mountedGameIDs = Set(contexts.prefix(1).map(\.id))
        contexts.forEach { $0.pageVisibilityChanged($0.id == selectedGameID) }
        contexts.first?.startBackendIfNeeded()
        GlobalHotkeys.selectGame(selectedGameID)
        contexts.forEach(observe)
    }

    private func observe(_ context: AnyTrainerGameContext) {
        subscriptions[context.id] = context.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.attemptTermination()
        }
    }

    /// A game that is shutting down takes no new work.
    package func context(id: String?) -> AnyTrainerGameContext? {
        contexts.first { $0.id == id && $0.id != stoppingGameID }
    }

    package func addGame(_ game: TrainerModuleVersion) -> TrainerGameChangeRefusal? {
        if let refusal = refusal(adding: game.id, prefix: game.presentationKeyPrefix) { return refusal }
        contexts.append(open(game))
        selectedGameID = selectedGameID ?? game.id
        return nil
    }

    func refusal(adding id: String, prefix: String) -> TrainerGameChangeRefusal? {
        if let refusal = changeRefusal { return refusal }
        guard !contexts.contains(where: { $0.id == id }) else { return .alreadyInstalled }
        return canPresent(prefix, for: id) ? nil : .presentationPrefix
    }

    /// Stop the installed version as quitting would, then open the new one in its place.
    /// `record` runs once, when nothing else can refuse the change. If it returns false, the installed version stays.
    package func replaceGame(with game: TrainerModuleVersion, record: @escaping () -> Bool = { true },
                             completion: @escaping (TrainerGameChangeRefusal?) -> Void) {
        changeGame(game.id, to: game, record: record, completion: completion)
    }

    package func removeGame(id: String, completion: @escaping (TrainerGameChangeRefusal?) -> Void) {
        changeGame(id, to: nil, record: { true }, completion: completion)
    }

    /// Whether a change may happen without asking the player anything. An open
    /// tool window or a field being edited holds it, even without a draft.
    func hold(on id: String) -> TrainerGameHold? {
        if let refusal = changeRefusal { return refusal == .quitting ? .quitting : .changing }
        guard let game = contexts.first(where: { $0.id == id }) else { return nil }
        if game.runningTargetNeedsRestart() { return .targetRestartRequired }
        if game.connected { return .connected }
        if game.hasUnconfirmedSaveWrite() { return .saveUnconfirmed }
        if game.hasOpenToolWindows() { return .toolWindow }
        if !game.canTerminate || game.launchIsPending() { return .busy }
        // The Host window and its sheets show the selected game's page. A tool
        // window belongs to its own game, whichever page is selected. A closed
        // window can stay in this list with its field still active.
        let editing = id == selectedGameID && NSApplication.shared.windows.contains { window in
            (window.isVisible || window.isMiniaturized || NSApplication.shared.isHidden)
                && (window.firstResponder as? NSTextView)?.isFieldEditor == true
                && !contexts.contains { $0.ownsToolWindow(window) }
        }
        return editing ? .editing : nil
    }

    func targetIsRunning(_ id: String) -> Bool {
        contexts.first { $0.id == id }?.targetIsRunning() == true
    }

    private var changeRefusal: TrainerGameChangeRefusal? {
        if approvingTermination || terminationRequested || quitAfterChange != nil { return .quitting }
        return changingGames ? .anotherChangeRunning : nil
    }

    /// Whether the texts of a new version of `id` would leave every other game's alone.
    func canPresent(_ prefix: String, for id: String) -> Bool {
        prefix.isEmpty || localization.canRegisterModulePresentation(
            prefix: prefix, replacing: contexts.first { $0.id == id }?.presentationKeyPrefix ?? "")
    }

    private func open(_ game: TrainerModuleVersion) -> AnyTrainerGameContext {
        let context = game.makeContext()
        // Before the new worker's greeting, so before any request can reach the game.
        if let lock = restartLocks.removeValue(forKey: game.id) { context.inherit(lock) }
        context.registerPresentation(localization)
        observe(context)
        return context
    }

    private func changeGame(_ id: String, to game: TrainerModuleVersion?, record: @escaping () -> Bool,
                            completion: @escaping (TrainerGameChangeRefusal?) -> Void) {
        if let refusal = changeRefusal { completion(refusal); return }
        guard let old = contexts.first(where: { $0.id == id }) else { completion(.notInstalled); return }
        if let game {
            guard game.version != old.moduleVersion else { completion(.alreadyInstalled); return }
            guard canPresent(game.presentationKeyPrefix, for: id) else { completion(.presentationPrefix); return }
        }
        func stopRefusal() -> TrainerGameChangeRefusal? {
            if old.runningTargetNeedsRestart() { return .targetRestartRequired }
            if old.connected { return .connected }
            // The next version would not know that the game is about to appear, and could open it again.
            // Nor would it know of a save write that the player still has to check.
            return old.canTerminate && !old.launchIsPending() && !old.hasUnconfirmedSaveWrite() ? nil : .busy
        }
        if let refusal = stopRefusal() { completion(refusal); return }
        changingGames = true
        func finish(_ refusal: TrainerGameChangeRefusal?) {
            changingGames = false
            let quit = quitAfterChange
            quitAfterChange = nil
            // A failed durable record did not change the installed game.
            // Publishing it as progress would immediately retry the same
            // failed rollback on the library's next reconciliation.
            if refusal != .notRecorded { objectWillChange.send() }
            completion(refusal)
            quit?()
        }
        approveClosingToolWindows(of: [old]) { [self] approved in
            // The game stayed usable while a window asked the player.
            if let refusal = approved ? stopRefusal() : .toolWindowKept { finish(refusal); return }
            guard record() else { finish(.notRecorded); return }
            stoppingGameID = id
            GlobalHotkeys.retire(gameID: id)
            stop([old]) { [self] in
                install(game, inPlaceOf: old)
                finish(nil)
            }
        }
    }

    private func install(_ game: TrainerModuleVersion?, inPlaceOf old: AnyTrainerGameContext) {
        // Its own shutdown requests can also end with an unknown outcome.
        restartLocks[old.id] = old.restartLock()
        subscriptions[old.id] = nil
        old.release(localization)
        let index = contexts.firstIndex { $0 === old }!
        var games = contexts
        games.remove(at: index)
        if let game { games.insert(open(game), at: index) }
        contexts = games
        mountedGameIDs.remove(old.id)
        stoppingGameID = nil
        // The next game in the sidebar takes a removed selection. Assigning an
        // unchanged one shows or hides the new version's page.
        selectedGameID = games.contains { $0.id == selectedGameID }
            ? selectedGameID : games.indices.contains(index) ? games[index].id : games.last?.id
    }

    #if MGT_DEVELOPMENT_WORKER
    package func replaceSelectedWorker(rollback: Bool) {
        guard !terminationRequested, let selected = context(id: selectedGameID) else { return }
        Task { @MainActor in
            do {
                try await selected.replaceWorker(rollback)
            } catch {
                guard !terminationRequested, let window = NSApp.mainWindow else { return }
                let alert = NSAlert()
                alert.messageText = selected.descriptor.displayName
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
    #endif

    package func prepareForTermination(completion: @escaping (Bool) -> Void) {
        guard !approvingTermination, !terminationRequested else { return }
        // A game that is being replaced or removed finishes first.
        guard !changingGames else {
            quitAfterChange = { [weak self] in self?.prepareForTermination(completion: completion) }
            return
        }
        approvingTermination = true
        approveClosingToolWindows(of: contexts) { [self] approved in
            approvingTermination = false
            guard approved else {
                objectWillChange.send()
                completion(false)
                return
            }
            terminationRequested = true
            GlobalHotkeys.selectGame(nil)
            stop(contexts) { completion(true) }
        }
    }

    private func approveClosingToolWindows(of contexts: [AnyTrainerGameContext], completion: @escaping (Bool) -> Void) {
        var approvals = Array(repeating: TrainerToolCloseApprovals(), count: contexts.count)

        func approve(_ index: Int) {
            if index == contexts.count {
                // Other windows remain usable during a sheet. Recheck them
                // all before making shutdown irreversible.
                if !zip(contexts, approvals).allSatisfy({ $0.0.toolCloseStamps == $0.1 }) {
                    approve(0)
                    return
                }
                completion(true)
                return
            }
            contexts[index].approveClosingToolWindows(keeping: approvals[index]) { approved in
                if let approved {
                    approvals[index] = approved
                    approve(index + 1)
                } else {
                    completion(false)
                }
            }
        }

        approve(0)
    }

    private func stop(_ contexts: [AnyTrainerGameContext], completion: @escaping () -> Void) {
        stoppingContexts = contexts
        nextTerminationIndex = 0
        finalizationStarted = false
        terminationCompletion = completion
        contexts.forEach { $0.suspendUserActions() }
        attemptTermination()
    }

    private func attemptTermination() {
        guard terminationCompletion != nil, !finalizingContext else { return }
        if !finalizationStarted {
            guard stoppingContexts.allSatisfy(\.canTerminate) else { return }
            finalizationStarted = true
        }
        guard nextTerminationIndex < stoppingContexts.count else {
            stoppingContexts.forEach { $0.closeToolWindows() }
            // Quit does not wait for the workers to exit. A game's next version
            // does: it must not start beside the old worker.
            guard terminationRequested || !stoppingContexts.contains(where: { $0.workerIsStarted() }) else { return }
            let completion = terminationCompletion
            terminationCompletion = nil
            stoppingContexts = []
            completion?()
            return
        }
        let context = stoppingContexts[nextTerminationIndex]
        guard context.canTerminate else { return }
        finalizingContext = true
        context.prepareForTermination { [weak self] in
            guard let self else { return }
            self.finalizingContext = false
            self.nextTerminationIndex += 1
            self.attemptTermination()
        }
    }
}
