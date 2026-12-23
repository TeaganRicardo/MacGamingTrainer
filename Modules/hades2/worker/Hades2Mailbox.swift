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
    func acknowledge(_ receipt: [String: Any]?) throws
    func recordUnknown(_ receipt: [String: Any]?) throws
    func invalidateGeneration()
    func close(allowSpeedReset: Bool) throws
    /// The game keeps a lost worker's receipt and runs nothing until this
    /// lease accepts or rejects it by its exact key.
    var receiptPending: Bool { get }
    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt
    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws
}

extension Hades2ResidentSource {
    var supportsTimeWarp: Bool { false }
    var receiptPending: Bool { false }
    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt { throw MailboxFailure.restartRequired }
    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws { throw MailboxFailure.restartRequired }
    func recordUnknown(_ receipt: [String: Any]?) throws {}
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

/// One connected writer. Persist uncertainty before dispatch and a verified
/// receipt before release. A failed ACK must leave the confirmed row in place.
final class Hades2ResourceRecovery {
    private let journal: RuntimeRecoveryJournal
    private let lifetime: ProcessLifetime
    private var mutation: RecoveryRequest?

    init(journal: RuntimeRecoveryJournal, lifetime: ProcessLifetime) {
        self.journal = journal
        self.lifetime = lifetime
    }

    /// Match the adapter's durable guard even after a lost reply has
    /// poisoned the lease. Never probe the resident for an uncertain result.
    func requireUsable(tainted: Bool) throws {
        guard tainted else { return }
        if let document = try? journal.read(), lifetime.same(document.lifetime),
           document.requests.contains(where: { $0.outcome == .unknown }) {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        }
        throw WorkerFailure("restart_required", "hades2.error.restartRequired")
    }

    /// A lost worker's retained receipt can settle only a request it completes:
    /// one with its own request ID, whose single submission is its whole game
    /// effect. A command that also records a durable preference after its
    /// receipt is incomplete without that write, so it is never keyed.
    static func recoverableKey(_ next: MailboxRetainedKey, command: String, requestID: String?,
                               lifetime: ProcessLifetime) -> OwnedMailboxReceiptKey? {
        guard let requestID, lifetime.nativeReceiptStartToken != nil,
              !Hades2Profiles.capturedCommands.contains(command) else { return nil }
        return OwnedMailboxReceiptKey(generationHigh: next.generationHigh, generationLow: next.generationLow,
                                      sequence: next.sequence, requestID: requestID)
    }

    /// `receiptKey` names the receipt of the one submission `execute` makes. A
    /// journal format that cannot store it leaves the request unrecoverable.
    func send(method: String, requestID: String?, receiptKey: OwnedMailboxReceiptKey? = nil,
              tainted: () -> Bool, execute: () throws -> Data) throws -> Data {
        let request: RecoveryRequest
        do {
            if let receiptKey, journal.codec.supportsOwnedMailbox {
                request = try journal.beginOwnedMailbox(lifetime, method: method, key: receiptKey)
            } else {
                request = try journal.begin(lifetime, method: method, requestID: requestID)
            }
        } catch RecoveryFailure.unknown {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        } catch RecoveryFailure.confirmed {
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        }
        do {
            let data = try execute()
            mutation = request
            return data
        } catch {
            // Core proves refusal or cancellation before claim. A lost/ambiguous result remains durable.
            if !tainted(), try !journal.finish(request) { throw RecoveryFailure.lifetime }
            throw error
        }
    }

    func send(_ change: Hades2ResourceChange, tainted: () -> Bool, execute: () throws -> Data) throws -> Data {
        try send(method: "set_resource", requestID: change.requestID, tainted: tainted, execute: execute)
    }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        guard let mutation else { return }
        _ = try journal.finish(mutation, outcome: .unknown, receipt: receipt)
        self.mutation = nil
    }

