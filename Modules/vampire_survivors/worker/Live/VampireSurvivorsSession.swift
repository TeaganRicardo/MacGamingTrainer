import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

struct VampireSurvivorsNativeStatus: Decodable {
    struct Profile: Decodable {
        let owner: String
        let isAdventure: Bool
        let coins: Double
        let adventureStars: Double
    }

    struct EquipmentItem: Decodable {
        let instance: String
        let id: String
        let kind: String
        let level: Int
        let maxLevel: Int
    }

    struct Run: Decodable {
        let owner: String
        let health: Double
        let maxHealth: Double
        let level: Int
        let xp: Double
        let stageTime: Int
        let runCoins: Double
        let kills: Int
        let revivals: Int
        let rerolls: Int
        let skips: Int
        let banishes: Int
        let maxWeaponSlots: Int
        let maxPassiveSlots: Int
        let might: Double
        let area: Double
        let projectileSpeed: Double
        let duration: Double
        let amount: Int
        let cooldown: Double
        let armor: Double
        let recovery: Double
        let moveSpeed: Double
        let magnet: Double
        let luck: Double
        let growth: Double
        let greed: Double
        let curse: Double
        let charm: Int
        let defang: Double
        let forcedLevelUpItem: String?
        let equipment: [EquipmentItem]
    }

    let command: String
    let runtimeReady: Bool
    let isOnline: Bool?
    let isPaused: Bool?
    let speedAvailable: Bool?
    let speed: Double?
    let profile: Profile?
    let run: Run?
    let toggles: [String: Bool]?
    let multipliers: [String: Int]?

    var consistent: Bool {
        command == "status"
            && (profile.map { Self.validOwner($0.owner) } ?? true)
            && (run.map { Self.validOwner($0.owner) } ?? true)
    }

    static func validOwner(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }
}

struct VampireSurvivorsNativeReceipt: Decodable {
    let command: String
    let confirmed: Bool
    let status: VampireSurvivorsNativeStatus?
}

struct VampireSurvivorsMutation {
    struct Receipt {
        let status: VampireSurvivorsNativeStatus
        let proof: [String: Any]
    }

    let method: String
    let packet: Data
    let proofContext: Data
    let definiteRefusals: [Int32: WorkerFailure]
    let admits: (VampireSurvivorsNativeStatus) -> Bool
    let decode: (Data) -> Receipt?
    var persistentSpeedTarget: Int? = nil
    var packetTimeout: TimeInterval = 2.0
}

/// Serial Worker session owning one authenticated mailbox lease to Vampire Survivors.
/// `status` never attaches, installs hooks, or writes to the game.
final class VampireSurvivorsSession {
    typealias Observation = (VampireSurvivorsTarget.Status, VampireSurvivorsNativeStatus?, BackendTargetScope)

    private let target: VampireSurvivorsTarget
    private let journal: RuntimeRecoveryJournal
    private let runtime: RuntimeTargetSession<VampireSurvivorsSettings, VampireSurvivorsNativeStatus>
    private var explicitSettingsKeys: Set<VampireSurvivorsSettings.Key> = []
    private var attemptedSettings: [VampireSurvivorsSettings.Key: Data] = [:]
    private(set) var refusalObservation: Observation?

    private static let unavailable = WorkerFailure("not_ready", "host.backend.error.operationFailed")
    private static let observationFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    private static let restart = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")

    #if canImport(Darwin)
    private var connected: BackendTarget?
    private var mailbox: CommandMailbox?
    private var residentSeen: ProcessLifetime?
    private var freshObservation = false
    #endif

    init(target: VampireSurvivorsTarget, dataDirectory: URL) {
        self.target = target
        let journal = RuntimeRecoveryJournal(
            path: dataDirectory.appendingPathComponent("runtime-recovery.json"),
            codec: VampireSurvivorsRecoveryJournal.format
        )
        self.journal = journal
        runtime = RuntimeTargetSession(journal: journal, desired: VampireSurvivorsSettings())
    }

    func resetErrorObservation() { refusalObservation = nil }

