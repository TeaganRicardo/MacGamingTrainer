import Foundation

/// What the model knows about the game beside the Worker's reports.
struct TrainerPackFollowing {
    /// What the Host last said about the game's process.
    var target: TrainerTargetObservation?
    /// The process the player disconnected from. Only the player connects to it again.
    var disconnected: Int32?
    /// The Worker said that the game moved on, and nothing has asked for a report since.
    var signalled = false
    var asking = false
    /// The last report that did not come from `session.connect` was the first to say `waiting`.
    var connects = false
    var search: Task<Void, Never>?
}

/// When to ask the Worker again without the player. Nothing here runs on a clock
/// except the search for a game that is being launched, which ends with the launch.
extension TrainerPackModel {
    var waiting: Bool { state?.waiting == true }

    func followGame() {
        guard let lifecycle else { return }
        let target = services.targetObservation
        following.target = target
        lifecycle.onEvent = { [weak self] _ in
            self?.following.signalled = true
            self?.askAfterSignal()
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
            if waiting || connected { refresh() }
        }
    }

    /// The Worker reported for the first time that it is not done connecting.
    func connectIfNewlyWaiting() {
        guard following.connects else { return }
        following.connects = false
        connectAgain()
    }

    /// False if the game is not there yet or the command is not admitted.
    @discardableResult
    func connectAgain() -> Bool {
        guard waiting, services.targetObservation.isRunning, let connect = workbench.session.connect, issue(connect) == nil else {
            return false
        }
        send(connect, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
        return true
    }

    /// macOS announces only applications, and a Worker may start a bare process.
    func searchForLaunchedGame() {
        following.search?.cancel()
        following.search = Task { [weak self] in
            while !Task.isCancelled, let services = self?.services, services.launch.isPending {
                services.refreshTargetPresence()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        let previous = following.target
        following.target = observation
        lifecycle?.targetLifetimeChanged(running: observation.isRunning, pid: observation.processIdentifier)
        if connected {
            retire()
            // The Host asks again by itself, except while an unknown outcome locks the game.
            // The settings can still be read then.
            guard status.requiresTargetRestart else { return }
        } else if waiting {
            if previous?.isRunning == true, observation.isRunning,
               previous?.processIdentifier == observation.processIdentifier { return }
        } else {
            // Settings a Worker reports without the game outlive the process. But the locked process
            // can also end while the page has no connection or no report.
            guard status.requiresTargetRestart, !observation.isRunning else { return }
        }
        // The session has to know about the change first.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func hostDidBecomeActive() {
        if connected || waiting { refreshFromHost() }
    }

    func beginTerminationFromHost() { stopFollowing() }
}
