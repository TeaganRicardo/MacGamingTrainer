import CoreFoundation
import Foundation

/// A cold Connect and subsequent exchanges on an already selected, build-verified target.
/// The caller owns the transport and lease. Nothing here launches or discovers
/// a process. A clean debugger release and a verified Ping are not game state.
final class HadesColdConnect {
    enum Exchange {
        case configure, status, command(String)
        var wireMethod: String {
            switch self {
            case .configure: return "configure"
            case .status: return "status"
            case .command(let method): return method
            }
        }
        var method: String {
            if case .configure = self { return "connect" }
            return wireMethod
        }
    }

    struct Observation {
        let fields: [String: Any]
        let pid: Int32
        let scene: String
        let heroID: String
        let ready: Bool
        var metricOwner: String? {
            guard ready, let owner = fields["metricOwner"] as? String, !owner.isEmpty else { return nil }
            return owner
        }

        /// New raw cards carry the precise native scope in their existing
        /// opaque binding. Older Hero-scoped operations keep their own ABI.
        func metricTargetMatches(_ target: HadesPreferences.Fields) -> Bool {
            guard let hero = target["heroId"] as? String, !hero.isEmpty, hero.utf8.elementsEqual(heroID.utf8),
                  let owner = metricOwner, let supplied = target["metricOwner"] as? String else { return false }
            return supplied.utf8.elementsEqual(owner.utf8)
        }

        var hasLoadedResources: Bool {
            fields["resourcesReady"] as? Bool == true && ["house", "courtyard", "run", "loading"].contains(scene)
        }

        func resourceOwnerMatches(_ supplied: String?) -> Bool {
            guard hasLoadedResources, let owner = fields["resourceOwnerToken"] as? String, !owner.isEmpty,
                  let supplied else { return false }
            return supplied.utf8.elementsEqual(owner.utf8)
        }

        /// A verified no-effect refusal can invalidate the entire scene while the
        /// process still owns active settings. A fresh receipt can restore readiness.
        init(awaitingRefreshFor pid: Int32) {
            self.pid = pid
            scene = "unknown"
            heroID = ""
            ready = false
            fields = ["status": "waiting", "scene": scene, "heroReady": false,
                      "heroId": heroID, "resourcesReady": false]
        }

        init(_ bytes: Data, id: String, read: Exchange, pid: Int32) throws {
            let envelope = try BackendFiles.json(bytes)
            guard Set(envelope.keys) == ["__mgtReceipt", "result"],
                  let header = envelope["__mgtReceipt"] as? [String: String], header.count == 2,
                  header["id"]?.utf8.elementsEqual(id.utf8) == true, header["method"] == read.wireMethod,
                  let state = envelope["result"] as? [String: Any], state["needsBootstrap"] == nil,
                  let scene = state["scene"] as? String,
                  let hero = state["heroId"] as? String, let owned = state["heroReady"] as? NSNumber,
                  CFGetTypeID(owned) == CFBooleanGetTypeID(), owned.boolValue == !hero.isEmpty
            else { throw BackendStorageError.malformed }
            // Match the shipping worker's present-field checks before ACK.
            // Never fill absent observations from the desired preferences.
            if let room = state["roomName"], !(room is NSNull || room is String) {
                throw BackendStorageError.malformed
            }
            for key in ["resourcesReady", "healthLocked", "moneyLocked", "rerollsLocked", "boonForceLegendary",
                        "boonForceDuo", "canOpenSellTraits"] where state[key] != nil {
                guard let flag = state[key] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID()
                else { throw BackendStorageError.malformed }
            }
            if let rarity = state["boonRarityTarget"] {
                guard let name = rarity as? String, HadesPreferences.rarities.contains(name)
                else { throw BackendStorageError.malformed }
            }
            for key in ["fishingChance", "chaosGateChance"] {
                if let value = state[key], !(value is NSNull) { _ = try HadesPreferences.number(value, 0...100) }
            }
            if let locks = state["resourceLocks"] { _ = try HadesPreferences.resourceLocks(locks) }
            // During death the same Hero can remain observable while loading.
            ready = owned.boolValue && ["house", "courtyard", "run"].contains(scene)
            guard state["status"] as? String == (ready ? "ready" : "waiting") else {
                throw BackendStorageError.malformed
            }
            self.pid = pid
            fields = state
            self.scene = scene
            heroID = hero
        }
    }

