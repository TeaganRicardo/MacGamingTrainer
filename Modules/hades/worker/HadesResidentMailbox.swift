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
            endpoint = try MailboxEndpoint(tag: "h1", pid: owner.pid, game: game, helperFile: helper,
                                           cpu: CPU_TYPE_X86_64) {
                guard ProcessLifetime.identify(owner.pid)?.same(owner) == true,
                      let path = TrainerTargetExecutable.path(for: owner.pid) else { return false }
                return TrainerTargetExecutable(path).url == target.executable.url
            }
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
        return try submit(program, id: id, deadline: deadline)
    }

    func setSpeed(_ value: Double, journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double {
        guard let lease, endpoint.isCurrent(), ContinuousClock.now.advanced(by: .seconds(3)) < deadline else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        return try HadesMailboxClock(borrowing: lease, endpoint: endpoint, lifetime: lifetime, journal: journal).setSpeed(value)
    }

    private func submit(_ source: String, id: String, deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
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
                switch status {
                case -1000: return .refusal(HadesColdConnect.NotStarted(id: id, failure: notReady, generationChanged: true))
                case -1001: return .refusal(HadesColdConnect.NotStarted(id: id, failure: notReady))
                default: return .unknown(diagnostic)
                }
            }
        } catch MailboxFailure.notStarted(let lost) {
            let failure = lost ? WorkerFailure("not_connected", "hades.error.notConnected")
                               : WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
            throw HadesColdConnect.NotStarted(id: id, failure: failure)
        } catch MailboxFailure.rejected, MailboxFailure.invalidRequest {
            // execute() rejected publication before the consumer could claim it.
            throw HadesColdConnect.NotStarted(id: id, failure: notReady)
        } catch MailboxFailure.notSent {
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("not_connected", "hades.error.notConnected"))
        }
        // An incompatible or incomplete resident must never be overwritten.
        if reply.text == "stale:\(id)" {
            try lease.acknowledge(reply.ticket)
            throw HadesColdConnect.Refusal(id: id, reason: .staleTarget)
        }
        if reply.text == HadesResidentProgram.unavailable(id) {
            try lease.acknowledge(reply.ticket)
            throw HadesColdConnect.NotStarted(id: id, failure: WorkerFailure("restart_required", "hades.error.restartRequired"))
        }
        return .init(bytes: Data(reply.text.utf8), sequence: reply.sequence) {
            try lease.acknowledge(reply.ticket)
        }
    }

    var nextReceiptKey: (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64)? {
        guard let next = lease?.nextReceiptKey else { return nil }
        return (next.generationHigh, next.generationLow, next.sequence)
    }

    var receiptPending: Bool { lease?.receiptPending ?? false }

    func readRetained(_ key: (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64)) throws -> (outcome: UInt32, status: Int32, bytes: Data) {
        guard let lease else { throw MailboxFailure.restartRequired }
        let retained = MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                          sequence: key.sequence)
        let receipt = try lease.readRetained(retained)
        guard receipt.key == retained else { throw MailboxFailure.receiptMismatch }
        return (receipt.outcome, receipt.status, receipt.bytes)
    }

    func resolveRetained(_ key: (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64), accept: Bool) throws {
        guard let lease else { throw MailboxFailure.restartRequired }
        let retained = MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                          sequence: key.sequence)
        try lease.resolveRetained(retained, accept: accept)
    }

    func close() throws {
        try lease?.close()
        lease = nil
    }
}
