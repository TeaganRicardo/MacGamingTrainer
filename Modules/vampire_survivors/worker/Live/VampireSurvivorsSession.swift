import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

/// A serial Worker owns one authenticated mailbox lease. Connect can install a
/// helper; status never installs it, launches a game or submits a gameplay change.
final class VampireSurvivorsSession {
    static let bootstrap = SocketDirectBootstrap(library: "libMGTVampireSurvivors.dylib")
    private let target: VampireSurvivorsTarget
    private let journal: RuntimeRecoveryJournal
    private let runtime: RuntimeTargetSession<VampireSurvivorsSettings, VampireSurvivorsNativeStatus>
    private var explicitSettingsKeys: Set<VampireSurvivorsSettings.Key> = []
    // A setting the game refused is not sent again until it becomes available
    // anew or the player chooses again.
    private var attemptedSettings: [VampireSurvivorsSettings.Key: Int] = [:]
    private(set) var refusalObservation: Observation?

    func resetErrorObservation() { refusalObservation = nil }
    private static let unavailable = WorkerFailure("not_ready", "host.backend.error.operationFailed")
    private static let observationFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    private static let restart = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    #if canImport(Darwin)
    private var connected: BackendTarget?
    private var mailbox: CommandMailbox?
    private var residentSeen: ProcessLifetime?
    private var freshObservation = false
    private var effectsMayBeHeld = false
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

    var desiredSettings: VampireSurvivorsSettings { runtime.desired }
    var pendingSettings: Bool { runtime.pending }

    func hasRestorableSettings(_ status: VampireSurvivorsNativeStatus?) -> Bool {
        guard pendingSettings, mutationReady, let status else { return false }
        return runtime.desired.restorationPlan(status: status).contains { attemptedSettings[$0.key] != $0.points }
    }

    var mutationReady: Bool {
        #if canImport(Darwin)
        return freshObservation && runtime.ready
        #else
        return false
        #endif
    }

    typealias Observation = (VampireSurvivorsTarget.Status, VampireSurvivorsNativeStatus?, BackendTargetScope)

