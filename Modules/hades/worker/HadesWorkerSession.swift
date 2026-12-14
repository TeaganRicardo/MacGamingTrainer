import Foundation

/// A single verified endpoint for the target selected by HadesPresence.
/// Construction must not bootstrap. A false Ping means absent, never tainted,
/// incompatible or timed out. Close releases local resources only.
protocol HadesDirectMailbox: AnyObject {
    var socketPath: String { get }
    func ping(_ path: String, owner: ProcessLifetime, deadline: ContinuousClock.Instant) throws -> Bool
    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any]
    func configure(_ id: String, features: HadesPreferences.Fields,
                   deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt
    func status(_ id: String, deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt
    func currentSpeed(journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double?
    func close() throws
}

final class HadesWorkerSession {
    enum ClockSample {
        case unobserved, observed(Double), verificationFailed
    }

    private let owner: BackendTarget
    private let mailbox: any HadesDirectMailbox
    private let journal: RuntimeRecoveryJournal
    private let connection: HadesColdConnect
    var observation: HadesColdConnect.Observation? { connection.observed }

    init(_ owner: BackendTarget, mailbox: any HadesDirectMailbox, journal: RuntimeRecoveryJournal) {
        self.owner = owner
        self.mailbox = mailbox
        self.journal = journal
        connection = HadesColdConnect(journal: journal)
    }

    func matches(_ process: HadesPresence.Observation) -> Bool {
        guard let target = process.verifiedTarget else { return false }
        return target.lifetime.same(owner.lifetime) && target.executable.url == owner.executable.url
    }

    private func current() -> ProcessLifetime? {
        let pid = owner.lifetime.pid
        guard let lifetime = ProcessLifetime.identify(pid), lifetime.same(owner.lifetime),
              let path = TrainerTargetExecutable.path(for: pid),
              TrainerTargetExecutable(path).url == owner.executable.url else { return nil }
        return lifetime
    }

    func start(preferences: HadesPreferences.Fields, deadline: ContinuousClock.Instant) throws -> ClockSample {
        let box = mailbox
        try connection.connect(owner, socketPath: box.socketPath, deadline: deadline,
            current: current, bootstrap: box.bootstrap, verifiedPing: { path, lifetime in
                try box.ping(path, owner: lifetime, deadline: deadline)
            }, configure: { id in
                try box.configure(id, features: HadesPreferences.residentFeatures(preferences), deadline: deadline)
            }, resume: { id in try box.status(id, deadline: deadline) })
        return try readClock(deadline: deadline)
    }

    func refresh(deadline: ContinuousClock.Instant) throws -> ClockSample {
        try connection.status(deadline: deadline, current: current) { id in
            try mailbox.status(id, deadline: deadline)
        }
        return try readClock(deadline: deadline)
    }

    // Both paths above have accepted and acknowledged a fresh observation.
    // No clock sampling on passive reads, error projection or failed ACK.
    private func readClock(deadline: ContinuousClock.Instant) throws -> ClockSample {
        guard connection.ready else { return .unobserved }
        guard connection.isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        try connection.requireClear()
        do {
            let value = try mailbox.currentSpeed(journal: journal, deadline: deadline)
            return value.map(ClockSample.observed) ?? .unobserved
        } catch let failure as WorkerFailure where failure.code == "time_warp_verify_failed" {
            // The status and lease remain valid. Do not promote the rejected
            // scalar or the desired setting to an effective speed.
            return .verificationFailed
        }
    }

    func reply(_ process: HadesPresence.Observation, desiredSpeed: Double, clock: ClockSample = .unobserved,
               deadline: ContinuousClock.Instant) throws -> WorkerReply {
        guard matches(process), connection.isCurrent(deadline: deadline, current: current),
              let observed = connection.observed, !observed.ready || connection.ready else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        // A new receipt may have arrived since the observation was accepted.
        // Never overwrite it with a cached connected projection.
        try connection.requireClear()
        let reply = observed.sceneReply()
        var state = reply.payload
        var features = state["features"] as? HadesPreferences.Fields ?? [:]
        var speed = HadesPreferences.unobservedSpeed(desiredSpeed)
        switch clock {
        case .unobserved: break
        case .observed(let value):
            speed["actual"] = value
            speed["active"] = abs(value - 1) > 1e-6
        case .verificationFailed:
            speed["errorPresentation"] = "host.timeWarp.error.verifyFailed"
            speed["errorArguments"] = [String(format: "%g", desiredSpeed), "-"]
        }
        features["gameSpeed"] = speed
        state["features"] = features
        state["heroReady"] = connection.ready
        state["version"] = process.version
        state["releaseMetadataWarnings"] = process.warnings ?? []
        state["recovery"] = NSNull()
        return WorkerReply(state, target: reply.target)
    }

    func close() throws {
        connection.detach()
        do { try mailbox.close() }
        catch { throw WorkerFailure("detach_failed", "hades.error.detachFailed", diagnostic: String(describing: error)) }
    }
}
