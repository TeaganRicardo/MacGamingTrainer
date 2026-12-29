import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

/// Exact, read-only native status from the installed mailbox lease. No value
/// controls become available until their own game owners and semantics are proved.
struct DemonicMahjongNativeStatus: Decodable {
    enum OwnerObservation: String, Decodable { case present, absent, unknown }

    let command: String
    let runtimeReady: Bool
    let managerObservation: OwnerObservation
    let globalObservation: OwnerObservation
    let saveObservation: OwnerObservation
    let managerInstance: Int32?
    let globalInstance: Int32?
    let saveSlot: Int32?
    let hasSaver: Bool
    let currencies: [String: Int32]?
    let profileOwner: String?
    let currencyWritable: Bool
    let match: DemonicMahjongMatch.Status?
    let inventory: DemonicMahjongInventory.Status?

    var consistent: Bool {
        command == "status" &&
            (managerObservation == .present) == (managerInstance != nil) &&
            (globalObservation == .present) == (globalInstance != nil) &&
            (saveObservation == .present) == hasSaver &&
            hasSaver == (saveSlot != nil) &&
            (!hasSaver || managerObservation == .present) &&
            (currencies == nil || hasSaver) &&
            (profileOwner.map { hasSaver && currencies != nil && DemonicMahjongProgression.validToken($0) } ?? true) &&
            (!currencyWritable || profileOwner != nil) &&
            (match?.consistent ?? true) &&
            (inventory?.consistent ?? true)
    }
}

/// One feature supplies its exact owner/operand admission and business receipt
/// proof. The session owns publication, failure classification and journal ACK.
struct DemonicMahjongMutation {
    struct Receipt {
        let status: DemonicMahjongNativeStatus
        let proof: [String: Any]
    }

    let method: String
    let packet: Data
    let proofContext: Data
    let definiteRefusals: [Int32: WorkerFailure]
    let admits: (DemonicMahjongNativeStatus) -> Bool
    let decode: (Data) -> Receipt?
}

/// A serial Worker owns one authenticated mailbox lease. Connect can install a
/// helper; status never installs it, launches a game or submits a gameplay change.
final class DemonicMahjongSession {
    private let target: DemonicMahjongTarget
    private let journal: RuntimeRecoveryJournal
    private let runtime: RuntimeTargetSession<Bool, DemonicMahjongNativeStatus>
    private static let unavailable = WorkerFailure("not_ready", "host.backend.error.operationFailed")
    private static let observationFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    private static let restart = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    #if canImport(Darwin)
    private var connected: BackendTarget?
    private var mailbox: CommandMailbox?
    private var residentSeen: ProcessLifetime?
    private var freshObservation = false
    #endif