    var desiredSettings: VampireSurvivorsSettings { runtime.desired }
    var pendingSettings: Bool { runtime.pending }

    var mutationReady: Bool {
        #if canImport(Darwin)
        return freshObservation && runtime.ready
        #else
        return false
        #endif
    }

    func hasRestorableSettings(_ status: VampireSurvivorsNativeStatus?) -> Bool {
        guard pendingSettings, mutationReady, let status else { return false }
        guard let plan = try? runtime.desired.restorationPlan(status: status) else { return false }
        return plan.contains { attemptedSettings[$0.0.key] != $0.1.packet }
    }

    func status() throws -> Observation {
        #if canImport(Darwin)
        if let connected, mailbox != nil {
            guard target.current(connected) else { close(); return (.unknown, nil, .observation) }
            return try read(connected)
        }
        #endif
        return (try target.discover().0, nil, .observation)
    }

    func connect(until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin) && arch(arm64)
        let discovery: (VampireSurvivorsTarget.Status, BackendTarget?)
        do { discovery = try target.discover() }
        catch { close(); throw error }
        let (status, found) = discovery
        guard let found else {
            close()
            throw WorkerFailure("not_ready", "vampireSurvivors.status." + status.rawValue)
        }
        if connected?.lifetime.same(found.lifetime) == true, mailbox != nil {
            return try read(found)
        }
        close()
        let lifetime = found.lifetime
        let owner: RuntimeTargetSession<VampireSurvivorsSettings, VampireSurvivorsNativeStatus>.Binding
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
            .appendingPathComponent("native/libMGTVampireSurvivors.dylib")
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "vampiresurvivors", game: target.uuid,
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
                throw WorkerFailure("attach_denied", "vampireSurvivors.status.signatureRequired")
            }
            try requireTime(8)
            let result: MailboxBootstrapResult
            do {
                result = try runtime.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
                    socketPath: endpoint.path, deadline: deadline - .seconds(8),
                    definiteRefusals: ["incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost"],
                    current: { self.target.current(found) ? lifetime : nil },
                    dispatch: { try VampireSurvivorsDirectBootstrap.handoff($0, target: found) })
            } catch let failure as RecoveryFailure {
                if failure == .unknown { throw Self.restart }
                throw Self.unavailable
            }
            switch result {
            case .notSent: throw Self.unavailable
            case .refused(let code):
                if code == "attach_denied" {
                    throw WorkerFailure(code, "vampireSurvivors.status.signatureRequired")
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
                                  : journal.unresolvedRequestID(for: lifetime)
            if let id {
                return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: id)
            }
            return retained ? Self.restart : nil
        }
        if let failure = try priorReceipt(ping.receiptPending) { throw failure }
        guard ping.ready else { return (.verified, nil, .observation) }
        try requireTime(5)
        guard target.current(found) else { throw Self.unavailable }
        let candidate = try CommandMailbox(endpoint, wakeConsumer: true)
        if candidate.receiptPending {
            let failure = try priorReceipt(true) ?? Self.restart
            try candidate.close()
            throw failure
        }
        if let unresolved = try journal.unresolvedRequestID(for: lifetime) {
            try candidate.close()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: unresolved)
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
    private func updateObservation(_ status: VampireSurvivorsNativeStatus,
                                   binding: RuntimeTargetSession<VampireSurvivorsSettings, VampireSurvivorsNativeStatus>.Binding) {
        freshObservation = false
        do {
            try runtime.observe(status, for: binding, verifiedReady: status.runtimeReady)
            freshObservation = true
            if !runtime.pending && !runtime.desired.isSatisfied(status: status) {
                runtime.stage(runtime.desired)
            }
            if let plan = try? runtime.desired.restorationPlan(status: status) {
                let actionable = Set(plan.map { $0.0.key })
                attemptedSettings = attemptedSettings.filter { actionable.contains($0.key) }
            }
        } catch {}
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
            let status = try? JSONDecoder().decode(VampireSurvivorsNativeStatus.self, from: Data(reply.text.utf8))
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

    private func refreshAfterRefusal(until deadline: ContinuousClock.Instant) {
        guard let owner = connected, let mailbox, !mailbox.tainted, !mailbox.receiptPending,
              target.current(owner) else { return }
        freshObservation = false
        if ContinuousClock.now.advanced(by: .seconds(2)) < deadline, let actual = try? read(owner) {
            refusalObservation = actual
        } else if target.current(owner) {
            refusalObservation = (.verified, nil, .observation)
        }
    }
    #endif

    func mutate(_ mutation: VampireSurvivorsMutation, requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        let packetTimeout = mutation.packetTimeout
        guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline else { throw Self.unavailable }
        guard let owner = connected, let mailbox, let binding = runtime.binding,
              mutationReady, let previous = runtime.observed, mutation.admits(previous),
              target.current(owner), !mailbox.tainted, !mailbox.receiptPending else {
            refreshAfterRefusal(until: deadline)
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
            guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline,
                  target.current(owner) else { throw Self.unavailable }
            reply = try mailbox.execute(timeout: packetTimeout, classifyError: { code, reason in
                if code == -10 { return .refusal(WorkerFailure.invalid("Invalid native operation")) }
                if let refusal = mutation.definiteRefusals[code] { return .refusal(refusal) }
                if code == -20 { return .refusal(Self.unavailable) }
                return .unknown(reason)
            }, packet: { _ in mutation.packet })
        } catch let terminal as MailboxUnconfirmed {
            throw terminalUnconfirmed(terminal.ticket)
        } catch {
            let refusal: WorkerFailure
            switch error {
            case let failure as WorkerFailure where !failure.outcomeUnknown: refusal = failure
            case MailboxFailure.notStarted, MailboxFailure.notSent,
                 MailboxFailure.rejected, MailboxFailure.invalidRequest: refusal = Self.unavailable
            case MailboxFailure.restartRequired, MailboxFailure.unacknowledged: refusal = Self.observationFailure
            default: throw uncertain()
            }
            do { try runtime.withdrawOnline(reservation, for: binding) }
            catch { throw uncertain() }
            if mailbox.tainted || mailbox.receiptPending || !target.current(owner) { close() }
            else { refreshAfterRefusal(until: deadline) }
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

    func setPreference(_ delta: VampireSurvivorsSettings.Delta, requestID: String,
                       until deadline: ContinuousClock.Instant) throws -> Observation {
        explicitSettingsKeys.insert(delta.key)
        attemptedSettings.removeValue(forKey: delta.key)
        let next = runtime.desired.applying(delta)
        #if canImport(Darwin)
        if connected != nil, mailbox != nil, mutationReady {
            let mutation = try VampireSurvivorsSettings.nativeMutation(for: delta)
            if let observed = runtime.observed, mutation.admits(observed) {
                runtime.stage(next)
                return try mutate(mutation, requestID: requestID, until: deadline)
            }
        }
        #endif
        runtime.stage(next)
        return (target.independentStatus(), nil, .independent)
    }

    func applyPendingSettings(after observation: Observation, requestID: String,
                              until deadline: ContinuousClock.Instant) throws -> Observation {
        var current = observation
        #if canImport(Darwin)
        var step = 0
        while mutationReady, let status = current.1, status.runtimeReady {
            let plan = try runtime.desired.restorationPlan(status: status)
            guard let next = plan.first(where: { attemptedSettings[$0.0.key] != $0.1.packet }) else { break }
            attemptedSettings[next.0.key] = next.1.packet
            step += 1
            do {
                current = try mutate(next.1, requestID: "\(requestID):restore:\(step)", until: deadline)
            } catch let failure as WorkerFailure where !failure.outcomeUnknown {
                if let refreshed = refusalObservation { current = refreshed }
                else { break }
            }
        }
        #endif
        return current
    }

    func applyLoadedProfile(_ settings: VampireSurvivorsSettings, requestID: String,
                            until deadline: ContinuousClock.Instant) throws -> Observation {
        explicitSettingsKeys.formUnion(VampireSurvivorsSettings.Key.allCases)
        attemptedSettings.removeAll()
        runtime.stage(settings)
        #if canImport(Darwin)
        if let owner = connected, mailbox != nil, mutationReady, let status = runtime.observed {
            return try applyPendingSettings(after: (.verified, status, .process(Int(owner.lifetime.pid))),
                                            requestID: requestID, until: deadline)
        }
        #endif
        return (target.independentStatus(), nil, .independent)
    }

    func disableAll(requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        explicitSettingsKeys.formUnion(VampireSurvivorsSettings.Key.allCases)
        attemptedSettings.removeAll()
        runtime.stage(VampireSurvivorsSettings())
        #if canImport(Darwin)
        if connected != nil, mailbox != nil, mutationReady {
            let clear = Self.clearEffectsMutation()
            return try mutate(clear, requestID: requestID, until: deadline)
        }
        #endif
        return (target.independentStatus(), nil, .independent)
    }

    func disconnect(requestID: String, until deadline: ContinuousClock.Instant,
                    resetDesired: Bool) throws -> BackendTargetScope {
        if resetDesired {
            explicitSettingsKeys.formUnion(VampireSurvivorsSettings.Key.allCases)
            attemptedSettings.removeAll()
            runtime.stage(VampireSurvivorsSettings())
        }
        #if canImport(Darwin)
        let pid = connected.map { Int($0.lifetime.pid) }
        defer { close() }
        if connected != nil, mailbox != nil, mutationReady {
            let clear = Self.clearEffectsMutation()
            _ = try? mutate(clear, requestID: requestID, until: deadline)
        }
        return pid.map { .process($0) } ?? .independent
        #else
        return .independent
        #endif
    }

    func localCleanup(resetDesired: Bool) -> Observation {
        close()
        if resetDesired {
            explicitSettingsKeys.formUnion(VampireSurvivorsSettings.Key.allCases)
            attemptedSettings.removeAll()
            runtime.stage(VampireSurvivorsSettings())
        }
        return (target.independentStatus(), nil, .independent)
    }

    func restoreSettings(_ fields: BackendFields) throws -> Observation {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil else {
            throw WorkerFailure.invalid("Cannot restore settings into a live lease.")
        }
        #endif
        runtime.stage(try VampireSurvivorsSettings(fields: fields))
        attemptedSettings.removeAll()
        return (target.independentStatus(), nil, .independent)
    }

    func recoverOutcome(requestID: String) throws -> Bool {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil, runtime.binding == nil,
              let found = try target.discover().1 else { return false }
        let helper = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("native/libMGTVampireSurvivors.dylib")
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "vampiresurvivors", game: target.uuid,
                                                      helperFile: helper, cpu: CPU_TYPE_ARM64)
        func expected(_ row: RecoveryDocument.Entry) -> VampireSurvivorsMutation? {
            guard let context = row.ownedMailbox?.proofContext else { return nil }
            if row.method == "clear_effects" { return Self.clearEffectsMutation() }
            if let m = VampireSurvivorsSettings.recoveryMutation(method: row.method, context: context) {
                return m
            }
            return VampireSurvivorsProjection.recoveryMutation(method: row.method, context: context)
        }
        guard let row = try journal.ownedMailboxRow(found.lifetime, requestID: requestID),
              expected(row) != nil else { return false }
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

    func close() {
        #if canImport(Darwin)
        freshObservation = false
        try? mailbox?.close()
        mailbox = nil
        connected = nil
        runtime.detach()
        #endif
    }

    static func clearEffectsMutation() -> VampireSurvivorsMutation {
        VampireSurvivorsMutation(
            method: "clear_effects",
            packet: Data("clear_effects".utf8),
            proofContext: Data("clear_effects".utf8),
            definiteRefusals: [:],
            admits: { $0.runtimeReady },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(VampireSurvivorsNativeReceipt.self, from: data),
                      receipt.confirmed, let status = receipt.status, status.consistent else { return nil }
                return .init(status: status, proof: ["command": "clear_effects"])
            },
            persistentSpeedTarget: 100
        )
    }
}
