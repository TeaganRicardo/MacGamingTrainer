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
    var asking = false
    /// The last report that did not come from `session.connect` was the first to say `waiting`.
    var connects = false
    var search: Task<Void, Never>?

    struct Disconnected {
        /// Nil until macOS names the process.
        var process: Int32?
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
            if signal.endsReadings { retireReadings() }
            following.signalled = true
            askAfterSignal()
        }
        // A new subscription cannot use what an earlier one announced.
        lifecycle.onAvailability = { [weak self] available in
            if available != true { self?.following.signalled = false }
        }
        lifecycle.targetLifetimeChanged(running: target.isRunning, pid: target.processIdentifier)
    }

    func stopFollowing() {
        lifecycle?.stop()
        following.search?.cancel()
        following.signalled = false
        following.connects = false
    }

    /// Whether the player disconnected from the game that runs now.
    var isHeld: Bool {
        guard let disconnected = following.disconnected else { return false }
        return disconnected.process == services.targetObservation.processIdentifier
    }

    /// One question answers all signals so far, once no request is under way.
    func askAfterSignal() {
        guard following.signalled, !following.asking else { return }
        following.asking = true
        // The session turns idle before it applies the reply.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            following.asking = false
            guard following.signalled, !status.busy else { return }
            following.signalled = false
            // A signal can also have cancelled the question for the first report.
            if waiting || connected || state == nil || workbench.session.observedReadiness { refresh() }
        }
    }

    /// The Worker reported for the first time that it is not done connecting.
    func connectIfNewlyWaiting() {
        guard following.connects else { return }
        following.connects = false
        connectAgain()
    }

    /// False if the player disconnected, the game is not there yet or the command is not admitted.
    @discardableResult
    func connectAgain() -> Bool {
        guard waiting, !isHeld, !following.ending, services.targetObservation.isRunning,
              let connect = workbench.session.connect, sessionIssue(.connect) == nil,
              !workbench.session.observedReadiness || connectionMode == .attachable else { return false }
        send(connect, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
        return true
    }

    /// macOS announces only applications, and a Worker may start a bare process.
    func searchForLaunchedGame() {
        following.search?.cancel()
        guard !following.ending else { return }
        following.search = Task { [weak self] in
            while !Task.isCancelled, let services = self?.services, services.launch.isPending {
                services.refreshTargetPresence()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        let previous = following.target
        let readinessChanged = workbench.session.observedReadiness && previous != observation
        following.target = observation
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
            retireResourceCatalogAuthority()
            retireMaintenance()
        }
        lifecycle?.targetLifetimeChanged(running: observation.isRunning, pid: observation.processIdentifier)
        if connected {
            retire()
            // The Host asks again by itself, except while an unknown outcome locks the game.
            // The settings can still be read then.
            guard status.requiresTargetRestart || readinessChanged else { return }
        } else if waiting {
            if previous?.isRunning == true {
                if observation.isRunning, previous?.processIdentifier == observation.processIdentifier, !readinessChanged { return }
                // The report is about a process that ended. One that macOS only names now goes on.
                if !observation.isRunning || previous?.processIdentifier != nil { retire() }
            }
        } else {
            // Settings a Worker reports without the game outlive the process. But the locked process
            // can also end while the page has no connection or no report.
            guard readinessChanged || status.requiresTargetRestart && !observation.isRunning else { return }
        }
        // The session has to know about the change first.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.following.target == observation else { return }
            self.refresh()
        }
    }

    func hostDidBecomeActive() {
        if connected || waiting || workbench.session.observedReadiness && services.targetObservation.isRunning { refreshFromHost() }
    }

    /// Requests already sent still settle, and the Host sends `session.quit` itself.
    func beginTerminationFromHost() {
        following.ending = true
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