    func passiveObservation() -> Observation {
        #if canImport(Darwin)
        if let connected, let mailbox, !mailbox.tainted, !mailbox.receiptPending, target.current(connected) {
            return (.verified, runtime.observed, .process(Int(connected.lifetime.pid)))
        }
        #endif
        return (target.independentStatus(), nil, .independent)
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

        let endpoint = try MailboxEndpoint.forTarget(found, tag: "vampiresurvivors", game: target.uuid,
                                                      helperFile: Self.bootstrap.helper, cpu: CPU_TYPE_ARM64)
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
            // Reserve a fresh authenticated rendezvous and first read before
            // allowing the helper to start. No retry or alternate attach route.
            try requireTime(8)
            let result: MailboxBootstrapResult
            do {
                result = try runtime.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
                    socketPath: endpoint.path, deadline: deadline - .seconds(8),
                    definiteRefusals: ["incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost"],
                    current: { self.target.current(found) ? lifetime : nil },
                    dispatch: { try Self.bootstrap.handoff($0, target: found) })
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
        // Installation is the first point where a dead producer's terminal
        // receipt is conclusively absent. An unmatched physical reservation
        // is still unresolved, not a silent connected-but-never-writable UI.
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
    private func updateObservation(_ status: VampireSurvivorsNativeStatus, binding: RuntimeTargetSession<VampireSurvivorsSettings, VampireSurvivorsNativeStatus>.Binding) {
        freshObservation = false
        do {
            try runtime.observe(status, for: binding, verifiedReady: status.runtimeReady)
            freshObservation = true
            // The game library drops its effects when a lease ends. The saved
            // setting stays pending, and Core requests Connect to apply it.
            if !runtime.pending && !runtime.desired.isSatisfied(status: status) {
                runtime.stage(runtime.desired)
            }
            // Once a refused setting becomes unavailable or satisfied, its next
            // chance is a new one, not an idle retry.
            let actionable = Set(runtime.desired.restorationPlan(status: status).map(\.key))
            attemptedSettings = attemptedSettings.filter { actionable.contains($0.key) }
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
    #endif

    #if canImport(Darwin)
    /// A known refusal has no mutation to replay. While the same healthy
    /// lease still owns the route, refresh its actual readings once so an
    /// unrelated command does not depend on the player manually refreshing.
    private func refreshAfterRefusal(until deadline: ContinuousClock.Instant) {
        guard let owner = connected, let mailbox, !mailbox.tainted, !mailbox.receiptPending,
              target.current(owner) else { return }
        freshObservation = false
        if ContinuousClock.now.advanced(by: .seconds(2)) < deadline,
           let actual = try? read(owner) {
            refusalObservation = actual
        } else if target.current(owner) {
            // No current native observation: the report must not present old
            // effective readings as fresh just because bindings were withheld.
            refusalObservation = (.verified, nil, .observation)
        }
    }
    #endif

    func mutate(_ request: VampireSurvivorsRequest, requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        let mutation = try request.mutation()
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
        let previouslyHeld = effectsMayBeHeld
        let reply: MailboxCommandReply
        do {
            // The durable reservation precedes publish; a late Host request
            // or replaced process here is proven not sent and withdrawn.
            guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline,
                  target.current(owner) else { throw Self.unavailable }
            effectsMayBeHeld = true
            reply = try mailbox.execute(timeout: packetTimeout, classifyError: { code, reason in
                if code == -10 { return .refusal(WorkerFailure.invalid("Invalid native operation")) }
                if code == -20 { return .refusal(mutation.refusal) }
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
            // Known pre-execution refusals persist as settledRefusal under
            // retainAcknowledged so a replacement Worker can release the Host.
            do { try runtime.withdrawOnline(reservation, for: binding) }
            catch { throw uncertain() }
            effectsMayBeHeld = previouslyHeld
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

    /// A fresh Worker asks only the already-resident helper to settle the
    /// exact durable mutation receipt. It never publishes the action again.
    func recoverOutcome(requestID: String) throws -> Bool {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil, runtime.binding == nil,
              let found = try target.discover().1 else { return false }
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "vampiresurvivors", game: target.uuid,
                                                      helperFile: Self.bootstrap.helper, cpu: CPU_TYPE_ARM64)
        func expected(_ row: RecoveryDocument.Entry) -> VampireSurvivorsRequest? {
            row.ownedMailbox?.proofContext.flatMap { VampireSurvivorsRequest.recovered(method: row.method, context: $0) }
        }
        guard let row = try journal.ownedMailboxRow(found.lifetime, requestID: requestID),
              let request = expected(row) else { return false }
        let settled = try journal.recoverOutcome(found.lifetime, requestID: requestID, acquire: { _ in
            guard self.target.current(found) else { return nil }
            return try endpoint.recoveryLease()
        }, mayReleaseUnconfirmed: { row, receipt in
            self.target.current(found) && expected(row) != nil && (receipt.status == 0 || receipt.status == -21)
        }, prove: { row, receipt in
            guard self.target.current(found), let mutation = try? expected(row)?.mutation(),
                  let decoded = mutation.decode(receipt.bytes), decoded.status.consistent else { return nil }
            return decoded.proof
        })
        if settled && target.current(found) {
            // The recovered choice is saved intent, not a current reading. A
            // newer explicit choice wins.
            var desired = runtime.desired
            for key in VampireSurvivorsSettings.Key.allCases where !explicitSettingsKeys.contains(key) {
                if let points = request.preferences?[key.rawValue], key.valid(points) {
                    desired = desired.applying(.init(key: key, points: points))
                }
            }
            if desired != runtime.desired { runtime.stage(desired) }
        }
        return settled
        #else
        return false
        #endif
    }

    private func independentIntent() -> Observation { (target.independentStatus(), nil, .independent) }

    func restoreSettings(_ fields: BackendFields) throws -> Observation {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil else { throw WorkerFailure.invalid("Cannot restore settings into a live lease.") }
        #endif
        runtime.stage(try VampireSurvivorsSettings(fields: fields))
        attemptedSettings.removeAll()
        return independentIntent()
    }

    private func stage(_ settings: VampireSurvivorsSettings, explicit keys: Set<VampireSurvivorsSettings.Key>) {
        runtime.stage(settings)
        explicitSettingsKeys.formUnion(keys)
        for key in keys { attemptedSettings[key] = nil }
        #if canImport(Darwin)
        if let owner = runtime.binding, let native = runtime.observed, mutationReady,
           settings.isSatisfied(status: native) {
            try? runtime.restoreIfReady(owner) { _ in }
        }
        #endif
    }

    private func acceptedPreferenceObservation() -> Observation {
        #if canImport(Darwin)
        if let owner = connected, let observed = runtime.observed,
           freshObservation, target.current(owner) {
            return (.verified, observed, .process(Int(owner.lifetime.pid)))
        }
        #endif
        return independentIntent()
    }

    /// Applies a setting now when the game can take it, and saves it either way.
    func setPreference(_ delta: VampireSurvivorsSettings.Delta, method: String, requestID: String,
                       until deadline: ContinuousClock.Instant) throws -> Observation {
        let next = runtime.desired.applying(delta)
        #if canImport(Darwin)
        if mutationReady, let native = runtime.observed, delta.key.admits(delta.points, native) {
            let result = try mutate(VampireSurvivorsRequest.effect(delta, method: method),
                                    requestID: requestID, until: deadline)
            stage(next, explicit: [delta.key])
            return result
        }
        #endif
        stage(next, explicit: [delta.key])
        return acceptedPreferenceObservation()
    }

    /// Only Connect applies saved settings, all under its own request and one
    /// receipt. What the game cannot take yet stays saved.
    func applyPendingSettings(after observation: Observation, requestID: String,
                              until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        guard runtime.pending, mutationReady, let owner = runtime.binding,
              let native = observation.1, native.runtimeReady else { return observation }
        let desired = runtime.desired
        let plan = desired.restorationPlan(status: native).filter { attemptedSettings[$0.key] != $0.points }
        if desired.isSatisfied(status: native) {
            try runtime.restoreIfReady(owner) { _ in }
            return observation
        }
        guard let request = VampireSurvivorsRequest.restore(plan),
              ContinuousClock.now.advanced(by: .seconds(try request.mutation().packetTimeout)) < deadline else {
            return observation
        }
        for delta in plan { attemptedSettings[delta.key] = delta.points }
        let result = try mutate(request, requestID: requestID, until: deadline)
        if let status = result.1, desired.isSatisfied(status: status) {
            try runtime.restoreIfReady(owner) { _ in }
        }
        return result
        #else
        return observation
        #endif
    }

    /// A loaded preset replaces every setting. When live it uses the same single
    /// receipt as Connect.
    func loadPreferences(_ settings: VampireSurvivorsSettings, requestID: String,
                         until deadline: ContinuousClock.Instant) throws -> Observation {
        let all = Set(VampireSurvivorsSettings.Key.allCases)
        #if canImport(Darwin)
        if mutationReady, let owner = connected, let native = runtime.observed, target.current(owner) {
            let plan = settings.restorationPlan(status: native)
            if let request = VampireSurvivorsRequest.restore(plan, preferences: settings) {
                let result = try mutate(request, requestID: requestID, until: deadline)
                stage(settings, explicit: all)
                let remaining = result.1.map { settings.restorationPlan(status: $0) } ?? []
                for delta in plan where remaining.contains(delta) { attemptedSettings[delta.key] = delta.points }
                return result
            }
        }
        #endif
        stage(settings, explicit: all)
        return acceptedPreferenceObservation()
    }

    private func clearEffects(requestID: String, until deadline: ContinuousClock.Instant,
                              resetDesired: Bool) throws -> Observation {
        #if canImport(Darwin)
        let result = try mutate(VampireSurvivorsRequest.clear(resettingPreferences: resetDesired),
                                requestID: requestID, until: deadline)
        effectsMayBeHeld = false
        return result
        #else
        return try status()
        #endif
    }

    func disableAll(requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        stage(VampireSurvivorsSettings(), explicit: Set(VampireSurvivorsSettings.Key.allCases))
        #if canImport(Darwin)
        if connected != nil {
            let result = try clearEffects(requestID: requestID, until: deadline, resetDesired: true)
            if let owner = runtime.binding {
                try runtime.restoreIfReady(owner) { _ in }
            }
            return result
        }
        #endif
        return independentIntent()
    }

    func disconnect(requestID: String, until deadline: ContinuousClock.Instant, resetDesired: Bool) throws -> BackendTargetScope {
        if resetDesired {
            stage(VampireSurvivorsSettings(), explicit: Set(VampireSurvivorsSettings.Key.allCases))
        }
        #if canImport(Darwin)
        let scope: BackendTargetScope = connected.map { .process(Int($0.lifetime.pid)) } ?? .independent
        // A normal disconnect confirms that every effect ended. Losing the lease
        // ends them too, so a local release works even without that proof.
        if effectsMayBeHeld || runtime.observed.map({ !VampireSurvivorsSettings().isSatisfied(status: $0) }) == true {
            do { _ = try clearEffects(requestID: requestID, until: deadline, resetDesired: resetDesired) }
            catch { close(); throw error }
        }
        try release()
        return scope
        #else
        try release()
        return .independent
        #endif
    }

    private func release() throws {
        #if canImport(Darwin)
        let old = mailbox
        attemptedSettings.removeAll()
        refusalObservation = nil
        mailbox = nil
        connected = nil
        freshObservation = false
        effectsMayBeHeld = false
        runtime.detach()
        do { try old?.close() }
        catch { throw Self.observationFailure }
        #endif
    }

    func localCleanup(resetDesired: Bool) -> Observation {
        if resetDesired {
            stage(VampireSurvivorsSettings(), explicit: Set(VampireSurvivorsSettings.Key.allCases))
        }
        close()
        return independentIntent()
    }

    func close() { try? release() }
}
