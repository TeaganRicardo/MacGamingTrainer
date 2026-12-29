import Darwin
import Foundation
import MGTMailboxClient

/// The source owns one attachment. Its replies are the same bytes that the resident returns,
/// not new commands or opaque payloads tunneled through the Host.
protocol Hades2ResidentSource: AnyObject {
    var lifetime: ProcessLifetime { get }
    var tainted: Bool { get set }
    var resultLimit: Int { get }
    var pageTimeout: Duration { get }
    var supportsTimeWarp: Bool { get }

    func requireUsable() throws
    func status(acknowledgedRevision: Int?) throws -> Data
    func catalog(generation: String) throws -> Data
    func page(offset: Int, catalogGeneration: String?) throws -> Data
    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data
    func mutate(command: String, params: [String: Any], generation: String, requestID: String?,
                acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data
    func reconcile(calls: [(command: String, params: [String: Any])], generation: String,
                   acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data
    func currentSpeed() throws -> Double
    func setSpeed(_ speed: Double, requestID: String?) throws -> Double
    func acknowledgePage() throws
    func acknowledge(_ receipt: [String: Any]?) throws
    var hasPendingReceipt: Bool { get }
    func recordUnknown(_ receipt: [String: Any]?) throws
    func acknowledgeUnconfirmed(_ release: () throws -> Void) throws
    func invalidateGeneration()
    func close(allowSpeedReset: Bool) throws
}

extension Hades2ResidentSource {
    var supportsTimeWarp: Bool { false }
    var hasPendingReceipt: Bool { false }
    func recordUnknown(_ receipt: [String: Any]?) throws {}
    func acknowledgeUnconfirmed(_ release: () throws -> Void) throws { try release() }
    func invalidateGeneration() {}
    func currentSpeed() throws -> Double {
        throw WorkerFailure("time_warp_helper_missing", "host.timeWarp.error.helperMissing",
                            arguments: ["libMGTTimeWarp.dylib"])
    }
    func setSpeed(_ speed: Double, requestID: String? = nil) throws -> Double {
        throw WorkerFailure("time_warp_helper_missing", "host.timeWarp.error.helperMissing",
                            arguments: ["libMGTTimeWarp.dylib"])
    }
    func mutate(command: String, params: [String: Any], generation: String, requestID: String?,
                acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data {
        throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
    }
    func reconcile(calls: [(command: String, params: [String: Any])], generation: String,
                   acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data {
        throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
    }
}

/// An authenticated terminal mailbox error has no in-flight execution.
struct Hades2CompletedFailure: Error {
    let sequence: UInt64
    let acknowledge: () throws -> Void
}

/// A value change belongs to the generation from which it was chosen.
struct Hades2ResourceChange {
    let resource: String
    let amount: Int
    let requestID: String
    let generation: String

    func receipt(from state: [String: Any]) throws -> [String: Any] {
        guard let action = state["lastAction"] as? [String: Any],
              (state["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
              (action["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
              action["command"] as? String == "set_resource",
              let outcome = state["actionOutcome"] as? String, action["outcome"] as? String == outcome,
              ["completed", "failed"].contains(outcome),
              (state["applied"] as? NSNumber) === (outcome == "completed" ? kCFBooleanTrue : kCFBooleanFalse)
        else { throw Hades2ResidentObservation.Failure("Unverified set_resource receipt") }
        return ["lastAction": action, "requestId": requestID, "actionOutcome": outcome, "applied": outcome == "completed"]
    }
}

/// Associates the shared online transaction with the exact resident reply
/// being decoded. Native receipt proof, failures and the slot's ACK stay here;
/// journal ownership and phase transitions belong to the shared Backend.
final class Hades2ResourceRecovery {
    private let journal: RuntimeRecoveryJournal
    private let lifetime: ProcessLifetime
    private var mutation: OnlineMailboxTransaction?
    private var handoff: OnlineMailboxTransaction.Handoff?

    init(journal: RuntimeRecoveryJournal, lifetime: ProcessLifetime) {
        self.journal = journal
        self.lifetime = lifetime
    }

    private static func earlierFailure(_ earlier: EarlierMailboxOutcome?) -> WorkerFailure {
        let failure = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            .aboutEarlierAction(requestID: earlier?.requestID)
        return earlier?.completedUnconfirmed == true ? failure.asCompletedUnconfirmed : failure
    }

    func requireUsable(tainted: Bool) throws {
        guard tainted else { return }
        if let earlier = journal.earlierMailboxOutcome(for: lifetime) {
            throw Self.earlierFailure(earlier)
        }
        throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    }

    static func begin(_ journal: RuntimeRecoveryJournal, lifetime: ProcessLifetime, method: String,
                      requestID: String? = nil, receiptKey: OwnedMailboxReceiptKey? = nil,
                      allowConfirmed: Bool = false, permitsTicketlessReply: Bool = false) throws -> OnlineMailboxTransaction {
        do {
            return try journal.beginOnline(lifetime, method: method, requestID: requestID,
                                           receiptKey: receiptKey, allowConfirmed: allowConfirmed,
                                           permitsTicketlessReply: permitsTicketlessReply)
        } catch RecoveryFailure.unknown {
            throw earlierFailure(journal.earlierMailboxOutcome(for: lifetime, requestID: requestID))
        } catch RecoveryFailure.confirmed {
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        }
    }

    /// A captured command also records a durable preference after its receipt,
    /// so it stays unkeyed.
    static func recoverableKey(_ next: MailboxRetainedKey, command: String, requestID: String?,
                               lifetime: ProcessLifetime) -> OwnedMailboxReceiptKey? {
        guard !Hades2Profiles.capturedCommands.contains(command) else { return nil }
        return OwnedMailboxReceiptKey(next, requestID: requestID, lifetime: lifetime)
    }

    /// Keep the reservation across transport and the caller's business decoder.
    func send(method: String, requestID: String?, receiptKey: OwnedMailboxReceiptKey? = nil,
              tainted: () -> Bool, execute: () throws -> Data) throws -> Data {
        let transaction: OnlineMailboxTransaction
        if let handoff {
            self.handoff = nil
            transaction = try handoff.resume(method: method, requestID: requestID, key: receiptKey)
        } else {
            transaction = try Self.begin(journal, lifetime: lifetime, method: method,
                                         requestID: requestID, receiptKey: receiptKey)
        }
        do {
            let data = try execute()
            mutation = transaction
            return data
        } catch let failure as Hades2CompletedFailure {
            try transaction.recordUnconfirmed(["ackSequence": failure.sequence])
            try transaction.acknowledgeUnconfirmed(failure.acknowledge)
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        } catch {
            // The source has already classified refusal/cancellation. Never
            // convert a poisoned, ambiguous publication into a refusal.
            if !tainted() { try transaction.withdrawNotStarted() }
            throw error
        }
    }

    func send(_ change: Hades2ResourceChange, tainted: () -> Bool, execute: () throws -> Data) throws -> Data {
        try send(method: "set_resource", requestID: change.requestID, tainted: tainted, execute: execute)
    }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        try mutation?.recordUnconfirmed(receipt)
    }

    func acknowledge(_ receipt: [String: Any]?, release: () throws -> Void) throws {
        guard let mutation else { return try release() }
        if let continuing = receipt?["continueHandoff"] as? Bool,
           receipt?["actionOutcome"] as? String == "not_executed" {
            let next = try mutation.acknowledgeHandoff(release)
            if continuing { handoff = next }
        } else if let receipt {
            try mutation.recordConfirmation(receipt)
            try mutation.acknowledgeConfirmed(release)
            try mutation.retireConfirmedAfterAck()
        } else {
            try mutation.acknowledgeUnconfirmed(release)
        }
        self.mutation = nil
    }
}

/// A verified, already-bound resident. Discovery and installation are not reader responsibilities.
/// Core owns the lease and sequence; this layer holds exactly the ticket awaiting decoded acceptance.
final class Hades2Mailbox: Hades2ConnectingSource {
    private static let bootstrapWaitingMarkers = [
        "Unsupported game runtime: missing table SessionState",
        "Unsupported game runtime: missing table GameState",
        "Unsupported game runtime: missing UpdateTimers",
    ]

    /// When the Host stops waiting for the request being served, less the
    /// time its reply needs. The worker serves one request at a time.
    static var requestDeadline: ContinuousClock.Instant?

    private let endpoint: MailboxEndpoint
    let lifetime: ProcessLifetime
    private let journal: RuntimeRecoveryJournal
    private var mailbox: CommandMailbox?
    private var stickyTainted = false
    private let timeout: TimeInterval
    private let speedHelper: UUID?
    private let resident: Hades2ResidentProgram?
    private var connectDeadline: ContinuousClock.Instant?
    private var generationBootstrapped = false
    private var needsSpeedReset = false
    private var ticket: MailboxTicket?
    private let resourceRecovery: Hades2ResourceRecovery
    var tainted: Bool {
        get { stickyTainted || mailbox?.tainted == true }
        set {
            if newValue {
                stickyTainted = true
                mailbox?.poison()
            }
        }
    }
    let resultLimit = Int(MGTClientResultCapacity)
    var pageTimeout: Duration { .seconds(timeout) }

    init(endpoint: MailboxEndpoint, lifetime: ProcessLifetime, journal: RuntimeRecoveryJournal,
         timeout: TimeInterval = 2, speedHelper: UUID? = nil,
         resident: Hades2ResidentProgram? = nil, connectDeadline: ContinuousClock.Instant? = nil) throws {
        guard endpoint.pid == lifetime.pid, endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
        self.endpoint = endpoint
        self.lifetime = lifetime
        self.journal = journal
        resourceRecovery = Hades2ResourceRecovery(journal: journal, lifetime: lifetime)
        self.timeout = timeout
        self.speedHelper = speedHelper
        self.resident = resident
        self.connectDeadline = connectDeadline
        mailbox = try CommandMailbox(endpoint)
    }

    private func ensureMailbox() throws -> CommandMailbox {
        if let mailbox { return mailbox }
        guard !stickyTainted else { throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired") }
        guard endpoint.isCurrent() else { throw WorkerFailure("disconnected", "hades2.error.notAttached") }
        do {
            let fresh = try CommandMailbox(endpoint)
            mailbox = fresh
            return fresh
        } catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
            throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: detail)
        } catch MailboxFailure.rejected(_, let detail) {
            throw WorkerFailure("mailbox_unavailable", "hades2.error.commandConnectionUnavailable", diagnostic: detail)
        } catch MailboxFailure.restartRequired {
            stickyTainted = true
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        } catch MailboxFailure.unknown(let detail) {
            stickyTainted = true
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable", diagnostic: detail)
        } catch MailboxFailure.notSent, MailboxFailure.wrongPeer, MailboxFailure.incompatible {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }
    }

    func didConnect() {
        connectDeadline = nil
    }

    func invalidateGeneration() {
        generationBootstrapped = false
    }

    private static func seconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let remaining = ContinuousClock.now.duration(to: deadline)
        return Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
    }

    /// Every step of a command, not only the first, must leave the reply
    /// time to reach the Host before its deadline.
    private func effectiveTimeout(override: TimeInterval? = nil) throws -> TimeInterval {
        var budget = override ?? timeout
        if let connectDeadline {
            let seconds = Self.seconds(until: connectDeadline)
            guard seconds > 0.01 else {
                throw WorkerFailure("disconnected", "hades2.error.notAttached", diagnostic: "Connect deadline expired")
            }
            budget = min(budget, seconds)
        }
        if let requestDeadline = Self.requestDeadline {
            let seconds = Self.seconds(until: requestDeadline)
            guard seconds > 0.01 else {
                throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: "Host deadline reached")
            }
            budget = min(budget, seconds)
        }
        return budget
    }

    /// Once the game has claimed a command, its own receipt is the only way to
    /// learn its outcome. Wait for it while the Host still waits for this reply.
    private func claimedTimeout() -> TimeInterval? {
        guard var deadline = Self.requestDeadline else { return nil }
        if let connectDeadline { deadline = min(deadline, connectDeadline) }
        let seconds = Self.seconds(until: deadline)
        return seconds > 0 ? seconds : nil
    }

    // An opaque string in a Lua 5.2 literal must preserve the exact UTF-8 bytes, including controls.
    private func literal(_ value: String) -> String {
        Hades2LuaCodec.literal(value)
    }

    private func execute(_ source: String, timeout overrideTimeout: TimeInterval? = nil,
                         on lease: CommandMailbox? = nil) throws -> Data {
        let budget = try effectiveTimeout(override: overrideTimeout)
        let activeMailbox = try lease ?? ensureMailbox()
        var slotClosed = false
        let reply: MailboxCommandReply
        do {
            reply = try activeMailbox.execute(source, timeout: budget, claimedTimeout: claimedTimeout()) { status, detail in
                if detail.contains("MGT_OUTCOME_UNKNOWN:") {
                    // The resident has a specific pre-dispatch refusal for
                    // an earlier action. A nested mutation error must not be
                    // mistaken for that refusal.
                    let prior = "MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry"
                    let pieces = detail.components(separatedBy: prior)
                    if pieces.count == 2 && pieces[1].isEmpty &&
                       !pieces[0].contains("MGT_OUTCOME_UNKNOWN:") {
                        return .refusal(WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
                            .aboutEarlierAction.asCompletedUnconfirmed)
                    }
                    return .unknown(detail)
                }
                if detail.contains("MGT_RESIDENT_RESTART_REQUIRED:") {
                    // Only the explicit history preflight proves that this
                    // request did not start. Failed native cleanup may have
                    // altered resident owners and is not a clean refusal.
                    if detail.contains("MGT_RESIDENT_RESTART_REQUIRED: previous resident action history may have discarded pending callbacks") {
                        return .refusal(WorkerFailure("restart_required", "hades2.error.residentCleanupFailed", diagnostic: detail))
                    }
                    return .unknown(detail)
                }
                if Int(status) == MGT_LUA_GENERATION_CHANGED || detail == "Hades II generation changed"
                    || (detail.contains("__MacGamingTrainerV1") && detail.contains("nil value"))
                {
                    if Int(status) == MGT_LUA_GENERATION_CHANGED { slotClosed = true }
                    return .refusal(WorkerFailure("resident_generation_missing",
                                                  "Lua runtime generation changed before command execution",
                                                  diagnostic: detail))
                }
                if Int(status) == MGT_LUA_STACK_UNAVAILABLE {
                    return .refusal(WorkerFailure("lua_error", detail.isEmpty ? "hades2.error.luaFailed" : detail,
                                                  diagnostic: detail.isEmpty ? nil : detail))
                }
                return .refusal(WorkerFailure("lua_error", detail.isEmpty ? "hades2.error.luaFailed" : detail,
                                              diagnostic: detail.isEmpty ? nil : detail))
            }
        } catch let failure as MailboxUnconfirmed {
            // Unlike a typed action receipt, raw Lua error text cannot bind
            // earlier/current asynchronous actions and their owners. Do not
            // release an unsafe shared route solely because pcall ended.
            if failure.detail.contains("MGT_OUTCOME_UNKNOWN:") ||
                failure.detail.contains("MGT_RESIDENT_RESTART_REQUIRED:") {
                activeMailbox.poison()
                stickyTainted = true
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: failure.detail)
            }
            throw Hades2CompletedFailure(sequence: failure.sequence, acknowledge: {
                guard self.endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
                try activeMailbox.acknowledge(failure.ticket)
            })
        } catch let failure as WorkerFailure where failure.code == "resident_generation_missing" {
            if slotClosed {
                // CommandMailbox.c closed this slot when lua_State changed.
                // Retire the dead lease so the next status can open a fresh slot.
                try? activeMailbox.close()
                mailbox = nil
                generationBootstrapped = false
            }
            throw failure
        } catch MailboxFailure.notStarted(let lost) {
            throw WorkerFailure(lost ? "disconnected" : "waiting", "hades2.error.commandNotExecuted")
        } catch MailboxFailure.invalidRequest {
            throw WorkerFailure("invalid_request", "hades2.error.featureCodeTooLong")
        } catch MailboxFailure.unacknowledged {
            throw WorkerFailure("mailbox_unacknowledged", "hades2.error.commandConnectionUnavailable")
        } catch MailboxFailure.rejected(_, let detail) {
            throw WorkerFailure("mailbox_unavailable", "hades2.error.commandConnectionUnavailable", diagnostic: detail)
        } catch MailboxFailure.notSent {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        } catch MailboxFailure.unknown(let detail) {
            stickyTainted = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail)
        } catch MailboxFailure.restartRequired {
            stickyTainted = true
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        }
        ticket = reply.ticket
        guard endpoint.isCurrent() else {
            stickyTainted = true
            activeMailbox.poison()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        return Data(reply.text.utf8)
    }

    func requireUsable() throws { try resourceRecovery.requireUsable(tainted: tainted) }

    func status(acknowledgedRevision revision: Int?) throws -> Data {
        func runStatus(revision: Int?, includeBootstrap: Bool) throws -> Data {
            let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let observe = "__MacGamingTrainerV1.observe(\"status\",{includeCatalogs=false},\"\(nonce)\",\(revision.map(String.init) ?? "nil"))"
            let dispatch = "return __MacGamingTrainerV1.encodeStatus(\(observe),\(resultLimit))"
            let source = (includeBootstrap && resident != nil) ? (resident!.bootstrap + "\n" + dispatch) : dispatch
            do {
                let data = try execute(source)
                if resident != nil { generationBootstrapped = true }
                return data
            } catch let failure as WorkerFailure where failure.code == "lua_error" {
                let detail = failure.diagnostic ?? failure.presentation
                if Self.bootstrapWaitingMarkers.contains(where: { detail.contains($0) }) {
                    throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: detail)
                }
                throw failure
            }
        }

        let includeBootstrap = resident != nil && !generationBootstrapped
        do {
            return try runStatus(revision: revision, includeBootstrap: includeBootstrap)
        } catch let failure as WorkerFailure where failure.code == "resident_generation_missing" && resident != nil {
            generationBootstrapped = false
            return try runStatus(revision: nil, includeBootstrap: true)
        }
    }

    func catalog(generation: String) throws -> Data {
        do {
            return try execute("return __MacGamingTrainerV1.encodeCatalogSnapshot(\(literal(generation)),\(resultLimit))")
        } catch let failure as Hades2CompletedFailure {
            try failure.acknowledge()
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
        } catch let failure as WorkerFailure where failure.code == "outcome_unknown" && !failure.earlierAction {
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable",
                                diagnostic: failure.diagnostic)
        }
    }

    func page(offset: Int, catalogGeneration: String?) throws -> Data {
        let call = catalogGeneration.map { "readCatalogPage(\(literal($0)),\(offset),\(resultLimit))" }
            ?? "readStatusPage(\(offset),\(resultLimit))"
        do { return try execute("return __MacGamingTrainerV1." + call) }
        catch let failure as Hades2CompletedFailure where catalogGeneration != nil {
            try failure.acknowledge()
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
        } catch let failure as WorkerFailure where catalogGeneration != nil && failure.code == "outcome_unknown" && !failure.earlierAction {
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable",
                                diagnostic: failure.diagnostic)
        }
    }

    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data {
        try mutate(
            command: "set_resource",
            params: ["resource": change.resource, "amount": change.amount, "requestId": change.requestID],
            generation: change.generation,
            requestID: change.requestID,
            acknowledgedRevision: acknowledgedRevision,
            timeout: nil
        )
    }

