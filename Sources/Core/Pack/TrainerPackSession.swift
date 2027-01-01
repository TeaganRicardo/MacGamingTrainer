import Darwin
import Dispatch
import Foundation

/// What the model knows about the game beside the Worker's reports.
struct TrainerPackFollowing {
    /// What the Host last said about the game's process.
    var target: TrainerTargetObservation?
    /// The game the player disconnected from. Only the player connects to it again.
    var disconnected: Disconnected?
    /// The Host is ending this game's session, so nothing is asked or connected by itself any more.
    var ending = false
    /// The Worker sent a lifecycle signal, and nothing has asked for a report since.
    var signalled = false
    /// The player's own Refresh is independent of a transient native readiness signal. It leaves
    /// as soon as nothing is under way, because Disconnect is held back until then.
    var manualRefreshWaits = false
    /// The player's own Refresh is in the queue, as a read or as a connect, and has not left yet.
    var clickIsQueued = false
    var hasQuestion: Bool { signalled || manualRefreshWaits }
    var asking = false
    /// The last report that did not come from `session.connect` was the first to say `waiting`.
    var connects = false
    /// A connected log-driven module retired its prior scene. Only a fresh
    /// reply after actual native readiness may restore those readings.
    enum RuntimeReadiness { case awaiting, readyToRead, reading }
    var runtimeReadiness: RuntimeReadiness? { didSet { if runtimeReadiness == nil { retiredScene = nil } } }
    var retiredScene: RetiredScene?
    var search: Task<Void, Never>?
    var processWatch: (pid: pid_t, source: DispatchSourceProcess)?

    /// One question answers every signal so far. It keeps showing a click that it also answers.
    /// A click that is already in the queue is not part of it: that request has its own answer.
    mutating func takeQuestion() -> TrainerRequestActivity {
        defer { (signalled, manualRefreshWaits) = (false, false) }
        return manualRefreshWaits ? .connection : .ordinary
    }

    mutating func cancelQuestion() {
        signalled = false
        retireClick()
    }

    /// A click is about the process and the Worker of its time. Neither a new one nor its first report owes an answer.
    mutating func retireClick() {
        manualRefreshWaits = false
        clickIsQueued = false
    }

    struct Disconnected: Equatable {
        /// Nil until macOS names the process.
        var process: Int32?
    }

    /// The scene that ended, for a game whose log missed the line that a load is complete.
    struct RetiredScene {
        var owners: [String: String]
        /// A report since then showed the game loading, with nobody there.
        var left = false

        /// Whether a new report must be about another scene. The first owners seen are only a baseline.
        /// A menu forgets the load before it; a report without a certain scene changes nothing.
        mutating func ended(_ scene: [String: Any]?) -> Bool {
            switch (scene?["phase"] as? String).flatMap(WorkbenchState.Scene.Phase.init(rawValue:)) {
            case nil: return false
            case .loading: left = true; return false
            case .menu: left = false; return false
            case .ready:
                let now = scene?["owners"] as? [String: String] ?? [:]
                if left || owners.contains(where: { kind, id in now[kind].map { $0 != id } == true }) { return true }
                owners.merge(now) { _, new in new }
                return false
            }
        }
    }
}

/// When to ask the Worker again without the player. Nothing here runs on a clock
/// except the search for a game that is being launched, which ends with the launch.
extension TrainerPackModel {
    var waiting: Bool { state?.waiting == true }

