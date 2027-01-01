import Foundation
import MGTMailboxClient

/// Bind the selected Intel image and its packaged helper to one Core lease.
/// Only a verified absence can reach a separately supplied cold handoff.
final class HadesResidentMailbox: HadesDirectMailbox {
    typealias Handoff = (MailboxBootstrapRequest) throws -> [String: Any]

    private let lifetime: ProcessLifetime
    private let endpoint: MailboxEndpoint
    private let handoff: Handoff
    private let resident: HadesResidentProgram
    private var lease: CommandMailbox?
    var socketPath: String { endpoint.path }

    init(_ target: BackendTarget, game: UUID, module: URL, handoff: @escaping Handoff) throws {
        let owner = target.lifetime
        lifetime = owner
        self.handoff = handoff
        let helper = module.appendingPathComponent("native/libMGTHadesCommandMailbox.dylib")
        guard FileManager.default.fileExists(atPath: helper.path) else {
            throw WorkerFailure("operation_failed", "hades.error.directLibraryMissing",
                                diagnostic: "Missing packaged Hades mailbox library.")
        }
        do {
            endpoint = try MailboxEndpoint.forTarget(target, tag: "h1", game: game,
                                                     helperFile: helper, cpu: CPU_TYPE_X86_64)
        } catch { throw HadesMailboxClock.transportFailure(error) }
        resident = try HadesResidentProgram(directory: module.appendingPathComponent("backend"))
    }

    func ping(_ path: String, owner: ProcessLifetime, deadline: ContinuousClock.Instant) throws -> Bool {
        guard path == endpoint.path, lifetime.same(owner), endpoint.isCurrent(), .now < deadline else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        do {
            guard let peer = try endpoint.ping() else { return false }
            guard !peer.tainted else { throw MailboxFailure.restartRequired }
            if peer.receiptPending {
                throw WorkerFailure("retained_receipt_pending", "host.backend.error.targetOutcomeUnknown")
            }
            guard peer.ready else { throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady") }
            guard .now < deadline, lease == nil else { throw MailboxFailure.notSent(ETIMEDOUT) }
            lease = try CommandMailbox(endpoint)
            return true
        } catch { throw HadesMailboxClock.transportFailure(error) }
    }

    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any] {
        guard request.lifetime.same(lifetime), request.socketPath == socketPath,
              endpoint.isCurrent(), lease == nil, .now < request.deadline else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        return try handoff(request)
    }

    func configure(_ id: String, features: HadesPreferences.Fields,
                   deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        try submit(resident.configure(id, features: features), id: id, deadline: deadline)
    }

    func status(_ id: String, resuming: Bool, deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        try submit(resident.status(id, resuming: resuming), id: id, deadline: deadline)
    }

    func currentSpeed(journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double? {
        guard let lease else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
        // Leave the clock unobserved if the remaining budget cannot fit
        // Core's complete three-second control exchange.
        guard ContinuousClock.now.advanced(by: .seconds(3)) < deadline else { return nil }
        return try HadesMailboxClock.currentSpeed(on: lease, endpoint: endpoint, lifetime: lifetime, journal: journal)
    }

    func send(_ id: String, method: String, values: [String: Any],
              deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        let program: String
        do { program = try resident.command(id, method: method, values: values) }
        catch {
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("invalid_value", "hades.error.invalidValue"))
        }
        return try submit(program, id: id, method: method, deadline: deadline)
    }

    func setSpeed(_ value: Double, journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double {
        guard let lease, endpoint.isCurrent(), ContinuousClock.now.advanced(by: .seconds(3)) < deadline else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        return try HadesMailboxClock(borrowing: lease, endpoint: endpoint, lifetime: lifetime, journal: journal).setSpeed(value)
    }

    private func submit(_ source: String, id: String, method: String? = nil,
                        deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        let remaining = min(Duration.seconds(8), ContinuousClock.now.duration(to: deadline))
        guard let lease, remaining > .zero else {
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("not_connected", "hades.error.notConnected"))
        }
        let (seconds, fraction) = remaining.components
        let reply: MailboxCommandReply
        let notReady = WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
        do {
            reply = try lease.execute(source, timeout: Double(seconds) + Double(fraction) / 1e18) { status, diagnostic in
                // The native consumer proves that generation loss and stack
                // exhaustion precede evaluation. Core must still ACK the ticket.
                switch Int(status) {
                case MGT_LUA_GENERATION_CHANGED:
                    return .refusal(HadesColdConnect.NotStarted(id: id, failure: notReady, generationChanged: true))
                case MGT_LUA_STACK_UNAVAILABLE:
                    return .refusal(HadesColdConnect.NotStarted(id: id, failure: notReady))
                default:
                    guard let method, let reason = HadesColdConnect.Refusal.reason(diagnostic, method: method) else {
                        return .unknown(diagnostic)
                    }
                    return .refusal(HadesColdConnect.Refusal(id: id, reason: reason))
                }
            }
        } catch let failure as MailboxUnconfirmed {
            // A raw resident ownership/compatibility marker is not a typed
            // terminal effect witness for this runtime. Its asynchronous or
            // partially installed state may still be unsafe for any command
            // using this same lease, including native clock controls.
            let unsafe = ["hades.error.restartRequired", "hades.error.outcomeUnknown",
                          "MGT_OUTCOME_UNKNOWN:", "MGT_RESIDENT_RESTART_REQUIRED:"]
            if unsafe.contains(where: { failure.detail.contains($0) }) {
                lease.poison()
                throw MailboxFailure.unknown(failure.detail)
            }
            throw HadesColdConnect.CompletedFailure(id: id, sequence: failure.sequence,
                                                     acknowledge: { try lease.acknowledge(failure.ticket) })
        } catch MailboxFailure.notStarted(let lost) {
            let failure = lost ? WorkerFailure("not_connected", "hades.error.notConnected")
                               : WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
            throw HadesColdConnect.NotStarted(id: id, failure: failure)
        } catch MailboxFailure.rejected, MailboxFailure.invalidRequest {
            // execute() rejected publication before the consumer could claim it.
            throw HadesColdConnect.NotStarted(id: id, failure: notReady)
        } catch MailboxFailure.restartRequired {
            // The lease refused before sending: the game still keeps a lost
            // worker's receipt that nothing here can prove.
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired"))
        } catch MailboxFailure.notSent {
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("not_connected", "hades.error.notConnected"))
        }
        // An incompatible or incomplete resident must never be overwritten.
        if reply.text.utf8.elementsEqual(HadesResidentProgram.stale(id).utf8) {
            try lease.acknowledge(reply.ticket)
            throw HadesColdConnect.Refusal(id: id, reason: .staleTarget)
        }
        if try reply.text.utf8.elementsEqual(HadesResidentProgram.unavailable(id).utf8) {
            try lease.acknowledge(reply.ticket)
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired"))
        }
        return .init(bytes: Data(reply.text.utf8), sequence: reply.sequence) {
            try lease.acknowledge(reply.ticket)
        }
    }

    var nextReceiptKey: MailboxRetainedKey? { lease?.nextReceiptKey }

    func recoveryLease() throws -> (any RetainedReceiptLease)? { try endpoint.recoveryLease() }

    func close() throws {
        try lease?.close()
        lease = nil
    }
}