    func mutate(command: String, params: [String: Any], generation: String, requestID: String?,
                acknowledgedRevision: Int?, timeout overrideTimeout: TimeInterval? = nil) throws -> Data {
        guard endpoint.isCurrent() else { throw WorkerFailure("disconnected", "hades2.error.notAttached") }
        let source = try Hades2LuaCodec.mutationSource(
            command: command,
            params: params,
            generation: generation,
            acknowledgedRevision: acknowledgedRevision,
            resultLimit: resultLimit
        )
        // Journal the key of the receipt this exact lease will write, before submitting.
        let activeMailbox = try ensureMailbox()
        let key = Hades2ResourceRecovery.recoverableKey(activeMailbox.nextReceiptKey, command: command,
                                                        requestID: requestID, lifetime: lifetime)
        return try resourceRecovery.send(method: command, requestID: requestID, receiptKey: key,
                                         tainted: { self.tainted }) {
            try self.execute(source, timeout: overrideTimeout, on: activeMailbox)
        }
    }

    func reconcile(calls: [(command: String, params: [String: Any])], generation: String,
                   acknowledgedRevision: Int?, timeout overrideTimeout: TimeInterval? = nil) throws -> Data {
        guard endpoint.isCurrent() else { throw WorkerFailure("disconnected", "hades2.error.notAttached") }
        let source = try Hades2LuaCodec.batchSource(
            calls: calls,
            generation: generation,
            acknowledgedRevision: acknowledgedRevision,
            resultLimit: resultLimit
        )
        return try resourceRecovery.send(method: "replay_preferences", requestID: nil, tainted: { self.tainted }) {
            try self.execute(source, timeout: overrideTimeout ?? 5.0)
        }
    }