    func followGame() {
        guard let lifecycle else { return }
        let target = services.targetObservation
        following.target = target
        lifecycle.onEvent = { [weak self] signal in
            guard let self, !following.ending else { return }
            let reset = signal == .runtimeReset && connected ? workbench.session.runtimeReset : nil
            let policy = workbench.session.deferAutomaticConnectUntilReady
            let followingConnectedLog = policy != nil && (connected || following.runtimeReadiness != nil)
            if signal.endsReadings {
                let keepAwaiting = TrainerLaunchReadinessGate.retainsUnclaimedMetricDraft(on: signal,
                    connected: connected, runtimeReadinessPending: following.runtimeReadiness != nil,
                    readyScene: state?.scene?.phase == .ready)
                if followingConnectedLog {
                    following.runtimeReadiness = .awaiting
                    following.retiredScene = .init(owners: following.retiredScene?.owners ?? state?.scene?.owners ?? [:])
                    following.signalled = false
                    following.connects = false
                }
                retireReadings(statusText: followingConnectedLog
                    ? .init(signal == .mainMenu ? "host.status.mainMenu" : "host.status.loading") : nil,
                    keepingAwaiting: keepAwaiting)
            }
            if let policy {
                if policy.ready.contains(signal.rawValue) { launchReadiness.observeRuntimeReady() }
                if policy.reset.contains(signal.rawValue) { launchReadiness.observeRuntimeReset() }
            }
            // A native generation reset must reach the Worker before status
            // re-reads that generation. It is not a poll or a user edit.
            if let reset, issue(reset) == nil {
                send(reset, operation: "host.refreshStatus", announceSuccess: false)
            }
            if followingConnectedLog {
                // A menu signal can be a startup barrier release but not a
                // connected scene read. The room/runtime completion is the
                // only attached observation trigger declared by these sources.
                guard let policy, policy.ready.contains(signal.rawValue),
                      signal == .roomLoaded || signal == .runtimeReady else { return }
                if following.runtimeReadiness != nil {
                    following.runtimeReadiness = .readyToRead
                }
            }
            following.signalled = true
            askAfterSignal()
        }
        // A new subscription cannot use what an earlier one announced. The player's Refresh is still owed.
        lifecycle.onAvailability = { [weak self] available in
            guard let self else { return }
            if available != true { following.signalled = false }
            guard workbench.session.deferAutomaticConnectUntilReady != nil else { return }
            if available == nil {
                launchReadiness.observeRuntimeReset()
            } else if available == false {
                // No lifecycle source can answer; preserve normal explicit
                // and following observation routes when it cannot report.
                if launchReadiness.isPending { launchReadiness.observeRuntimeReady() }
                if following.runtimeReadiness != nil {
                    following.runtimeReadiness = .readyToRead
                    following.signalled = true
                }
                askAfterSignal()
            }
        }
        lifecycle.targetLifetimeChanged(running: target.isRunning, pid: target.processIdentifier)
        if let pid = target.processIdentifier {
            watchTargetProcess(pid: pid)
        } else {
            stopWatchingTargetProcess()
        }
    }

    func stopFollowing() {
        lifecycle?.stop()
        following.search?.cancel()
        following.search = nil
        stopWatchingTargetProcess()
        following.cancelQuestion()
        following.connects = false
        following.runtimeReadiness = nil
        launchReadiness.cancel()
    }

    /// Whether the player disconnected from the game that runs now.
    var isHeld: Bool {
        guard let disconnected = following.disconnected else { return false }
        return disconnected.process == services.targetObservation.processIdentifier
    }

