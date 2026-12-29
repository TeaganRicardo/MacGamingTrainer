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

    var consistent: Bool {
        command == "status" &&
            (managerObservation == .present) == (managerInstance != nil) &&
            (globalObservation == .present) == (globalInstance != nil) &&
            (saveObservation == .present) == hasSaver &&
            hasSaver == (saveSlot != nil) &&
            (!hasSaver || managerObservation == .present) &&
            (currencies == nil || hasSaver)
    }
}

/// A serial Worker owns one authenticated mailbox lease. Connect can install a
/// helper; status never installs it, launches a game or submits a gameplay change.
final class DemonicMahjongSession {
    private let target: DemonicMahjongTarget
    private let journal: RuntimeRecoveryJournal
    private static let unavailable = WorkerFailure("not_ready", "host.backend.error.operationFailed")
    private static let observationFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    private static let restart = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    #if canImport(Darwin)
    private var connected: BackendTarget?
    private var mailbox: CommandMailbox?
    private var residentSeen: ProcessLifetime?
    #endif

    init(target: DemonicMahjongTarget, dataDirectory: URL) {
        self.target = target
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-recovery.json"),
                                         codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1)))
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
            throw WorkerFailure("not_ready", "demonicMahjong.status." + status.rawValue)
        }
        if connected?.lifetime.same(found.lifetime) == true, mailbox != nil {
            return try read(found)
        }
        close()
        let lifetime = found.lifetime
        do { try journal.prepare(lifetime) }
        catch { throw Self.restart }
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
            let session = RuntimeTargetSession<Bool, DemonicMahjongNativeStatus>(journal: journal, desired: false)
            let owner = try session.bind(found)
            let result: MailboxBootstrapResult
            do {
                result = try session.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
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
        guard !ping.tainted, !ping.receiptPending else { throw Self.restart }
        // Without confirmed native readiness there is no lease or scene.
        // A later ordinary lifecycle refresh or Connect can try this listener.
        guard ping.ready else { return (.verified, nil, .observation) }
        try requireTime(5)
        guard target.current(found) else { throw Self.unavailable }
        mailbox = try CommandMailbox(endpoint, wakeConsumer: true)
        connected = found
        return try read(found)
        #else
        throw Self.unavailable
        #endif
    }

    #if canImport(Darwin)
    private func read(_ owner: BackendTarget) throws -> Observation {
        guard let mailbox, target.current(owner), !mailbox.tainted, !mailbox.receiptPending else {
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
            return (.verified, status, .process(Int(owner.lifetime.pid)))
        } catch {
            if mailbox.tainted || !target.current(owner) { close() }
            throw Self.observationFailure
        }
    }
    #endif

    func disconnect() throws {
        #if canImport(Darwin)
        let old = mailbox
        mailbox = nil
        connected = nil
        do { try old?.close() }
        catch { throw Self.observationFailure }
        #endif
    }

    func close() { try? disconnect() }
}