    var hasPendingReceipt: Bool { ticket != nil && !tainted && endpoint.isCurrent() }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        try resourceRecovery.recordUnknown(receipt)
    }

    func acknowledgeUnconfirmed(_ release: () throws -> Void) throws {
        try resourceRecovery.acknowledge(nil, release: release)
    }

    private func takeRelease() throws -> () throws -> Void {
        guard let ticket, let activeMailbox = mailbox else { throw MailboxFailure.unacknowledged }
        self.ticket = nil
        guard endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
        return { try activeMailbox.acknowledge(ticket) }
    }

    // A continuation page releases its transport slot only. The mutation
    // reservation stays open until the entire snapshot has been validated.
    func acknowledgePage() throws {
        let release = try takeRelease()
        try release()
    }

    func acknowledge(_ receipt: [String: Any]?) throws {
        try resourceRecovery.acknowledge(receipt, release: takeRelease())
    }

    var recoveryLease: (any RetainedReceiptLease)? { mailbox }
}

extension Hades2Mailbox {
    var supportsTimeWarp: Bool { speedHelper != nil }

    /// Controls share the resident lease. Unlike a Lua command or a Hades I
    /// speed change, the Hades II response already includes the final readback.
    func currentSpeed() throws -> Double {
        try controlSpeed(.current, speed: 1)
    }

