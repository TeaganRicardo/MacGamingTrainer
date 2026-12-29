import CoreFoundation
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
    private var inFlight: UUID?
    private var revision = UUID()

    // Admission reads the last verified observation without re-reading the journal.
    var ready: Bool {
        RuntimeLifecycle.project(bound: binding != nil, verifiedReady: verifiedReady,
                                 busy: inFlight != nil).phase == .ready
    }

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
        if retireConfirmed {
            do { try journal.retireConfirmed(owner.lifetime) }
            catch RecoveryFailure.unknown, RecoveryFailure.confirmed { return }
            self.verifiedReady = true
        } else {
            // Do not publish readiness until the journal read has succeeded.
            self.verifiedReady = try journal.lifecycle(bound: owner.lifetime, verifiedReady: true,
                                                       inFlight: nil).phase == .ready
        }
    }

    /// Persist the unknown record before dispatch and keep it on timeout or
    /// worker exit. Only an authoritative result can complete this request.
    func begin(_ owner: Binding, method: String, requestID: String? = nil,
               receiptKey: OwnedMailboxReceiptKey? = nil) throws -> RecoveryRequest {
        try requireAdmission(owner)
        let request = try journal.begin(owner.lifetime, method: method, requestID: requestID, receiptKey: receiptKey)
        inFlight = request.dispatchID
        return request
    }

    private func requireAdmission(_ owner: Binding) throws {
        guard binding == owner else { throw RecoveryFailure.lifetime }
        guard ready else {
            try journal.requireClear(owner.lifetime)
            throw RecoveryFailure.lifetime
        }
    }

    func beginOnline(_ owner: Binding, method: String, requestID: String? = nil,
                     receiptKey: OwnedMailboxReceiptKey? = nil) throws -> OnlineMailboxTransaction {
        try requireAdmission(owner)
        let transaction = try journal.beginOnline(owner.lifetime, method: method, requestID: requestID, receiptKey: receiptKey)
        inFlight = transaction.dispatchID
        return transaction
    }

    /// A delayed response cannot release the journal/ticket of another bound session.
    private func requireOnline(_ transaction: OnlineMailboxTransaction, for owner: Binding) throws {
        guard binding == owner, inFlight == transaction.dispatchID else { throw RecoveryFailure.lifetime }
    }

    func withdrawOnline(_ transaction: OnlineMailboxTransaction, for owner: Binding) throws {
        try requireOnline(transaction, for: owner)
        try transaction.withdrawNotStarted()
        inFlight = nil
    }

    enum OnlineReceipt {
        case confirmed([String: Any]), unconfirmed([String: Any]?), refused(Int32)
    }

    /// The adapter proves the business result and supplies the original ticket's
    /// release; only this session can retire its own in-flight generation.
    func settleOnline(_ transaction: OnlineMailboxTransaction, for owner: Binding,
                      receipt: OnlineReceipt, acknowledge: () throws -> Void) throws {
        try requireOnline(transaction, for: owner)
        func release() throws { try requireOnline(transaction, for: owner); try acknowledge() }
        switch receipt {
        case .confirmed(let proof):
            try transaction.recordConfirmation(proof)
            try transaction.acknowledgeConfirmed(release)
            try requireOnline(transaction, for: owner)
            try transaction.retireConfirmedAfterAck()
        case .refused(let status):
            try transaction.recordRefusal(status: status)
            try transaction.acknowledgeRefused(release)
            try requireOnline(transaction, for: owner)
            try transaction.retireRefusedAfterAck()
        case .unconfirmed(let evidence):
            try transaction.recordUnconfirmed(evidence)
            try transaction.acknowledgeUnconfirmed(release)
            try requireOnline(transaction, for: owner)
            verifiedReady = false
            observed = nil
        }
        inFlight = nil
    }

    func complete(_ request: RecoveryRequest, for owner: Binding,
                  outcome: RecoveryOutcome? = nil, receipt: [String: Any]? = nil) throws {
        guard binding == owner, inFlight == request.dispatchID,
              try journal.finish(request, outcome: outcome, receipt: receipt) else { throw RecoveryFailure.lifetime }
        inFlight = nil
        if outcome == .unconfirmed { verifiedReady = false; observed = nil }
    }

    /// A one-shot command is never stored in desired or sent by this method.
    /// A successful write does not fabricate a new observation.
    func restoreIfReady(
        _ owner: Binding, method: String, apply: (Settings, RecoveryRequest) throws -> Void
    ) throws {
        try restoreIfReady(owner) { settings in
            let request = try begin(owner, method: method)
            try apply(settings, request)
            try complete(request, for: owner)
        }
    }

    /// Keep a newly staged configuration pending when it changes during restoration.
    func restoreIfReady(_ owner: Binding, apply: (Settings) throws -> Void) throws {
        guard binding == owner else { throw RecoveryFailure.lifetime }
        guard ready, pending else { return }
        let applying = revision
        try apply(desired)
        guard binding == owner else { throw RecoveryFailure.lifetime }
        if revision == applying { pending = false }
    }
}

/// Project one positively verified metric acquisition, without storing a
/// requested value or sending a command. A module supplies its real install/
/// native domain, exact process lifetime, lease and owner; missing evidence
/// is never inferred here. Owners that share a native domain share this scope.
struct MetricPreEntryAuthority<Lease: Equatable, Owner: Equatable> {
    private var token: UUID?
    private var acquisition: String?
    private var lifetime: ProcessLifetime?
    private var lease: Lease?
    private var context: String?
    private(set) var currentOwner: Owner?
    // Losing a pinned process or owner cannot start another awaiting grant in
    // that process. A positively verified stopped installation is a new scope.
    private var needsOwner = false