    /// One question answers all signals so far, once no request is under way.
    func askAfterSignal() {
        guard following.hasQuestion || launchReadiness.isPending, !following.asking else { return }
        following.asking = true
        // The session turns idle before it applies the reply.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            following.asking = false
            guard !status.busy, !following.ending else { return }
            // All already-delivered lifecycle messages and the current
            // business receipt settle before a new native attachment.
            if consumeDeferredLaunchConnect() { return }
            guard following.manualRefreshWaits || following.runtimeReadiness != .awaiting && following.signalled else { return }
            let activity = following.takeQuestion()
            // A signal can also have cancelled the question for the first report. The player's own is always asked.
            if activity == .connection || waiting || connected || state == nil || workbench.session.observedReadiness { refresh(activity) }
        }
    }

    /// The Worker reported for the first time that it is not done connecting.
    func connectIfNewlyWaiting() {
        // A queued sidebar Connect owns this attach. A queued Refresh can
        // settle the observation first; do not spend its pending attach here.
        guard following.connects, status.connectionActivity == nil else { return }
        following.connects = false
        connectAgain(applying: workbench.session.deferAutomaticConnectUntilReady == nil)
    }

    /// Only the actual readiness signal may spend the new-launch attach intent.
    @discardableResult
    func consumeDeferredLaunchConnect() -> Bool {
        guard status.connectionActivity == nil, mayRestoreLiveIntent, launchReadiness.isPending, !isHeld, services.targetObservation.isRunning,
              let connect = workbench.session.connect, sessionIssue(.connect) == nil,
              !workbench.session.observedReadiness || connectionMode == .attachable,
              launchReadiness.consumeIfEligible(backendAvailable: status.backendAvailable,
                   busy: status.busy, connected: connected, exiting: following.ending,
                   requiresTargetRestart: status.requiresTargetRestart) else { return false }
        following.cancelQuestion()
        send(connect, operation: "host.connectGame", activity: .connection, announceSuccess: false)
        return true
    }

    /// False if the player disconnected, the game is not there yet or the command is not admitted.
    @discardableResult
    func connectAgain(applying settings: Bool = false, clicked: Bool = false) -> Bool {
        guard status.connectionActivity == nil, let connect = followUpConnect(applying: settings) else { return false }
        sendRefresh(connect, activity: .connection, clicked: clicked,
                    canDispatch: { [weak self] in self?.followUpConnect(applying: settings) == connect })
        return true
    }

    /// `clicked` is the player's own Refresh. It is still owed if the queue drops it, because its scene ended or its
    /// connect is not needed any more. A refusal is its answer.
    func sendRefresh(_ action: Action, activity: TrainerRequestActivity, clicked: Bool,
                     canDispatch: (() -> Bool)? = nil, completion: ((Bool) -> Void)? = nil) {
        if clicked { following.clickIsQueued = true }
        send(action, operation: "host.refreshStatus", interaction: .observation, activity: activity, announceSuccess: false,
             canDispatch: canDispatch, started: { [weak self] in
                 if clicked { self?.following.clickIsQueued = false }
             }, failed: { [weak self] failure in
                 guard clicked, let self, following.clickIsQueued else { return }
                 following.clickIsQueued = false
                 guard failure.code == "backend_cancelled", !following.ending, status.backendAvailable else { return }
                 following.manualRefreshWaits = true
                 askAfterSignal()
             }, completion: completion)
    }

    private func followUpConnect(applying settings: Bool) -> Action? {
        // An attached page can still be waiting for an uncommitted or
        // refused setting. Refreshing that report must not replay its write:
        // only the report that is the first to say so applies it, once.
        guard mayRestoreLiveIntent, following.runtimeReadiness == nil, settings || !connected,
              waiting, !launchReadiness.isPending, !isHeld, !following.ending, services.targetObservation.isRunning,
              let connect = workbench.session.connect, sessionIssue(.connect) == nil,
              !workbench.session.observedReadiness || connectionMode == .attachable else { return nil }
        return connect
    }

    func watchTargetProcess(pid: pid_t) {
        guard !following.ending, pid > 0 else {
            stopWatchingTargetProcess()
            return
        }
        if following.processWatch?.pid == pid { return }
        stopWatchingTargetProcess()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.following.processWatch?.pid == pid else { return }
                self.stopWatchingTargetProcess()
                self.services.refreshTargetPresence()
            }
        }
        following.processWatch = (pid, source)
        source.resume()
        // Catch a process that exited between observation and arming EVFILT_PROC.
        if kill(pid, 0) != 0 && errno == ESRCH {
            stopWatchingTargetProcess()
            services.refreshTargetPresence()
        }
    }

    func stopWatchingTargetProcess() {
        guard let watch = following.processWatch else { return }
        following.processWatch = nil
        watch.source.cancel()
    }

    /// macOS announces only applications, and a Worker may start a bare process.
    /// Once a PID is known, watch it via `DispatchSourceProcess` (`EVFILT_PROC`);
    /// keep a bounded low-frequency fallback only for external launcher handoffs
    /// while no PID handle exists yet.
    func searchForLaunchedGame() {
        following.search?.cancel()
        following.search = nil
        guard !following.ending else { return }
        services.refreshTargetPresence()
        if let pid = services.targetObservation.processIdentifier {
            watchTargetProcess(pid: pid)
            return
        }
        guard services.launch.isPending else { return }
        following.search = Task { [weak self] in
            defer { self?.following.search = nil }
            while !Task.isCancelled, let self, !self.following.ending, self.services.launch.isPending {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, !self.following.ending, self.services.launch.isPending else { break }
                self.services.refreshTargetPresence()
                if let pid = self.services.targetObservation.processIdentifier {
                    self.watchTargetProcess(pid: pid)
                    break
                }
            }
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        let previous = following.target
        let sameKnownProcess = workbench.session.deferAutomaticConnectUntilReady != nil && previous?.isRunning == true && observation.isRunning &&
            observation.processIdentifier != nil && previous?.processIdentifier == observation.processIdentifier
        let readinessChanged = workbench.session.observedReadiness && previous != observation && !sameKnownProcess
        following.target = observation
        if let pid = observation.processIdentifier {
            following.search?.cancel()
            following.search = nil
            watchTargetProcess(pid: pid)
        } else {
            stopWatchingTargetProcess()
        }
        if readinessChanged { retireObservedReadiness() }
        if let disconnected = following.disconnected {
            if let process = disconnected.process {
                // Once the process has ended, macOS can give its number to a later one.
                if !observation.runningProcessIdentifiers.contains(process) { following.disconnected = nil }
            } else {
                following.disconnected = .init(process: observation.processIdentifier)
            }
        }
        if previous != observation {
            advanceAwaitingMetricTarget(to: observation)
            cancelActionQuestion()
            if !sameKnownProcess {
                following.retireClick()
                retireResourceCatalogAuthority()
                launchReadiness.targetLifetimeChanged()
                following.runtimeReadiness = nil
            }
            retireMaintenance()
        }
        if sameKnownProcess, connected, !status.requiresTargetRestart {
            // The attached process and its last scene authority did not end.
            // Retire draft callbacks for the notification, not the session or
            // its pending native scene-readiness fence.
            if previous != observation { retireEdits(keepingAwaiting: true) }
            return
        }
        // A definitive application launch notification can name a process
        // already discovered and observed. Keep that subscription's proof.
        if !sameKnownProcess {
            lifecycle?.targetLifetimeChanged(running: observation.isRunning, pid: observation.processIdentifier)
        }
        if connected {
            retire(keepingAwaiting: true)
            // The Host asks again by itself, except while an unknown outcome locks the game.
            // The settings can still be read then.
            guard status.requiresTargetRestart || readinessChanged else { return }
        } else if waiting {
            if previous?.isRunning == true {
                if observation.isRunning, previous?.processIdentifier == observation.processIdentifier, !readinessChanged { return }
                // The report is about a process that ended. One that macOS only names now goes on.
                if !observation.isRunning || previous?.processIdentifier != nil { retire(keepingAwaiting: true) }
            }
        } else {
            // Settings a Worker reports without the game outlive the process. But the locked process
            // can also end while the page has no connection or no report.
            // So can the process that an issue on the page is about.
            let issueEnded = previous?.isRunning == true && !sameKnownProcess && previous != observation
                && state?.currentIssues?.isEmpty == false
            guard readinessChanged || issueEnded || status.requiresTargetRestart && !observation.isRunning else { return }
        }
        // The session has to know about the change first.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.following.target == observation else { return }
            self.refresh()
        }
    }

    func hostDidBecomeActive() {
        guard following.runtimeReadiness == nil else { return }
        if connected || waiting || workbench.session.observedReadiness && services.targetObservation.isRunning { refreshAutomaticallyFromHost() }
    }

    /// Requests already sent still settle, and the Host sends `session.quit` itself.
    func beginTerminationFromHost() {
        following.ending = true
        services.feedback.setLaunchUnconfirmed(false)
        retirePendingMetricIntents()
        cancelActionQuestion()
        retireMaintenance()
        stopFollowing()
    }
}

private extension BackendLifecycleSignal {
    /// The game left what the last report describes. The others say that there is something new to read.
    var endsReadings: Bool {
        switch self {
        case .mainMenu, .runtimeReset, .roomTransitionStarted: true
        case .observationAvailable, .observationUnavailable, .initialMenu, .initialLoading, .bootReady, .roomLoaded,
             .runtimeReady: false
        }
    }
}