    func setSpeed(_ speed: Double, requestID: String? = nil) throws -> Double {
        guard (0...10).contains(speed) else { throw WorkerFailure.invalid("Expected a speed between 0 and 10") }
        return try controlSpeed(abs(speed - 1.0) <= 1e-9 ? .reset : .set, speed: speed, requestID: requestID)
    }

    private func controlSpeed(_ operation: Hades2SpeedControl, speed: Double, requestID: String? = nil) throws -> Double {
        guard let speedHelper else {
            throw WorkerFailure("time_warp_helper_missing", "host.timeWarp.error.helperMissing",
                                arguments: ["libMGTTimeWarp.dylib"])
        }
        guard !tainted else { throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired") }
        guard endpoint.isCurrent() else { throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected") }
        // A control exchange may take the whole rendezvous budget. Do not start
        // one that could still be running when the Host stops waiting.
        if let requestDeadline = Self.requestDeadline,
           Self.seconds(until: requestDeadline) < MailboxEndpoint.exchangeSeconds {
            throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: "Host deadline reached")
        }
        let activeMailbox = try ensureMailbox()
        let pending: OnlineMailboxTransaction?
        do {
            pending = operation == .current ? nil : try Hades2ResourceRecovery.begin(journal, lifetime: lifetime,
                method: "time_warp.set_speed", requestID: requestID, permitsTicketlessReply: true)
        } catch RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected")
        }

        let reply: MailboxReply
        do {
            (reply, _) = try activeMailbox.control(operation.request(speed, helper: speedHelper), mutating: pending != nil) {
                operation.classify($0, expected: speed)
            }
        } catch {
            if let pending, !tainted { try pending.withdrawNotStarted() }
            switch error {
            case MailboxFailure.unknown(let detail):
                stickyTainted = true
                if pending == nil {
                    throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable", diagnostic: detail)
                }
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail)
            case MailboxFailure.restartRequired:
                stickyTainted = true
                throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
            case MailboxFailure.notSent, MailboxFailure.wrongPeer:
                throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected")
            default: throw error
            }
        }
        guard endpoint.isCurrent() else {
            if pending == nil { throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected") }
            stickyTainted = true
            activeMailbox.poison()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        needsSpeedReset = !mgt_time_warp_neutral_readback(reply.number)
        if let pending {
            let receipt: [String: Any] = ["actionOutcome": "completed", "gameSpeed": reply.number]
            do {
                try pending.recordConfirmation(receipt)
                // This control synchronously returned its final readback.
                // Recheck the endpoint without manufacturing a native ACK.
                guard endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
                try pending.retireConfirmedWithoutTicket()
            } catch {
                // The game already runs at the new speed, so this is not a definite failure.
                stickyTainted = true
                activeMailbox.poison()
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown",
                                    diagnostic: BackendDiagnostic.detail(for: error))
            }
        }
        return reply.number
    }

    func close(allowSpeedReset: Bool = true) throws {
        defer { mailbox = nil }
        if allowSpeedReset && needsSpeedReset && !tainted && endpoint.isCurrent() {
            do {
                let actual = try setSpeed(1)
                guard mgt_time_warp_neutral_readback(actual) else {
                    throw WorkerFailure("effects_unconfirmed", "host.backend.error.effectsUnconfirmed")
                }
            } catch {
                try mailbox?.close()
                throw error
            }
        }
        try mailbox?.close()
    }
}
