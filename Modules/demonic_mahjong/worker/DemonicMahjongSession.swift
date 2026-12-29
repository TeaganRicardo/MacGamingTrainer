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
    let corpsePoison: DemonicMahjongCorpsePoison.Status?
    let mapVitals: DemonicMahjongMatch.MapVitals?
    let inventory: DemonicMahjongInventory.Status?
    let spiritProgress: DemonicMahjongSpiritProgress.Status?
    let mapRelics: DemonicMahjongMapRelics.Status?
    let mapOfferings: DemonicMahjongMapOfferings.Status?
    let mapSpirits: DemonicMahjongMapSpirits.Status?
    let tiles: DemonicMahjongTiles.Status?
    let nextDraw: DemonicMahjongNextDraw.Status?
    let eventChoice: DemonicMahjongEventChoice.Status?
    let economy: DemonicMahjongEconomy.Status?
    let patterns: DemonicMahjongPatterns.Status?
    let characterCatalog: DemonicMahjongRoleUnlock.Status?
    let collections: DemonicMahjongCollectionDiscovery.Status?
    let roles: [DemonicMahjongRoles.Row]?
    let talents: [DemonicMahjongTalents.Row]?
    let difficulty: DemonicMahjongDifficulty.Status?
    let speed: Double?
    let speedAvailable: Bool?
    let healthGuardAvailable, healthGuardEnabled, healthGuard: Bool?
    let soulGuardAvailable, soulGuardEnabled, soulGuard: Bool?
    let healthGuardOwner, soulGuardOwner: String?
    let drawGuardOwner, winGuardOwner: String?
    let drawGuardAvailable, drawGuardEnabled, drawGuard: Bool?
    let winGuardAvailable, winGuardEnabled, winGuard: Bool?
    let scoreEffectOwner: String?
    let finalScoreAvailable: Bool?
    let finalScorePoints: Int?
    let finalScoreActive: Bool?
    let baseScoreAvailable, baseScoreActive, fanCountAvailable, fanCountActive: Bool?
    let ordinaryScoreAvailable, ordinaryScoreActive, independentScoreAvailable, independentScoreActive: Bool?
    let baseScoreTarget, fanCountTarget, ordinaryScorePoints, independentScorePoints: Int?
    let opponentScoreGuardAvailable, opponentScoreGuardEnabled, opponentScoreGuard: Bool?
    let keepOfferingOwner: String?
    let keepOfferingAvailable, keepOfferingEnabled, keepOffering: Bool?
    let freeMetaOwner: String?
    let freeMetaAvailable, freeMetaEnabled, freeMeta: Bool?
    let goldGuardOwner: String?
    let goldGuardAvailable, goldGuardEnabled, goldGuard: Bool?
    let goldMultiplierOwner: String?
    let goldMultiplierAvailable, goldMultiplierActive: Bool?
    let goldMultiplierPoints: Int?
    let shopOwner: String?
    let shopRefreshCount: Int32?
    let shopRefreshAvailable: Bool?
    let shopStockOwner, shopStockPendingOwner, shopStockPending, shopStockActual, shopStockResult: String?
    let shopStockChoices: [String]?
    let shopStockTerms: [String: String]?
    let shopStockPendingTerm, shopStockActualTerm: String?
    let altarOwner: String?
    let altarRemaining: Int32?
    let altarGuardAvailable, altarGuardEnabled, altarGuard, altarForceAvailable: Bool?
    let oneHealthOwner: String?
    let oneHealthAvailable, oneHealthEnabled, oneHealth: Bool?

    var consistent: Bool {
        command == "status" &&
            (managerObservation == .present) == (managerInstance != nil) &&
            (globalObservation == .present) == (globalInstance != nil) &&
            (saveObservation == .present) == hasSaver &&
            hasSaver == (saveSlot != nil) &&
            (!hasSaver || managerObservation == .present)
    }

    // A race in one optional domain must not erase otherwise valid
    // transport/scene observations or turn unrelated controls unavailable.
    var profileConsistent: Bool {
        (currencies == nil || hasSaver) &&
            (profileOwner.map { hasSaver && currencies != nil && DemonicMahjongProgression.validToken($0) } ?? true) &&
            (!currencyWritable || profileOwner != nil)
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
    var persistentSpeedTarget: Int? = nil
    var packetTimeout: TimeInterval = 2
}

