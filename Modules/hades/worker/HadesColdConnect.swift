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
        var hasLoadedResources: Bool {
            fields["resourcesReady"] as? Bool == true && ["house", "courtyard", "run", "loading"].contains(scene)
        }

        init(_ bytes: Data, id: String, read: Exchange, pid: Int32) throws {
            let envelope = try BackendFiles.json(bytes)
            guard Set(envelope.keys) == ["__mgtReceipt", "result"],
                  envelope["__mgtReceipt"] as? [String: String] == ["id": id, "method": read.wireMethod],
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
            case chamberObjectExists, chamberObjectPlacement, chamberObjectData
        }
        let id: String
        let reason: Reason
    }

    // A verified pre-execution failure may withdraw only its own reservation.
    struct NotStarted: Error {
        let id: String
        let failure: WorkerFailure
        var generationChanged = false
    }

    struct Receipt {
        let bytes: Data
        let sequence: UInt64
        let acknowledge: () throws -> Void
    }

    /// The only bootstrap answers that prove the game was released without a mailbox.
    private static let refusalKeys = [
        "incompatible": "hades.error.unsupportedBuild", "attach_denied": "hades.error.attachDenied",
        "debugger_start": "hades.error.directUnavailable", "debugger_lost": "hades.error.debuggerLost",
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

    private func checkingRecovery<T>(_ action: () throws -> T) throws -> T {
        do { return try action() }
        catch RecoveryFailure.confirmed { throw WorkerFailure("restart_required", "hades.error.commandResultConnectionLost") }
        catch is RecoveryFailure { throw WorkerFailure("restart_required", "hades.error.restartRequired") }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
    }

    func requireClear() throws {
        guard let owner = session.binding else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
        try checkingRecovery { try journal.requireClear(owner.lifetime) }
    }

    func connect(
        _ target: BackendTarget, socketPath: String, deadline: ContinuousClock.Instant,
        current: () -> ProcessLifetime?, bootstrap: (MailboxBootstrapRequest) throws -> [String: Any],
        verifiedPing: (String, ProcessLifetime) throws -> Bool, configure: (String) throws -> Receipt,
        resume: ((String) throws -> Receipt)? = nil
    ) throws {
        let disconnected = WorkerFailure("not_connected", "hades.error.notConnected")
        let unknown = WorkerFailure("outcome_unknown", "hades.error.outcomeUnknown")

        guard session.binding == nil, target.lifetime.pid > 0, !socketPath.isEmpty,
              current()?.same(target.lifetime) == true, ContinuousClock.now < deadline else { throw disconnected }

        let owner = try checkingRecovery {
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
            } catch let failure as WorkerFailure { throw failure }
            catch { throw disconnected }
        }
        // Reuse a healthy resident, even after a worker restart. An error is
        // not proof of absence; never follow a failed read with a bootstrap.
        if let resume, try ping() {
            try receive(.status, owner: owner, valid: valid, dispatch: resume)
            return
        }
        let result = try checkingRecovery {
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
        try receive(.configure, owner: owner, valid: valid, dispatch: configure)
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
        nextReceiptKey: (() -> (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64)?)? = nil,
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
        let receiptKey: OwnedMailboxReceiptKey?
        if let requestID, owner.lifetime.nativeReceiptStartToken != nil, let next = nextReceiptKey?() {
            receiptKey = OwnedMailboxReceiptKey(generationHigh: next.generationHigh, generationLow: next.generationLow,
                                                sequence: next.sequence, requestID: requestID)
        } else {
            receiptKey = nil
        }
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
            case .invalidValue, .unsupportedTrait, .cancelledBeforeStart, .traitSlotOccupied, .traitWeaponRequired:
                retainsOwner = true
            case .staleRoom, .staleDoor, .staleTrait, .staleTarget, .worldUnavailable,
                 .resourcesNotReady, .runtimeNotReady, .chamberObjectExists, .chamberObjectPlacement,
                 .chamberObjectData: retainsOwner = false
            }
            if retainsOwner && valid() {
                do { try session.observe(previous, for: owner, verifiedReady: previous.ready) }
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
        let unknown = WorkerFailure("outcome_unknown", "hades.error.outcomeUnknown")
        let lost = WorkerFailure("restart_required", "hades.error.commandResultConnectionLost")
        guard valid() else { throw disconnected }
        let pending: RecoveryRequest
        do {
            if let receiptKey, journal.codec.supportsOwnedMailbox {
                pending = try journal.beginOwnedMailbox(owner.lifetime, method: read.method, key: receiptKey)
            } else {
                pending = try journal.begin(owner.lifetime, method: read.method)
            }
        }
        catch RecoveryFailure.unknown { throw WorkerFailure("restart_required", "hades.error.restartRequired") }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
        guard valid() else {
            guard (try? journal.finish(pending)) == true else { throw unknown }
            throw disconnected
        }
        let id = receiptKey?.requestID ?? pending.dispatchID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let receipt: Receipt
        do { receipt = try dispatch(id) }
        catch let refusal as NotStarted {
            guard refusal.id == id, session.binding == owner, (try? journal.finish(pending)) == true else { throw unknown }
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
            guard case .command = read, refusal.id == id, valid(),
                  (try? journal.finish(pending)) == true else { throw unknown }
            throw refusal
        } catch { throw unknown }
        guard valid(), receipt.sequence > 0,
              let observation = try? Observation(receipt.bytes, id: id, read: read, pid: owner.lifetime.pid),
              validate(observation) else { throw unknown }
        var confirmation: [String: Any] = ["method": read.method, "ackId": id, "ackSequence": receipt.sequence,
                                           "connected": true, "heroId": observation.heroID]
        if let requestID { confirmation["requestId"] = requestID }
        guard (try? journal.finish(pending, outcome: .confirmed, receipt: confirmation)) == true else { throw unknown }
        guard valid() else { throw lost }
        do { try receipt.acknowledge() } catch { throw lost }
        guard valid(), (try? journal.finish(pending)) == true else { throw lost }
        guard valid() else { throw disconnected }
        do { try session.observe(observation, for: owner, verifiedReady: observation.ready) }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
        return observation
    }

    /// Strict verification of a lost worker's retained receipt for a single-submission
    /// room/world command. Rejects any unknown/restart marker, verifies byte-exact
    /// `__mgtReceipt` id and method, and parses a valid `Observation`.
    static func provenRetainedReceipt(_ bytes: Data, method: String, requestID: String,
                                      pid: Int32, sequence: UInt64) -> [String: Any]? {
        for marker in [
            "hades.error.outcomeUnknown", "hades.error.restartRequired",
            "MGT_OUTCOME_UNKNOWN:", "MGT_RESIDENT_RESTART_REQUIRED:", "outcome_unknown",
        ] where bytes.range(of: Data(marker.utf8)) != nil { return nil }
        guard let envelope = try? BackendFiles.json(bytes),
              Set(envelope.keys) == ["__mgtReceipt", "result"],
              let header = envelope["__mgtReceipt"] as? [String: String],
              Set(header.keys) == ["id", "method"],
              header["id"]?.utf8.elementsEqual(requestID.utf8) == true,
              header["method"]?.utf8.elementsEqual(method.utf8) == true,
              let observation = try? Observation(bytes, id: requestID, read: .command(method), pid: pid) else {
            return nil
        }
        return [
            "method": method,
            "ackId": requestID,
            "ackSequence": sequence,
            "connected": true,
            "heroId": observation.heroID,
            "requestId": requestID,
        ]
    }
}