    /// Only a verified, pre-effect refusal for this dispatch. Transport
    /// failures, ambiguous diagnostics and unrelated responses do not qualify.
    struct Refusal: Error {
        enum Reason: String {
            case invalidValue, staleRoom, staleDoor, staleTrait, staleTarget, worldUnavailable, runtimeNotReady, unsupportedTrait
            case resourcesNotReady, traitSlotOccupied, traitWeaponRequired, cancelledBeforeStart
            case forceEquipmentUnavailable
            case chamberObjectExists, chamberObjectPlacement, chamberObjectData
            case sellDataUnavailable, sellScreenBusy
        }
        let id: String
        let reason: Reason

        /// What runtime/hades.lua asserts in each command before it changes anything.
        /// Not listed, because the same text can also follow a native call:
        /// worldUnavailable from generate_chaos_gate, and sellScreenNotOpened.
        private static let beforeEffect: [String: Set<Reason>] = [
            "spawn_reward": [.staleRoom, .staleTarget, .worldUnavailable],
            "generate_fishing": [.staleRoom, .worldUnavailable],
            "generate_chaos_gate": [.staleRoom],
            "generate_chamber_object": [.staleRoom, .worldUnavailable, .chamberObjectExists,
                                        .chamberObjectPlacement, .chamberObjectData],
            "apply_world_exit": [.staleRoom, .staleDoor, .worldUnavailable],
            "cancel_world_exit": [.staleRoom, .staleDoor],
            "apply_world_occurrence": [.staleRoom, .worldUnavailable],
            "cancel_world_occurrence": [.staleRoom, .staleTarget],
            "open_sell_traits": [.worldUnavailable, .sellDataUnavailable, .sellScreenBusy],
        ]

        /// The refusal that a command's complete Lua error proves, or nil when its effect is unknown.
        /// Lua's own "[string ...]:line: " may precede the text. Anything else around it, such as
        /// "hades.error.outcomeUnknown: ", reports an error after the command began to change the game.
        static func reason(_ diagnostic: String, method: String) -> Reason? {
            let text = diagnostic.replacingOccurrences(of: #"^\[string ".*?"\]:[0-9]+: "#, with: "", options: .regularExpression)
            return beforeEffect[method]?.first { text.utf8.elementsEqual(("hades.error." + $0.rawValue).utf8) }
        }
    }

    // A verified pre-execution failure may withdraw only its own reservation.
    struct NotStarted: Error {
        let id: String
        let failure: WorkerFailure
        var generationChanged = false
    }

    /// The native sequence completed, but the requested effect is not proved.
    /// The caller must keep its exact reservation before acknowledging.
    struct CompletedFailure: Error {
        let id: String
        let sequence: UInt64
        let acknowledge: () throws -> Void
    }

    struct Receipt {
        let bytes: Data
        let sequence: UInt64
        let acknowledge: () throws -> Void
    }

    /// The only bootstrap answers that prove the game was released without a mailbox.
    private static let refusalKeys = [
        "incompatible": "hades.error.unsupportedBuild", "attach_denied": "hades.error.attachDenied",
        "debugger_start": "hades.error.directUnavailable", "debugger_lost": "hades.error.connectionLost",
        "not_connected": "hades.error.notConnected", "runtime_not_ready": "hades.error.runtimeNotReady",
    ]
    private static let refusals = Set(refusalKeys.keys)

    private let journal: RuntimeRecoveryJournal
    private typealias Session = RuntimeTargetSession<Void, Observation>
    private let session: Session
    var ready: Bool { session.ready }
    var observed: Observation? { session.observed }

    init(journal: RuntimeRecoveryJournal) {
        self.journal = journal
        session = RuntimeTargetSession(journal: journal, desired: ())
    }

    func detach() { session.detach() }

    /// The earlier unresolved request prevents this route's admission.
    /// Its identity is retained across worker/App replacement; independent
    /// operations and local teardown remain available.
    static let earlierUnknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction

    /// Why `journal` did not admit or settle a request.
    static func refusal(_ error: Error, by journal: RuntimeRecoveryJournal, for lifetime: ProcessLifetime,
                        requestID: String? = nil) -> WorkerFailure {
        var reason = error
        if case RecoveryFailure.unknown = error {
            if let earlier = journal.earlierMailboxOutcome(for: lifetime, requestID: requestID) {
                let failure = earlierUnknown.aboutEarlierAction(requestID: earlier.requestID)
                return earlier.completedUnconfirmed ? failure.asCompletedUnconfirmed : failure
            }
            // A new reservation can also be blocked by a confirmed row.
            reason = RecoveryFailure.lifetime
            do { try journal.requireClear(lifetime) } catch { reason = error }
        }
        switch reason {
        case RecoveryFailure.unknown:
            return earlierUnknown.aboutEarlierAction(requestID: try? journal.unresolvedRequestID(for: lifetime))
        case RecoveryFailure.confirmed: return WorkerFailure("restart_required", "hades.error.commandResultConnectionLost")
        case RecoveryFailure.lifetime: return WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        default: return WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: reason))
        }
    }

    private func checkingRecovery<T>(_ lifetime: ProcessLifetime, requestID: String? = nil,
                                     _ action: () throws -> T) throws -> T {
        do { return try action() }
        catch { throw Self.refusal(error, by: journal, for: lifetime, requestID: requestID) }
    }

    func requireClear() throws {
        guard let owner = session.binding else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
        try checkingRecovery(owner.lifetime) { try journal.requireClear(owner.lifetime) }
    }

    func connect(
        _ target: BackendTarget, socketPath: String, deadline: ContinuousClock.Instant,
        current: () -> ProcessLifetime?, bootstrap: (MailboxBootstrapRequest) throws -> [String: Any],
        verifiedPing: (String, ProcessLifetime) throws -> Bool, configure: (String) throws -> Receipt,
        validateConfigure: (Observation) -> Bool = { _ in true }, resume: ((String) throws -> Receipt)? = nil
    ) throws {
        let disconnected = WorkerFailure("not_connected", "hades.error.notConnected")
        let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")

        guard session.binding == nil, target.lifetime.pid > 0, !socketPath.isEmpty,
              current()?.same(target.lifetime) == true, ContinuousClock.now < deadline else { throw disconnected }

        let owner = try checkingRecovery(target.lifetime) {
            let binding = try session.bind(target)
            try journal.requireClear(binding.lifetime)
            return binding
        }
        func valid() -> Bool { isCurrent(owner, deadline: deadline, current: current) }
        func ping() throws -> Bool {
            guard valid() else { throw disconnected }
            do {
                let present = try verifiedPing(socketPath, owner.lifetime)
                guard valid() else { throw disconnected }
                return present
            } catch let failure as WorkerFailure where failure.code == "retained_receipt_pending" {
                if let id = try journal.recoveryRequestID(for: owner.lifetime) {
                    throw unknown.aboutEarlierAction(requestID: id)
                }
                throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
            } catch let failure as WorkerFailure { throw failure }
            catch { throw disconnected }
        }
        // Reuse a healthy resident, even after a worker restart. An error is
        // not proof of absence; never follow a failed read with a bootstrap.
        if let resume, try ping() {
            try receive(.status, owner: owner, valid: valid, dispatch: resume)
            return
        }
        let result = try checkingRecovery(owner.lifetime) {
            try session.bootstrapMailbox(owner, method: "connect", socketPath: socketPath,
                deadline: deadline, definiteRefusals: Self.refusals, current: current, dispatch: bootstrap)
        }
        switch result {
        case .notSent: throw disconnected
        case .refused(let code): throw WorkerFailure(code, Self.refusalKeys[code] ?? "hades.error.unsupportedBuild")
        case .unknown: throw unknown
        case .released: break
        }
        guard try ping() else { throw disconnected }
        try receive(.configure, owner: owner, valid: valid, validate: validateConfigure, dispatch: configure)
    }

    /// Loading and the main menu have no ready Hero, but need another status
    /// to see the next owner. Never turn a failed Connect into a poll.
    func status(
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        renew: (() throws -> Void)? = nil, read: (String) throws -> Receipt
    ) throws {
        guard let owner = session.binding, let previous = session.observed else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        func valid() -> Bool { isCurrent(owner, deadline: deadline, current: current) }
        do {
            try session.observe(previous, for: owner, verifiedReady: false)
            try receive(.status, owner: owner, valid: valid, renew: renew, dispatch: read)
        } catch {
            // Neither an old Hero nor an old room authorizes a subsequent action.
            if session.binding == owner { detach() }
            throw error
        }
    }

    enum Scope { case hero, loadedSave, session }

    /// Check the owner of the operation before dispatch and before confirmation.
    /// Session settings can be cleared even during a scene transition.
    func perform(
        _ method: String, scope: Scope = .hero, requestID: String? = nil,
        nextReceiptKey: MailboxRetainedKey? = nil,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        validate: (Observation) -> Bool, dispatch: (String) throws -> Receipt
    ) throws -> Observation {
        let disconnected = WorkerFailure("not_connected", "hades.error.notConnected")
        guard let owner = session.binding, let previous = session.observed else { throw disconnected }
        switch scope {
        case .hero: guard session.ready else { throw disconnected }
        case .loadedSave: guard previous.hasLoadedResources else { throw disconnected }
        case .session: break
        }
        func valid() -> Bool { isCurrent(owner, deadline: deadline, current: current) }
        let receiptKey = OwnedMailboxReceiptKey(nextReceiptKey, requestID: requestID, lifetime: owner.lifetime)
        do {
            try session.observe(previous, for: owner, verifiedReady: false)
            return try receive(.command(method), owner: owner, valid: valid, requestID: requestID,
                               receiptKey: receiptKey, validate: {
                switch scope {
                case .session: return validate($0)
                case .loadedSave: return $0.hasLoadedResources && validate($0)
                case .hero: return $0.ready && $0.heroID.utf8.elementsEqual(previous.heroID.utf8) && validate($0)
                }
            }, dispatch: dispatch)
        } catch let refusal as Refusal {
            // Only verified no-effect failures independent of a stale owner
            // can keep the preceding observation. Do not manufacture a read.
            let retainsOwner: Bool
            switch refusal.reason {
            case .invalidValue, .unsupportedTrait, .cancelledBeforeStart, .traitSlotOccupied, .traitWeaponRequired,
                 .forceEquipmentUnavailable, .sellDataUnavailable, .sellScreenBusy:
                retainsOwner = true
            case .staleRoom, .staleDoor, .staleTrait, .staleTarget, .worldUnavailable,
                 .resourcesNotReady, .runtimeNotReady, .chamberObjectExists, .chamberObjectPlacement,
                 .chamberObjectData: retainsOwner = false
            }
            if valid() {
                let next = retainsOwner ? previous : Observation(awaitingRefreshFor: previous.pid)
                do { try session.observe(next, for: owner, verifiedReady: next.ready) }
                catch {
                    if session.binding == owner { detach() }
                    throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error))
                }
            } else if session.binding == owner { detach() }
            let key = refusal.reason == .cancelledBeforeStart ? "runtimeNotReady" : refusal.reason.rawValue
            throw WorkerFailure("runtime_not_ready", "hades.error." + key)
        } catch {
            if session.binding == owner { detach() }
            throw error
        }
    }

    func isCurrent(deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?) -> Bool {
        guard let owner = session.binding else { return false }
        return isCurrent(owner, deadline: deadline, current: current)
    }

    private func isCurrent(_ owner: Session.Binding, deadline: ContinuousClock.Instant,
                           current: () -> ProcessLifetime?) -> Bool {
        ContinuousClock.now < deadline && current()?.same(owner.lifetime) == true &&
            session.binding == owner && ContinuousClock.now < deadline
    }

    // Both configure and status can install hooks. Journal the single exchange;
    // never resend a missing reply, even when the caller requested a read.
    @discardableResult
    private func receive(_ read: Exchange, owner: Session.Binding, valid: () -> Bool,
                         requestID: String? = nil, receiptKey: OwnedMailboxReceiptKey? = nil,
                         validate: (Observation) -> Bool = { _ in true },
                         renew: (() throws -> Void)? = nil, dispatch: (String) throws -> Receipt) throws -> Observation {
        let disconnected = WorkerFailure("not_connected", "hades.error.notConnected")
        let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        let lost = WorkerFailure("restart_required", "hades.error.commandResultConnectionLost")
        guard valid() else { throw disconnected }
        let pending = try checkingRecovery(owner.lifetime, requestID: requestID) {
            try journal.beginOnline(owner.lifetime, method: read.method, requestID: requestID, receiptKey: receiptKey)
        }
        guard valid() else {
            guard (try? pending.withdrawNotStarted()) != nil else { throw unknown }
            throw disconnected
        }
        // A keyed request carries the Host's own ID, so that its receipt names it.
        let id = receiptKey?.requestID ?? pending.dispatchID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        func completeUnconfirmed(sequence: UInt64, acknowledge: () throws -> Void) throws -> Never {
            guard valid(), sequence > 0 else { throw unknown }
            var evidence: [String: Any] = ["method": read.method, "ackId": id, "ackSequence": sequence]
            if let requestID { evidence["requestId"] = requestID }
            guard (try? pending.recordUnconfirmed(evidence)) != nil else { throw unknown }
            // The old snapshot cannot authorize a subsequent command, even
            // while the native terminal ticket is being released.
            detach()
            do { try pending.acknowledgeUnconfirmed(acknowledge) } catch { throw unknown }
            throw unknown.asCompletedUnconfirmed
        }
        let receipt: Receipt
        do { receipt = try dispatch(id) }
        catch let failure as CompletedFailure {
            guard failure.id.utf8.elementsEqual(id.utf8) else { throw unknown }
            try completeUnconfirmed(sequence: failure.sequence, acknowledge: failure.acknowledge)
        }
        catch let refusal as NotStarted {
            guard refusal.id.utf8.elementsEqual(id.utf8), session.binding == owner,
                  (try? pending.withdrawNotStarted()) != nil else { throw unknown }
            // Only a native, acknowledged generation change proves the old
            // status never ran. Retire its journal entry before changing slots.
            // The new status gets a fresh ID and cannot renew a second time.
            if case .status = read, refusal.generationChanged, let renew, valid() {
                try renew()
                return try receive(.status, owner: owner, valid: valid, dispatch: dispatch)
            }
            throw refusal.failure
        }
        catch let refusal as Refusal {
            guard case .command = read, refusal.id.utf8.elementsEqual(id.utf8), valid(),
                  (try? pending.withdrawNotStarted()) != nil else { throw unknown }
            throw refusal
        } catch { throw unknown }
        guard valid(), receipt.sequence > 0 else { throw unknown }
        // A contradictory request/method identity is not a valid business
        // completion. A valid exact envelope may still have failed readback.
        guard let envelope = try? BackendFiles.json(receipt.bytes),
              let header = envelope["__mgtReceipt"] as? [String: String],
              header["id"]?.utf8.elementsEqual(id.utf8) == true, header["method"] == read.wireMethod else { throw unknown }
        guard let observation = try? Observation(receipt.bytes, id: id, read: read, pid: owner.lifetime.pid),
              validate(observation) else {
            try completeUnconfirmed(sequence: receipt.sequence, acknowledge: receipt.acknowledge)
        }
        var confirmation: [String: Any] = ["method": read.method, "ackId": id, "ackSequence": receipt.sequence,
                                           "connected": true, "heroId": observation.heroID]
        if let requestID { confirmation["requestId"] = requestID }
        guard (try? pending.recordConfirmation(confirmation)) != nil else { throw unknown }
        guard valid() else { throw lost }
        do { try pending.acknowledgeConfirmed(receipt.acknowledge) } catch { throw lost }
        guard valid(), (try? pending.retireConfirmedAfterAck()) != nil else { throw lost }
        guard valid() else { throw disconnected }
        do { try session.observe(observation, for: owner, verifiedReady: observation.ready) }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
        return observation
    }
}