    init(target: DemonicMahjongTarget, dataDirectory: URL) {
        self.target = target
        let journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-recovery.json"),
                                             codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1)))
        self.journal = journal
        runtime = RuntimeTargetSession(journal: journal, desired: false)
    }

    var mutationReady: Bool {
        #if canImport(Darwin)
        return freshObservation && runtime.ready
        #else
        return false
        #endif
    }

    typealias Observation = (DemonicMahjongTarget.Status, DemonicMahjongNativeStatus?, BackendTargetScope)

    func status() throws -> Observation {
        #if canImport(Darwin)
        if let connected, mailbox != nil {
            guard target.current(connected) else { close(); return (.unknown, nil, .observation) }
            return try read(connected)
        }
        #endif
        return (target.discover().0, nil, .observation)
    }

    func connect(until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin) && arch(arm64)
        let (status, found) = target.discover()
        guard let found else {
            close()
            throw WorkerFailure("not_ready", "demonicMahjong.status." + status.rawValue)
        }
        if connected?.lifetime.same(found.lifetime) == true, mailbox != nil {
            return try read(found)
        }
        close()
        let lifetime = found.lifetime
        let owner: RuntimeTargetSession<Bool, DemonicMahjongNativeStatus>.Binding
        do { owner = try runtime.bind(found) }
        catch { throw Self.restart }
        var installed = false
        defer {
            if !installed {
                freshObservation = false
                runtime.detach()
            }
        }
        if let seen = residentSeen, lifetime.replaces(seen) { residentSeen = nil }

        let helper = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("native/libMGTDemonicMahjong.dylib")
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "mahjong", game: target.uuid,
                                                      helperFile: helper, cpu: CPU_TYPE_ARM64)
        func requireTime(_ seconds: TimeInterval) throws {
            guard ContinuousClock.now.advanced(by: .seconds(seconds)) < deadline else { throw Self.unavailable }
        }
        try requireTime(MailboxEndpoint.exchangeSeconds)
        var ping = try endpoint.ping()
        if ping != nil { residentSeen = lifetime }
        else {
            guard residentSeen?.same(lifetime) != true else { throw Self.observationFailure }
            guard target.current(found), Arm64MachBootstrap.isEligible(lifetime.pid), target.current(found) else {
                throw WorkerFailure("attach_denied", "demonicMahjong.status.signatureRequired")
            }
            // Reserve a fresh authenticated rendezvous and first read before
            // allowing the helper to start. No retry or alternate attach route.
            try requireTime(8)
            let result: MailboxBootstrapResult
            do {
                result = try runtime.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
                    socketPath: endpoint.path, deadline: deadline - .seconds(8),
                    definiteRefusals: ["incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost"],
                    current: { self.target.current(found) ? lifetime : nil },
                    dispatch: { try MahjongDirectBootstrap.handoff($0, target: found) })
            } catch let failure as RecoveryFailure {
                if failure == .unknown { throw Self.restart }
                throw Self.unavailable
            }
            switch result {
            case .notSent: throw Self.unavailable
            case .refused(let code):
                if code == "attach_denied" {
                    throw WorkerFailure(code, "demonicMahjong.status.signatureRequired")
                }
                throw Self.unavailable
            case .unknown:
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            case .released: residentSeen = lifetime
            }
            try requireTime(MailboxEndpoint.exchangeSeconds)
            ping = try endpoint.ping()
        }

        guard let ping else { throw Self.observationFailure }
        if ping.tainted { throw Self.restart }
        func priorReceipt(_ retained: Bool) throws -> WorkerFailure? {
            let id = try retained ? journal.recoveryRequestID(for: lifetime)
                                  : journal.confirmedRecoveryRequestID(for: lifetime)
            if let id {
                return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: id)
            }
            return retained ? Self.restart : nil
        }
        if let failure = try priorReceipt(ping.receiptPending) { throw failure }
        // Without confirmed native readiness there is no lease or scene.
        // A later ordinary lifecycle refresh or Connect can try this listener.
        guard ping.ready else { return (.verified, nil, .observation) }
        try requireTime(5)
        guard target.current(found) else { throw Self.unavailable }
        let candidate = try CommandMailbox(endpoint, wakeConsumer: true)
        // A dead producer's terminal receipt can be discovered only while
        // installing this replacement slot, after an initially clear ping.
        if candidate.receiptPending {
            let failure = try priorReceipt(true) ?? Self.restart
            try candidate.close()
            throw failure
        }
        mailbox = candidate
        connected = found
        installed = true
        return try read(found)
        #else
        throw Self.unavailable
        #endif
    }

    #if canImport(Darwin)
    private func updateObservation(_ status: DemonicMahjongNativeStatus, binding: RuntimeTargetSession<Bool, DemonicMahjongNativeStatus>.Binding) {
        freshObservation = false
        do {
            try runtime.observe(status, for: binding, verifiedReady: status.runtimeReady)
            freshObservation = true
        } catch {
            // A valid read is still an observation if its separate mutation
            // journal is unavailable. Do not grant a write from that read.
        }
    }

    private func read(_ owner: BackendTarget) throws -> Observation {
        freshObservation = false
        guard let mailbox, let binding = runtime.binding, binding.lifetime.same(owner.lifetime),
              target.current(owner), !mailbox.tainted, !mailbox.receiptPending else {
            close()
            throw Self.observationFailure
        }
        do {
            let reply = try mailbox.execute("status", timeout: 2) { _, _ in .refusal(Self.observationFailure) }
            // The request has no gameplay mutation. A valid terminal envelope
            // can be released even when the typed observation is unavailable.
            let status = try? JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: Data(reply.text.utf8))
            try mailbox.acknowledge(reply.ticket)
            guard target.current(owner) else { close(); throw Self.observationFailure }
            guard let status, status.consistent else { throw Self.observationFailure }
            updateObservation(status, binding: binding)
            return (.verified, status, .process(Int(owner.lifetime.pid)))
        } catch {
            if mailbox.tainted || !target.current(owner) { close() }
            throw Self.observationFailure
        }
    }
    #endif

    func mutate(_ mutation: DemonicMahjongMutation, requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        let packetTimeout: TimeInterval = 2
        guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline else { throw Self.unavailable }
        guard let owner = connected, let mailbox, let binding = runtime.binding,
              mutationReady, let previous = runtime.observed, mutation.admits(previous),
              target.current(owner), !mailbox.tainted, !mailbox.receiptPending else {
            throw WorkerFailure("stale_action", "host.backend.error.observationUnavailable")
        }
        freshObservation = false
        let next = mailbox.nextReceiptKey
        guard let key = OwnedMailboxReceiptKey(generationHigh: next.generationHigh, generationLow: next.generationLow,
            sequence: next.sequence, requestID: requestID, proofContext: mutation.proofContext) else {
            throw WorkerFailure.invalid("Invalid mutation receipt identity")
        }
        let reservation: OnlineMailboxTransaction
        do {
            reservation = try runtime.beginOnline(binding, method: mutation.method, requestID: requestID, receiptKey: key)
        } catch let failure as RecoveryFailure {
            if failure == .unknown || failure == .confirmed { throw Self.restart }
            throw Self.unavailable
        }

        let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        func uncertain() -> WorkerFailure {
            mailbox.poison()
            close()
            return unknown
        }
        func acknowledge(_ ticket: MailboxTicket) throws {
            guard target.current(owner) else { throw RecoveryFailure.lifetime }
            try mailbox.acknowledge(ticket)
        }
        func terminalUnconfirmed(_ ticket: MailboxTicket) -> WorkerFailure {
            guard target.current(owner) else { return uncertain() }
            do {
                try runtime.settleOnline(reservation, for: binding, receipt: .unconfirmed(nil)) {
                    try acknowledge(ticket)
                }
            } catch {
                close()
                return reservation.recordedUnconfirmed ? unknown.asCompletedUnconfirmed : unknown
            }
            return unknown.asCompletedUnconfirmed
        }
        let reply: MailboxCommandReply
        do {
            // The durable reservation precedes publish; a late Host request
            // or replaced process here is proven not sent and withdrawn.
            guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline,
                  target.current(owner) else { throw Self.unavailable }
            reply = try mailbox.execute(timeout: packetTimeout, classifyError: { code, reason in
                if code == -10 { return .refusal(WorkerFailure.invalid("Invalid native operation")) }
                if let refusal = mutation.definiteRefusals[code] { return .refusal(refusal) }
                return .unknown(reason)
            }, packet: { _ in mutation.packet })
        } catch let terminal as MailboxUnconfirmed {
            throw terminalUnconfirmed(terminal.ticket)
        } catch {
            let refusal: WorkerFailure
            switch error {
            case let failure as WorkerFailure where !failure.outcomeUnknown:
                refusal = failure
            case MailboxFailure.notStarted, MailboxFailure.notSent,
                 MailboxFailure.rejected, MailboxFailure.invalidRequest:
                refusal = Self.unavailable
            case MailboxFailure.restartRequired, MailboxFailure.unacknowledged:
                refusal = Self.observationFailure
            default:
                throw uncertain()
            }
            do { try runtime.withdrawOnline(reservation, for: binding) }
            catch { throw uncertain() }
            if mailbox.tainted || mailbox.receiptPending || !target.current(owner) { close() }
            throw refusal
        }
        guard target.current(owner) else { throw uncertain() }
        guard let receipt = mutation.decode(Data(reply.text.utf8)), receipt.status.consistent else {
            throw terminalUnconfirmed(reply.ticket)
        }
        do {
            try runtime.settleOnline(reservation, for: binding, receipt: .confirmed(receipt.proof)) {
                try acknowledge(reply.ticket)
            }
        } catch { throw uncertain() }
        updateObservation(receipt.status, binding: binding)
        return (.verified, receipt.status, .process(Int(owner.lifetime.pid)))
        #else
        throw Self.unavailable
        #endif
    }

    /// A fresh Worker asks only the already-resident helper to settle the
    /// exact durable mutation receipt. It never publishes the action again.
    func recoverOutcome(requestID: String) throws -> Bool {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil, runtime.binding == nil,
              let found = target.discover().1 else { return false }
        let helper = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("native/libMGTDemonicMahjong.dylib")
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "mahjong", game: target.uuid,
                                                      helperFile: helper, cpu: CPU_TYPE_ARM64)
        func expected(_ row: RecoveryDocument.Entry) -> DemonicMahjongMutation? {
            guard let context = row.ownedMailbox?.proofContext else { return nil }
            if row.method == "set_profile_currency" {
                return DemonicMahjongProgression.CurrencyRequest.recoveryExpectation(context)
            }
            return try? DemonicMahjongMatch.recover(method: row.method, proofContext: context)
        }
        return try journal.recoverOutcome(found.lifetime, requestID: requestID, acquire: { _ in
            guard self.target.current(found) else { return nil }
            return try endpoint.recoveryLease()
        }, mayReleaseUnconfirmed: { row, receipt in
            self.target.current(found) && expected(row) != nil && (receipt.status == 0 || receipt.status == -21)
        }, prove: { row, receipt in
            guard self.target.current(found), let mutation = expected(row),
                  let decoded = mutation.decode(receipt.bytes), decoded.status.consistent else { return nil }
            return decoded.proof
        })
        #else
        return false
        #endif
    }

    func disconnect() throws {
        #if canImport(Darwin)
        let old = mailbox
        mailbox = nil
        connected = nil
        freshObservation = false
        runtime.detach()
        do { try old?.close() }
        catch { throw Self.observationFailure }
        #endif
    }

    func close() { try? disconnect() }
}
