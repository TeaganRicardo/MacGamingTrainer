import Foundation
import MGTMailboxClient

/// Native controls for an already bootstrapped Hades I endpoint. A confirmed
/// speed receipt must be durable before the consumer accepts the acknowledgement.
final class HadesMailboxClock {
    private enum Operation: UInt32 {
        case current = 1, set, reset
        static let acknowledge: UInt32 = 4
    }

    private enum ClockStatus: UInt32 {
        case incompatible = 1, notReady, verifyFailed, unknown, invalidValue, tainted
    }

    private let endpoint: MailboxEndpoint
    private let lifetime: ProcessLifetime
    private let journal: RuntimeRecoveryJournal
    private var box: CommandMailbox
    private var changed = false

    init(target: BackendTarget, game: UUID, helper: URL, journal: RuntimeRecoveryJournal) throws {
        let lifetime = target.lifetime
        self.lifetime = lifetime
        self.journal = journal
        do {
            endpoint = try MailboxEndpoint.forTarget(target, tag: "h1", game: game,
                                                     helperFile: helper, cpu: CPU_TYPE_X86_64)
            guard let peer = try endpoint.ping() else { throw MailboxFailure.notSent(ENOENT) }
            guard !peer.tainted else { throw MailboxFailure.restartRequired }
        } catch { throw Self.transportFailure(error) }
        do { try journal.prepare(lifetime) }
        catch { throw HadesColdConnect.refusal(error, by: journal, for: lifetime) }
        do { box = try CommandMailbox(endpoint) }
        catch { throw Self.transportFailure(error) }
    }

    // The ordinary worker already owns a verified slot. Borrow that exact
    // lease for a single control without replacing or closing its slot.
    init(borrowing lease: CommandMailbox, endpoint: MailboxEndpoint, lifetime: ProcessLifetime,
                 journal: RuntimeRecoveryJournal) {
        self.endpoint = endpoint
        self.lifetime = lifetime
        self.journal = journal
        box = lease
    }

    static func currentSpeed(on lease: CommandMailbox, endpoint: MailboxEndpoint, lifetime: ProcessLifetime,
                             journal: RuntimeRecoveryJournal) throws -> Double {
        try HadesMailboxClock(borrowing: lease, endpoint: endpoint, lifetime: lifetime, journal: journal).currentSpeed()
    }