    mutating func retire() {
        needsOwner = needsOwner || lifetime != nil || currentOwner != nil
        token = nil
        acquisition = nil
        lifetime = nil
        lease = nil
        context = nil
        currentOwner = nil
    }

    mutating func observe(acquisition: String?, lifetime: ProcessLifetime?, lease: Lease?,
                          owner: Owner?, context: String? = nil) -> MetricPreEntry? {
        guard let acquisition, !acquisition.isEmpty,
              lifetime == nil || lifetime?.nativeReceiptStartToken != nil,
              lease == nil || lifetime != nil,
              owner == nil || (lease != nil && lifetime != nil) else {
            retire()
            return nil
        }
        if self.acquisition != nil && (self.acquisition != acquisition
            || self.lifetime.map { lifetime?.same($0) != true } == true
            || self.lease.map { $0 != lease } == true
            || self.context.map { $0 != context } == true
            || currentOwner.map { $0 != owner } == true) {
            retire()
        }
        if needsOwner, owner == nil {
            guard lifetime == nil, lease == nil, context == nil else { return nil }
            needsOwner = false
        }
        if token == nil { token = UUID() }
        self.acquisition = acquisition
        self.lifetime = lifetime
        self.lease = lease
        self.context = context
        currentOwner = owner
        return token.map { .init(token: $0, phase: owner == nil ? .awaitingOwner : .eligibleOwner) }
    }
}

/// A released debugger is permission to verify the mailbox, never runtime readiness.
enum MailboxBootstrapResult: Equatable {
    case notSent, refused(String), unknown, released
}

/// The module owns the verified build, endpoint and definite refusal codes.
/// This is local dispatch context, not a new Host or sidecar wire format.
struct MailboxBootstrapRequest {
    let id: String
    let lifetime: ProcessLifetime
    let socketPath: String
    let deadline: ContinuousClock.Instant

    fileprivate func classify(_ reply: [String: Any], refusals: Set<String>) -> MailboxBootstrapResult {
        func flag(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }

        // A missing field is not explicit release. A numeric 0 or 1 is not a JSON boolean.
        guard reply["id"] as? String == id, let state = reply["state"] as? [String: Any],
              state["pid"] is NSNull, state["pendingResumePid"] is NSNull,
              flag(state["tainted"]) == false, flag(state["cleanupPending"]) == false else { return .unknown }
        if reply["error"] == nil, flag(reply["result"]) == true { return .released }
        guard reply["result"] == nil, let error = reply["error"] as? [String: Any],
              let code = error["code"] as? String, !code.isEmpty, code != "outcome_unknown",
              refusals.contains(code) else { return .unknown }
        return .refused(code)
    }
}

extension RuntimeTargetSession {
    /// Diagnostic v1 handoff. The adapter bounds its single exchange by the same
    /// deadline and revalidates the selected target. No launch, fallback or retry.
    func bootstrapMailbox(
        _ owner: Binding, method: String, socketPath: String, deadline: ContinuousClock.Instant,
        definiteRefusals: Set<String> = [], allowConfirmed: Bool = false, current: () -> ProcessLifetime?,
        dispatch: (MailboxBootstrapRequest) throws -> [String: Any]
    ) throws -> MailboxBootstrapResult {
        func isCurrent() -> Bool {
            ContinuousClock.now < deadline && current()?.same(owner.lifetime) == true &&
                binding == owner && ContinuousClock.now < deadline
        }
        guard binding == owner, owner.lifetime.pid > 0, !socketPath.isEmpty, !method.isEmpty,
              isCurrent(), !ready, inFlight == nil else { return .notSent }

        // A single marker cannot share ownership. A receipt list can preserve
        // confirmed actions while recording this independent dispatch.
        if journal.codec.exclusive { try journal.requireClear(owner.lifetime) }
        let pending = try journal.begin(owner.lifetime, method: method, allowConfirmed: allowConfirmed)
        inFlight = pending.dispatchID
        guard isCurrent() else {
            // The binding may have changed during this last preflight. Nothing
            // was sent: withdraw only our reservation, never the new binding's.
            try journal.finish(pending)
            if inFlight == pending.dispatchID {
                verifiedReady = false
                inFlight = nil
            }
            return .notSent
        }
        let request = MailboxBootstrapRequest(id: pending.dispatchID.uuidString, lifetime: owner.lifetime,
                                              socketPath: socketPath, deadline: deadline)
        let reply: [String: Any]
        do { reply = try dispatch(request) }
        catch let failure as MailboxBootstrapPipes.NotSent where failure.id == request.id {
            guard binding == owner, inFlight == pending.dispatchID else { return .unknown }
            verifiedReady = false
            try complete(pending, for: owner)
            return .notSent
        } catch { return .unknown }
        guard isCurrent(), inFlight == pending.dispatchID else { return .unknown }
        let result = request.classify(reply, refusals: definiteRefusals)
        guard result != .unknown else { return .unknown }
        // An observation made during the exchange cannot authorize a new slot.
        verifiedReady = false
        try complete(pending, for: owner)
        return result
    }
}
