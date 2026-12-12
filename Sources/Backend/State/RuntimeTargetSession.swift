import Foundation

/// A serial adapter owns one session per module. Bindings also distinguish two
/// connections to the same game lifetime; a delayed callback owns only its own.
final class RuntimeTargetSession<Settings, Observation> {
    struct Binding: Equatable {
        let lifetime: ProcessLifetime
        fileprivate let generation = UUID()
    }

    private let journal: RuntimeRecoveryJournal
    private(set) var binding: Binding?
    private(set) var desired: Settings
    private(set) var pending = false
    private(set) var observed: Observation?
    private var verifiedReady = false
    private var inFlight: RecoveryRequest?
    private var revision = UUID()
    var ready: Bool { verifiedReady && inFlight == nil }

    init(journal: RuntimeRecoveryJournal, desired: Settings) {
        self.journal = journal
        self.desired = desired
    }

    func stage(_ settings: Settings) {
        revision = UUID()
        desired = settings
        pending = true
    }

    func detach() {
        binding = nil
        observed = nil
        inFlight = nil
        verifiedReady = false
    }

    /// Never drop an unresolved mutation just because the worker restarted.
    /// Keep observation available even when mutation admission is blocked.
    func bind(_ target: BackendTarget) throws -> Binding {
        detach()
        let owner = Binding(lifetime: target.lifetime)
        do { try journal.prepare(owner.lifetime, allowConfirmed: true) }
        catch RecoveryFailure.unknown {
            // A status read is still safe. observe() will not grant readiness.
        }
        binding = owner
        pending = true
        return owner
    }

    /// Only modules that can reconcile a confirmed receipt at runtime-ready
    /// should opt in. A successful read alone cannot retire that receipt.
    func observe(
        _ observation: Observation, for owner: Binding, verifiedReady: Bool, retireConfirmed: Bool = false
    ) throws {
        guard binding == owner else { throw RecoveryFailure.lifetime }
        observed = observation
        self.verifiedReady = verifiedReady
        guard verifiedReady, inFlight == nil else { return }
        self.verifiedReady = false
        do {
            if retireConfirmed { try journal.retireConfirmed(owner.lifetime) }
            else { try journal.requireClear(owner.lifetime) }
        } catch RecoveryFailure.unknown, RecoveryFailure.confirmed { return }
        self.verifiedReady = true
    }

    /// Persist the unknown record before dispatch and keep it on timeout or
    /// worker exit. Only an authoritative result can complete this request.
    func begin(_ owner: Binding, method: String, requestID: String? = nil) throws -> RecoveryRequest {
        guard binding == owner else { throw RecoveryFailure.lifetime }
        guard ready else {
            try journal.requireClear(owner.lifetime)
            throw RecoveryFailure.lifetime
        }
        let request = try journal.begin(owner.lifetime, method: method, requestID: requestID)
        inFlight = request
        return request
    }

    func complete(_ request: RecoveryRequest, for owner: Binding) throws {
        guard binding == owner, inFlight?.dispatchID == request.dispatchID,
              try journal.finish(request) else { throw RecoveryFailure.lifetime }
        inFlight = nil
    }

    /// A one-shot command is never stored in desired or sent by this method.
    /// A successful write does not fabricate a new observation.
    func restoreIfReady(
        _ owner: Binding, method: String, apply: (Settings, RecoveryRequest) throws -> Void
    ) throws {
        guard binding == owner else { throw RecoveryFailure.lifetime }
        guard ready, pending else { return }
        let request = try begin(owner, method: method)
        let applying = revision
        try apply(desired, request)
        try complete(request, for: owner)
        if revision == applying { pending = false }
    }
}
