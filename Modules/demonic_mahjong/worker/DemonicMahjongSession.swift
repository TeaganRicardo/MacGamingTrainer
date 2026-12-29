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
    private let runtime: RuntimeTargetSession<Int, DemonicMahjongNativeStatus>
    private var explicitSpeedIntent = false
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
        runtime = RuntimeTargetSession(journal: journal, desired: 100)
    }

    var desiredSpeed: Int { runtime.desired }
    var pendingSpeed: Bool { runtime.pending && runtime.desired != 100 }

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
        let owner: RuntimeTargetSession<Int, DemonicMahjongNativeStatus>.Binding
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
    private func updateObservation(_ status: DemonicMahjongNativeStatus, binding: RuntimeTargetSession<Int, DemonicMahjongNativeStatus>.Binding) {
        freshObservation = false
        if let value = status.speed, value.isFinite {
            speedMayBeOwned = value != 1
        }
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
        let packetTimeout = mutation.packetTimeout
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
        let previousSpeedOwnership = speedMayBeOwned
        let reply: MailboxCommandReply
        do {
            // The durable reservation precedes publish; a late Host request
            // or replaced process here is proven not sent and withdrawn.
            guard ContinuousClock.now.advanced(by: .seconds(packetTimeout)) < deadline,
                  target.current(owner) else { throw Self.unavailable }
            if let speed = mutation.persistentSpeedTarget, speed != 100 { speedMayBeOwned = true }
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
            speedMayBeOwned = previousSpeedOwnership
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
        }, prove: { row, receipt in
            guard self.target.current(found), let mutation = expected(row),
                  let decoded = mutation.decode(receipt.bytes), decoded.status.consistent else { return nil }
            return decoded.proof
        })
        if target.current(found),
           let points = DemonicMahjongSpeed.recoveredPreference(expectation, settled: settled,
                                                                 superseded: explicitSpeedIntent) {
            runtime.stage(points)
            explicitSpeedIntent = true
        }
        return settled
        #else
        return false
        #endif
    }

    private func independentIntent() -> Observation { (target.discover().0, nil, .independent) }

    func restoreSettings(_ fields: BackendFields) throws -> Observation {
        #if canImport(Darwin)
        guard connected == nil, mailbox == nil else { throw WorkerFailure.invalid("Cannot restore settings into a live lease.") }
        #endif
        guard Set(fields.keys) == ["speedPoints"], let raw = fields["speedPoints"]?.number,
              let points = Int(exactly: raw), (25...300).contains(points) else {
            throw WorkerFailure.invalid("Invalid restored game speed setting.")
        }
        runtime.stage(points)
        return independentIntent()
    }

    /// A setting may be accepted while detached or genuinely unavailable.
    /// Its receipt is independent/configured, never an effective coefficient.
    func setSpeed(_ request: DemonicMahjongSpeed.Request, requestID: String,
                  until deadline: ContinuousClock.Instant) throws -> Observation {
        let action = try request.mutation()
        #if canImport(Darwin)
        if mutationReady, let native = runtime.observed, action.admits(native), let owner = runtime.binding {
            let reply = try mutate(action, requestID: requestID, until: deadline)
            runtime.stage(request.points)
            explicitSpeedIntent = true
            try runtime.restoreIfReady(owner) { _ in } // This exact intent already has a native receipt.
            return reply
        }
        #endif
        runtime.stage(request.points)
        explicitSpeedIntent = true
        return independentIntent()
    }

    /// Connect, and only Connect, restores the previously acknowledged intent.
    /// A pure status never installs effects or advances a pending setting.
    func applyPendingSpeed(after observation: Observation, requestID: String,
                           until deadline: ContinuousClock.Instant) throws -> Observation {
        #if canImport(Darwin)
        guard runtime.pending, mutationReady, let owner = runtime.binding,
              let native = observation.1, native.runtimeReady else { return observation }
        var result = observation
        let request = DemonicMahjongSpeed.Request(points: runtime.desired)
        if native.speed == Double(request.points) / 100 {
            try runtime.restoreIfReady(owner) { _ in }
            return result
        }
        let action = try request.mutation()
        guard action.admits(native), ContinuousClock.now.advanced(by: .seconds(2)) < deadline else {
            return observation // Intent remains pending; no speculative application.
        }
        try runtime.restoreIfReady(owner) { _ in
            result = try mutate(action, requestID: requestID, until: deadline)
        }
        return result
        #else
        return observation
        #endif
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
        runtime.stage(100)
        explicitSpeedIntent = true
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
            runtime.stage(100)
            explicitSpeedIntent = true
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
            runtime.stage(100)
            explicitSpeedIntent = true
        }
        close()
        return independentIntent()
    }

    func close() { try? release() }
}