    /// Core wraps lost mutating receipts as .unknown. Bare socket failures
    /// here belong to a read or lease setup, not to journal I/O.
    static func transportFailure(_ error: Error) -> WorkerFailure {
        switch error {
        case let failure as WorkerFailure: return failure
        case MailboxFailure.restartRequired, MailboxFailure.unacknowledged:
            return WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        case MailboxFailure.unknown(let detail):
            return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail)
        case MailboxFailure.notSent, MailboxFailure.notStarted:
            return WorkerFailure("not_connected", "hades.error.notConnected")
        case MailboxFailure.rejected(let status, let reason) where status == MGT_RDV_WAITING:
            return WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady", diagnostic: reason)
        case let socket as POSIXError where socket.code != .ECONNRESET:
            return WorkerFailure("not_connected", "hades.error.notConnected", diagnostic: String(describing: socket))
        case is MailboxFailure, is POSIXError:
            // RendezvousSocket reports a truncated response (EOF) as ECONNRESET.
            return WorkerFailure("incompatible", "hades.error.unsupportedBuild")
        default:
            return WorkerFailure("operation_failed", "host.backend.error.operationFailed", diagnostic: String(describing: error))
        }
    }

    func currentSpeed() throws -> Double {
        do {
            let (reply, _) = try box.control(.init(Operation.current.rawValue, payload: Data()), mutating: false) {
                classify($0, operation: .current, value: 1)
            }
            return HadesPreferences.speedCoefficient(reply.number)
        } catch {
            let failure = Self.transportFailure(error)
            // Read failure can invalidate the route, but cannot create an
            // unknown speed mutation.
            if failure.code == "outcome_unknown" {
                throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable",
                                    diagnostic: failure.diagnostic)
            }
            throw failure
        }
    }

    func setSpeed(_ value: Double) throws -> Double {
        guard (0...10).contains(value) else { throw WorkerFailure("invalid_value", "hades.error.invalidValue") }
        return try perform(value == 1 ? .reset : .set, method: "time_warp.set_speed", value: value == 0 ? 0 : Float(value))
    }

    func disconnect() throws -> Double? {
        let result: Double?
        do { result = try perform(.reset, method: "disconnect") }
        catch MailboxFailure.rejected(let code, _) where code == MGT_RDV_UNAUTHORIZED { result = nil }
        try close()
        return result
    }

    /// Closing an abandoned lease must not implicitly repeat a failed reset.
    func close() throws {
        do { try box.close() }
        catch { throw WorkerFailure("detach_failed", "hades.error.disconnectFailed", diagnostic: String(describing: error)) }
    }

    private func classify(_ reply: MailboxReply, operation: Operation, value: Float) -> MailboxControlVerdict {
        func refuse(_ code: String, _ key: String) -> MailboxControlVerdict {
            .failed(.refusal(WorkerFailure(code, key, diagnostic: reply.diagnostic)))
        }
        // A current-speed read has no mutation sequence: success requires
        // the OK payload as well as the OK envelope. Never mask quarantine.
        if reply.status != MGT_RDV_OK || reply.tainted || (operation == .current && reply.value != 0) {
            switch ClockStatus(rawValue: reply.value) {
            case .unknown:
                return operation == .current
                    ? refuse("observation_unavailable", "host.backend.error.observationUnavailable")
                    : .failed(.unknown(reply.diagnostic))
            case .tainted: return .failed(.refusal(MailboxFailure.restartRequired))
            case _ where operation == .current && reply.status == MGT_RDV_OK:
                return refuse("debugger_protocol", "hades.error.connectionReplyInvalid")
            case .invalidValue: return refuse("invalid_value", "hades.error.invalidValue")
            case .notReady: return refuse("runtime_not_ready", "hades.error.runtimeNotReady")
            case .verifyFailed:
                guard operation != .current || (reply.status == MGT_RDV_FAILURE && reply.ready) else {
                    return refuse("debugger_protocol", "hades.error.connectionReplyInvalid")
                }
                return refuse("time_warp_verify_failed", "host.timeWarp.error.verifyFailed")
            case .incompatible, nil: return .failed(.refusal(MailboxFailure.rejected(reply.status, reply.diagnostic)))
            }
        }
        if operation == .current && !reply.ready {
            return refuse("runtime_not_ready", "hades.error.runtimeNotReady")
        }
        guard (0...10).contains(reply.number) else {
            if operation == .current { return refuse("debugger_protocol", "hades.error.connectionReplyInvalid") }
            return .failed(.unknown("Invalid Hades clock readback"))
        }
        switch operation {
        case .current: return .accepted
        case .reset:
            // Reset has no ownership token. The finite readback is the
            // actual effect; its caller still verifies 1× before claiming
            // cleanup. Unexpected ownership metadata is not a valid receipt.
            return reply.value == 0 ? .accepted : .failed(.unknown("Unexpected Hades reset receipt"))
        case .set:
            // A non-1× submission carries an ownership token even if the
            // reported finite coefficient differs. Never drop that ACK.
            if reply.value != 0 {
                return .acknowledgeWith(.init(Operation.acknowledge, payload: withUnsafeBytes(of: reply.value) { Data($0) }))
            }
            guard value == 1, reply.number == 1 else { return .failed(.unknown("Hades speed receipt is missing")) }
            return .accepted
        }
    }

    private func perform(_ operation: Operation, method: String, value: Float = 1) throws -> Double {
        let pending: OnlineMailboxTransaction
        do { pending = try journal.beginOnline(lifetime, method: method, permitsTicketlessReply: true) }
        catch { throw HadesColdConnect.refusal(error, by: journal, for: lifetime) }
        let payload = operation == .set ? withUnsafeBytes(of: value) { Data($0) } : Data()
        func send() throws -> (MailboxReply, MailboxTicket?) {
            try box.control(.init(operation.rawValue, payload: payload), mutating: operation != .current) {
                classify($0, operation: operation, value: value)
            }
        }
        let reply: MailboxReply
        let ticket: MailboxTicket?
        do {
            do { (reply, ticket) = try send() }
            catch MailboxFailure.rejected(let code, _) where code == MGT_RDV_UNAUTHORIZED &&
                method == "disconnect" && changed {
                // Only an explicit pre-execution refusal permits a replacement
                // lease, and only to reset a clock previously changed by us.
                try box.close()
                box = try CommandMailbox(endpoint)
                (reply, ticket) = try send()
            }
        } catch {
            let failure = Self.transportFailure(error)
            switch failure.code {
            case "not_connected", "incompatible", "runtime_not_ready", "invalid_value":
                try settle { try pending.withdrawNotStarted() }
                if case MailboxFailure.rejected(let code, _) = error, code == MGT_RDV_UNAUTHORIZED,
                   method == "disconnect", !changed { throw error }
            case "debugger_protocol" where operation == .current,
                 "time_warp_verify_failed" where operation == .current:
                // A definite read refusal proves no speed. Only retire this
                // exact reservation; a replaced journal must remain blocked.
                try settle { try pending.withdrawNotStarted() }
            default: box.poison()
            }
            throw failure
        }
        func requireOwner() throws {
            guard endpoint.isCurrent() else { throw RecoveryFailure.lifetime }
        }
        try settle { try requireOwner() }
        var receipt: [String: Any] = ["method": method, "gameSpeed": reply.number, "connected": true]
        if let ticket {
            receipt["ackId"] = "native-speed-\(reply.value)"
            receipt["ackSequence"] = reply.value
            try settle { try pending.recordConfirmation(receipt) }
            do {
                try pending.acknowledgeConfirmed {
                    try requireOwner()
                    try box.acknowledge(ticket)
                }
            }
            catch {
                throw WorkerFailure("restart_required", "hades.error.commandResultConnectionLost",
                                    diagnostic: String(describing: error))
            }
            try settle {
                try requireOwner()
                try pending.retireConfirmedAfterAck()
            }
        } else {
            // A classified synchronous reset returns a finite native value,
            // not a retained ticket. Do not invent an ownership token or ACK.
            try settle {
                try pending.recordConfirmation(receipt)
                try requireOwner()
                try pending.retireConfirmedWithoutTicket()
            }
        }
        if operation != .current { changed = reply.number != 1 }
        return HadesPreferences.speedCoefficient(reply.number)
    }

    private func settle(_ action: () throws -> Void) throws {
        do { try action() } catch {
            box.poison()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: String(describing: error))
        }
    }
}