/// A serial Worker owns one authenticated mailbox lease. Connect can install a
/// helper; status never installs it, launches a game or submits a gameplay change.
final class DemonicMahjongSession {
    private let target: DemonicMahjongTarget
    private let journal: RuntimeRecoveryJournal
    private let runtime: RuntimeTargetSession<DemonicMahjongSettings, DemonicMahjongNativeStatus>
    private var explicitSettingsKeys: Set<DemonicMahjongSettings.Key> = []
    // One readiness edge per exact owner/operand. A refused packet is not
    // periodically replayed; a new owner or explicit preference is new work.
    private var attemptedSettings: [DemonicMahjongSettings.Key: Data] = [:]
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
    private var speedMayBeOwned = false
    #endif

    init(target: DemonicMahjongTarget, dataDirectory: URL) {
        self.target = target
        let journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-recovery.json"),
                                             codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1)))
        self.journal = journal
        runtime = RuntimeTargetSession(journal: journal, desired: DemonicMahjongSettings())
    }

    var desiredSettings: DemonicMahjongSettings { runtime.desired }
    var desiredSpeed: Int { runtime.desired.speedPoints }
    var pendingSettings: Bool { runtime.pending }

    func hasRestorableSettings(_ status: DemonicMahjongNativeStatus?) -> Bool {
        guard pendingSettings, mutationReady, let status else { return false }
        guard let plan = try? runtime.desired.restorationPlan(status: status) else { return false }
        return plan.contains { attemptedSettings[$0.0.key] != $0.1.packet }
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
        return (try target.discover().0, nil, .observation)
    }

    func connect(until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin) && arch(arm64)
        let discovery: (DemonicMahjongTarget.Status, BackendTarget?)
        do { discovery = try target.discover() }
        catch { close(); throw error }
        let (status, found) = discovery
        guard let found else {
            close()
            throw WorkerFailure("not_ready", "demonicMahjong.status." + status.rawValue)
        }
        if connected?.lifetime.same(found.lifetime) == true, mailbox != nil {
            return try read(found)
        }
        close()
        let lifetime = found.lifetime
        let owner: RuntimeTargetSession<DemonicMahjongSettings, DemonicMahjongNativeStatus>.Binding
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
    private func updateObservation(_ status: DemonicMahjongNativeStatus, binding: RuntimeTargetSession<DemonicMahjongSettings, DemonicMahjongNativeStatus>.Binding) {
        freshObservation = false
        if let value = status.speed, value.isFinite {
            speedMayBeOwned = value != 1
        }
        do {
            try runtime.observe(status, for: binding, verifiedReady: status.runtimeReady)
            freshObservation = true
            // Native save/run transitions can retire a held generic effect.
            // The acknowledged preference remains separate and pending. A
            // pure read only reports this; Core's one readiness transition
            // may request Connect when a fresh verified owner is available.
            if !runtime.pending && !runtime.desired.isSatisfied(status: status) {
                runtime.stage(runtime.desired)
            }
            // An unavailable or satisfied preference retires that attempt.
            // If exactly the same owner later becomes newly eligible it is
            // a new readiness edge, not an idle retry.
            if let plan = try? runtime.desired.restorationPlan(status: status) {
                let actionable = Set(plan.map { $0.0.key })
                attemptedSettings = attemptedSettings.filter { actionable.contains($0.key) }
            }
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

    func mutate(_ mutation: DemonicMahjongMutation, requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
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
        let previousSpeedOwnership = speedMayBeOwned
        let reply: MailboxCommandReply
        do {
            // The durable reservation precedes publish; a late Host request
            // or replaced process here is proven not sent and withdrawn.
            guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline,
                  target.current(owner) else { throw Self.unavailable }
            if let speed = mutation.persistentSpeedTarget, speed != 100 { speedMayBeOwned = true }
            reply = try mailbox.execute(timeout: packetTimeout, deferRefusalACK: true, classifyError: { code, reason in
                if code == -10 { return .refusal(WorkerFailure.invalid("Invalid native operation")) }
                if let refusal = mutation.definiteRefusals[code] { return .refusal(refusal) }
                if code == -20 { return .refusal(Self.unavailable) }
                return .unknown(reason)
            }, packet: { _ in mutation.packet })
        } catch let refusal as MailboxRefusal {
            // A refusal is exact no-start evidence, not an unknown effect.
            // Journal it before ACK so a replacement Worker can recover it.
            do {
                try runtime.settleOnline(reservation, for: binding, receipt: .refused(refusal.status)) {
                    try acknowledge(refusal.ticket)
                }
            } catch { throw uncertain() }
            speedMayBeOwned = previousSpeedOwnership
            if mailbox.tainted || !target.current(owner) { close() }
            else { refreshAfterRefusal(until: deadline) }
            throw (refusal.failure as? WorkerFailure) ?? Self.unavailable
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
            speedMayBeOwned = previousSpeedOwnership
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
        let helper = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("native/libMGTDemonicMahjong.dylib")
        let endpoint = try MailboxEndpoint.forTarget(found, tag: "mahjong", game: target.uuid,
                                                      helperFile: helper, cpu: CPU_TYPE_ARM64)
        func expected(_ row: RecoveryDocument.Entry) -> DemonicMahjongMutation? {
            guard let context = row.ownedMailbox?.proofContext else { return nil }
            let action: DemonicMahjongMutation?
            switch row.method {
            case "set_profile_currency":
                action = DemonicMahjongProgression.CurrencyRequest.recoveryExpectation(context)
            case "replace_hand_tile", "replace_deck_tile", "remove_deck_tile", "add_deck_tile",
                 "set_hand_tile_spirit", "set_hand_tile_variant", "add_hand_tile", "remove_hand_tile":
                action = DemonicMahjongTiles.Request.recoveryExpectation(method: row.method, context: context)
            case "next_event":
                action = DemonicMahjongEventChoice.Request.recoveryExpectation(method: row.method, context: context)
            case "next_player_draw":
                action = DemonicMahjongNextDraw.Request.recoveryExpectation(method: row.method, context: context)
            case "spirit_growth", "spirit_charge":
                action = DemonicMahjongSpiritProgress.Request.recoveryExpectation(method: row.method, context: context)
            case "remove_spirit":
                action = DemonicMahjongInventory.RemoveSpiritRequest.recoveryExpectation(context)
            case "refresh_shop", "choose_shop_stock":
                action = try? DemonicMahjongShop.recover(method: row.method, proofContext: context)
            case "map_spirit_replace", "map_spirit_remove":
                action = try? JSONDecoder().decode(DemonicMahjongMapSpirits.ReplaceRequest.self, from: context).mutation()
            case "map_spirit_acquire":
                action = try? JSONDecoder().decode(DemonicMahjongMapSpirits.Request.self, from: context).mutation()
            case "map_offering":
                action = try? JSONDecoder().decode(DemonicMahjongMapOfferings.Request.self, from: context).mutation()
            case "map_relic":
                action = try? JSONDecoder().decode(DemonicMahjongMapRelics.Request.self, from: context).mutation()
            case "set_map_economy":
                action = DemonicMahjongEconomy.Request.recoveryExpectation(context)
            case "unlock_pattern", "unlock_all_patterns":
                action = DemonicMahjongPatterns.Request.recoveryExpectation(context)
            case "unlock_spirit_availability", "unlock_relic_availability", "unlock_all_availability":
                action = DemonicMahjongEligibility.Request.recoveryExpectation(context)
            case "discover_spirit_collection", "discover_relic_collection", "discover_offering_collection",
                 "discover_tile_collection", "discover_all_collections":
                action = DemonicMahjongCollectionDiscovery.Request.recoveryExpectation(context)
            case "unlock_character", "unlock_all_characters":
                action = DemonicMahjongRoleUnlock.Request.recoveryExpectation(context)
            case "unlock_difficulty":
                action = DemonicMahjongDifficulty.Request.recoveryExpectation(context)
            case "unlock_talent", "set_talent_level":
                action = DemonicMahjongTalents.Request.recoveryExpectation(context)
            case "raise_character_level", "max_character_levels", "set_active_skill_level", "set_passive_skill_level":
                action = DemonicMahjongRoles.Request.recoveryExpectation(context)
            case "clear_effects":
                action = DemonicMahjongClearEffects.recoveryExpectation(context)
            case "set_game_speed":
                action = DemonicMahjongSpeed.Request.recoveryExpectation(context)
            case "restore_preferences":
                action = DemonicMahjongRestorePreferences.recoveryExpectation(context)
            case "set_one_health":
                action = try? DemonicMahjongChallenge.recover(method: row.method, proofContext: context)
            case "gold_multiplier":
                action = try? DemonicMahjongGoldMultiplier.Request.recoveryExpectation(context)
            case "altar_reroll":
                action = try? DemonicMahjongAltar.recover(context)
            case "clear_corpse_poison":
                action = try? DemonicMahjongCorpsePoison.recover(context)
            case "keep_offerings", "free_meta", "gold_guard", "altar_guard":
                action = try? DemonicMahjongScopedToggle.Request.recoveryExpectation(method: row.method, context: context)
            case "set_score_effect", "set_score_lock":
                action = try? DemonicMahjongScoreEffects.recover(method: row.method, proofContext: context)
            case "set_match_count_guard":
                action = try? DemonicMahjongCountGuards.recover(method: row.method, proofContext: context)
            case "set_match_guard":
                action = try? DemonicMahjongGuards.recover(method: row.method, proofContext: context)
            default:
                action = try? DemonicMahjongMatch.recover(method: row.method, proofContext: context)
            }
            return action?.method == row.method ? action : nil
        }
        guard let row = try journal.ownedMailboxRow(found.lifetime, requestID: requestID),
              let expectation = expected(row) else { return false }
        let settled = try journal.recoverOutcome(found.lifetime, requestID: requestID, acquire: { _ in
            guard self.target.current(found) else { return nil }
            return try endpoint.recoveryLease()
        }, mayReleaseUnconfirmed: { row, receipt in
            self.target.current(found) && expected(row) != nil && (receipt.status == 0 || receipt.status == -21)
        }, provesNotStarted: { row, receipt in
            guard self.target.current(found), let mutation = expected(row) else { return false }
            return receipt.status == -10 || receipt.status == -20 || mutation.definiteRefusals[receipt.status] != nil
        }, prove: { row, receipt in
            guard self.target.current(found), let mutation = expected(row),
                  let decoded = mutation.decode(receipt.bytes), decoded.status.consistent else { return nil }
            return decoded.proof
        })
        if settled && target.current(found) {
            // An exact recovered historical setting is durable intent, never
            // today's effective readback. A newer explicit choice wins.
            if row.method == "clear_effects", expectation.persistentSpeedTarget == 100 {
                let neutral = DemonicMahjongSettings()
                var desired = runtime.desired
                for key in DemonicMahjongSettings.Key.allCases where !explicitSettingsKeys.contains(key) {
                    desired = desired.applying(.init(key: key, points: neutral.value(key)))
                }
                runtime.stage(desired)
            } else if let context = row.ownedMailbox?.proofContext,
                      let accepted = DemonicMahjongRestorePreferences.recoveredSettings(context: context) {
                var desired = runtime.desired
                for key in DemonicMahjongSettings.Key.allCases where !explicitSettingsKeys.contains(key) {
                    desired = desired.applying(.init(key: key, points: accepted.value(key)))
                }
                runtime.stage(desired)
            } else if let delta = DemonicMahjongSettings.recoveryDelta(mutation: expectation),
                      !explicitSettingsKeys.contains(delta.key) {
                runtime.stage(runtime.desired.applying(delta))
            }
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
        runtime.stage(try DemonicMahjongSettings(fields: fields))
        attemptedSettings.removeAll()
        return independentIntent()
    }

    private func stage(_ settings: DemonicMahjongSettings, explicit keys: Set<DemonicMahjongSettings.Key>) {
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

    /// An actual live action keeps its exact owner. An ownerless setting is
    /// accepted independently, never silently rebound to a newer owner.
    func setPreference(_ delta: DemonicMahjongSettings.Delta, action: DemonicMahjongMutation?,
                       requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        let next = runtime.desired.applying(delta)
        #if canImport(Darwin)
        if let action {
            let result = try mutate(action, requestID: requestID, until: deadline)
            stage(next, explicit: [delta.key])
            return result
        }
        #else
        if action != nil { throw Self.unavailable }
        #endif
        stage(next, explicit: [delta.key])
        return acceptedPreferenceObservation()
    }

    func setSpeed(_ request: DemonicMahjongSpeed.Request, requestID: String,
                  until deadline: ContinuousClock.Instant) throws -> Observation {
        let delta = DemonicMahjongSettings.Delta(key: .speedPoints, points: request.points)
        let action = try request.mutation()
        #if canImport(Darwin)
        if mutationReady, let native = runtime.observed, action.admits(native) {
            return try setPreference(delta, action: action, requestID: requestID, until: deadline)
        }
        #endif
        return try setPreference(delta, action: nil, requestID: requestID, until: deadline)
    }

    /// Connect, and only Connect, consumes a fresh actionable plan. The
    /// aggregate is a single durable native receipt, not a serial replay of
    /// several old request IDs. Missing owners remain configured only.
    func applyPendingSettings(after observation: Observation, requestID: String,
                              until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        guard runtime.pending, mutationReady, let owner = runtime.binding,
              let native = observation.1, native.runtimeReady else { return observation }
        let desired = runtime.desired
        let plan = try desired.restorationPlan(status: native).filter {
            attemptedSettings[$0.0.key] != $0.1.packet
        }
        if desired.isSatisfied(status: native) {
            try runtime.restoreIfReady(owner) { _ in }
            return observation
        }
        guard let action = try DemonicMahjongRestorePreferences.mutation(plan: plan),
              ContinuousClock.now.advanced(by: .seconds(action.packetTimeout)) < deadline else { return observation }
        for (delta, mutation) in plan { attemptedSettings[delta.key] = mutation.packet }
        let result = try mutate(action, requestID: requestID, until: deadline)
        if let status = result.1, desired.isSatisfied(status: status) {
            try runtime.restoreIfReady(owner) { _ in }
        }
        return result
        #else
        return observation
        #endif
    }

    /// A preset is reusable intent, not any native owner or an old readback.
    /// When live it uses the same one-receipt aggregate as Connect.
    func loadPreferences(_ settings: DemonicMahjongSettings, requestID: String,
                         until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        if mutationReady, let owner = connected, let native = runtime.observed, target.current(owner) {
            let plan = try settings.restorationPlan(status: native)
            if let action = try DemonicMahjongRestorePreferences.mutation(plan: plan, acceptedSettings: settings) {
                let result = try mutate(action, requestID: requestID, until: deadline)
                stage(settings, explicit: Set(DemonicMahjongSettings.Key.allCases))
                if let actual = result.1 {
                    let remaining = Set(try settings.restorationPlan(status: actual).map { $0.0.key })
                    for (delta, mutation) in plan where remaining.contains(delta.key) {
                        attemptedSettings[delta.key] = mutation.packet
                    }
                }
                return result
            }
        }
        #endif
        stage(settings, explicit: Set(DemonicMahjongSettings.Key.allCases))
        return acceptedPreferenceObservation()
    }

    private func clearEffects(requestID: String, until deadline: ContinuousClock.Instant,
                              resetDesired: Bool) throws -> Observation {
        #if canImport(Darwin)
        let result = try mutate(DemonicMahjongClearEffects.mutation(resetSpeedPreference: resetDesired),
                                requestID: requestID, until: deadline)
        speedMayBeOwned = false
        return result
        #else
        return try status()
        #endif
    }

    func disableAll(requestID: String, until deadline: ContinuousClock.Instant) throws -> Observation {
        stage(DemonicMahjongSettings(), explicit: Set(DemonicMahjongSettings.Key.allCases))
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

    func disconnect(requestID: String, until deadline: ContinuousClock.Instant, resetDesired: Bool) throws {
        if resetDesired {
            stage(DemonicMahjongSettings(), explicit: Set(DemonicMahjongSettings.Key.allCases))
        }
        #if canImport(Darwin)
        // A normal disconnect confirms release of active effects. Native
        // lease loss independently clears guards and restores owned speed.
        // Local-only release remains available even if readback fails.
        if speedMayBeOwned || runtime.observed?.healthGuardEnabled == true ||
            runtime.observed?.soulGuardEnabled == true ||
            runtime.observed?.drawGuardEnabled == true || runtime.observed?.winGuardEnabled == true ||
            runtime.observed?.opponentScoreGuardEnabled == true ||
            runtime.observed?.keepOfferingEnabled == true ||
            runtime.observed?.freeMetaEnabled == true ||
            runtime.observed?.goldGuardEnabled == true || runtime.observed?.altarGuardEnabled == true ||
            runtime.observed?.goldMultiplierPoints.map({ $0 != 100 }) == true ||
            runtime.observed?.nextDraw?.state == "armed" || runtime.observed?.eventChoice?.state == "armed" || runtime.observed?.shopStockPending != nil ||
            runtime.observed?.oneHealthEnabled == true ||
            runtime.observed?.finalScorePoints.map({ $0 != 100 }) == true ||
            runtime.observed?.ordinaryScorePoints.map({ $0 != 100 }) == true ||
            runtime.observed?.independentScorePoints.map({ $0 != 100 }) == true ||
            runtime.observed?.baseScoreTarget != nil || runtime.observed?.fanCountTarget != nil {
            do { _ = try clearEffects(requestID: requestID, until: deadline, resetDesired: resetDesired) }
            catch { close(); throw error }
        }
        #endif
        try release()
    }

    private func release() throws {
        #if canImport(Darwin)
        let old = mailbox
        attemptedSettings.removeAll()
        refusalObservation = nil
        mailbox = nil
        connected = nil
        freshObservation = false
        speedMayBeOwned = false
        runtime.detach()
        do { try old?.close() }
        catch { throw Self.observationFailure }
        #endif
    }

    func localCleanup(resetDesired: Bool) -> Observation {
        if resetDesired {
            stage(DemonicMahjongSettings(), explicit: Set(DemonicMahjongSettings.Key.allCases))
        }
        close()
        return independentIntent()
    }

    func close() { try? release() }
}