    func acknowledge(_ receipt: [String: Any]?, release: () throws -> Void) throws {
        if let mutation {
            guard let receipt, try journal.finish(mutation, outcome: .confirmed, receipt: receipt) else {
                throw RecoveryFailure.lifetime
            }
        }
        try release()
        if let mutation {
            guard try journal.finish(mutation) else { throw RecoveryFailure.lifetime }
            self.mutation = nil
        }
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
        guard !stickyTainted else { throw WorkerFailure("restart_required", "hades2.error.restartRequired") }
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
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        } catch MailboxFailure.unknown(let detail) {
            stickyTainted = true
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: detail)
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
                if detail.contains("MGT_OUTCOME_UNKNOWN:") { return .unknown(detail) }
                if detail.contains("MGT_RESIDENT_RESTART_REQUIRED:") {
                    return .refusal(WorkerFailure("restart_required", "hades2.error.residentCleanupFailed", diagnostic: detail))
                }
                if status == -1000 || detail == "Hades II generation changed"
                    || (detail.contains("__MacGamingTrainerV1") && detail.contains("nil value"))
                {
                    if status == -1000 { slotClosed = true }
                    return .refusal(WorkerFailure("resident_generation_missing",
                                                  "Lua runtime generation changed before command execution",
                                                  diagnostic: detail))
                }
                return .refusal(WorkerFailure("lua_error", detail.isEmpty ? "hades2.error.luaFailed" : detail,
                                              diagnostic: detail.isEmpty ? nil : detail))
            }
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
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: detail)
        } catch MailboxFailure.restartRequired {
            stickyTainted = true
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        }
        ticket = reply.ticket
        guard endpoint.isCurrent() else {
            stickyTainted = true
            activeMailbox.poison()
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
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
        try execute("return __MacGamingTrainerV1.encodeCatalogSnapshot(\(literal(generation)),\(resultLimit))")
    }

    func page(offset: Int, catalogGeneration: String?) throws -> Data {
        let call = catalogGeneration.map { "readCatalogPage(\(literal($0)),\(offset),\(resultLimit))" }
            ?? "readStatusPage(\(offset),\(resultLimit))"
        return try execute("return __MacGamingTrainerV1." + call)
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
            acknowledgedRevision: acknowledgedRevision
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
            acknowledgedRevision: acknowledgedRevision
        )
        return try resourceRecovery.send(method: "replay_preferences", requestID: nil, tainted: { self.tainted }) {
            try self.execute(source, timeout: overrideTimeout ?? 5.0)
        }
    }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        try resourceRecovery.recordUnknown(receipt)
    }

    func acknowledge(_ receipt: [String: Any]?) throws {
        guard let ticket, let activeMailbox = mailbox else { throw MailboxFailure.unacknowledged }
        self.ticket = nil
        guard endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
        try resourceRecovery.acknowledge(receipt) { try activeMailbox.acknowledge(ticket) }
    }

    var receiptPending: Bool { mailbox?.receiptPending == true }

    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt {
        guard let mailbox, endpoint.isCurrent() else { throw MailboxFailure.notSent(ESRCH) }
        return try mailbox.readRetained(key)
    }

    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws {
        guard let mailbox, endpoint.isCurrent() else { throw MailboxFailure.notSent(ESRCH) }
        try mailbox.resolveRetained(key, accept: accept)
    }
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
        guard !tainted else { throw WorkerFailure("restart_required", "hades2.error.restartRequired") }
        guard endpoint.isCurrent() else { throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected") }
        // A control exchange may take the whole rendezvous budget. Do not start
        // one that could still be running when the Host stops waiting.
        if let requestDeadline = Self.requestDeadline,
           Self.seconds(until: requestDeadline) < MailboxEndpoint.exchangeSeconds {
            throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: "Host deadline reached")
        }
        let activeMailbox = try ensureMailbox()
        let pending: RecoveryRequest?
        do {
            pending = operation == .current ? nil : try journal.begin(lifetime, method: "time_warp.set_speed",
                                                                        requestID: requestID)
        } catch RecoveryFailure.unknown {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        } catch RecoveryFailure.confirmed {
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        } catch RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected")
        }

        let reply: MailboxReply
        do {
            (reply, _) = try activeMailbox.control(operation.request(speed, helper: speedHelper), mutating: pending != nil) {
                operation.classify($0, expected: speed)
            }
        } catch {
            if let pending, !tainted, try !journal.finish(pending) { throw RecoveryFailure.lifetime }
            switch error {
            case MailboxFailure.unknown(let detail):
                stickyTainted = true
                throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: detail)
            case MailboxFailure.restartRequired:
                stickyTainted = true
                throw WorkerFailure("restart_required", "hades2.error.restartRequired")
            case MailboxFailure.notSent, MailboxFailure.wrongPeer:
                throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected")
            default: throw error
            }
        }
        guard endpoint.isCurrent() else {
            if pending == nil { throw WorkerFailure("disconnected", "host.timeWarp.error.disconnected") }
            stickyTainted = true
            activeMailbox.poison()
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        }
        needsSpeedReset = abs(reply.number - 1.0) > 1e-6
        if let pending {
            let receipt: [String: Any] = ["actionOutcome": "completed", "gameSpeed": reply.number]
            guard try journal.finish(pending, outcome: .confirmed, receipt: receipt),
                  try journal.finish(pending) else { throw RecoveryFailure.lifetime }
        }
        return reply.number
    }

    func close(allowSpeedReset: Bool = true) throws {
        defer { mailbox = nil }
        if allowSpeedReset && needsSpeedReset && !tainted && endpoint.isCurrent() {
            do { _ = try setSpeed(1) }
            catch {
                try mailbox?.close()
                throw error
            }
        }
        try mailbox?.close()
    }
}
