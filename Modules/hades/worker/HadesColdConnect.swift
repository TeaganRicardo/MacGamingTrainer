import CoreFoundation
import Foundation

/// One cold Connect attempt on an already selected, build-verified target.
/// The caller owns the transport and lease. Nothing here launches or discovers
/// a process. A clean debugger release and a verified Ping are not game state.
final class HadesColdConnect {
    struct Observation {
        let scene: String
        let heroID: String
        let ready: Bool

        init(_ bytes: Data, id: String) throws {
            let envelope = try BackendFiles.json(bytes)
            guard Set(envelope.keys) == ["__mgtReceipt", "result"],
                  envelope["__mgtReceipt"] as? [String: String] == ["id": id, "method": "configure"],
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
            for key in ["healthLocked", "moneyLocked", "rerollsLocked", "boonForceLegendary",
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
            self.scene = scene
            heroID = hero
        }
    }

    struct Receipt {
        let bytes: Data
        let sequence: UInt64
        let acknowledge: () throws -> Void
    }

    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<Void, Observation>
    var ready: Bool { session.ready }
    var observed: Observation? { session.observed }

    init(journal: RuntimeRecoveryJournal) {
        self.journal = journal
        session = RuntimeTargetSession(journal: journal, desired: ())
    }

    func detach() { session.detach() }

    func connect(
        _ target: BackendTarget, socketPath: String, deadline: ContinuousClock.Instant,
        current: () -> ProcessLifetime?, bootstrap: (MailboxBootstrapRequest) throws -> [String: Any],
        verifiedPing: (String, ProcessLifetime) throws -> Bool, configure: (String) throws -> Receipt
    ) throws {
        let disconnected = WorkerFailure("not_connected", "hades.error.notConnected")
        let unknown = WorkerFailure("outcome_unknown", "hades.error.outcomeUnknown")
        let lost = WorkerFailure("restart_required", "hades.error.commandResultConnectionLost")
        guard session.binding == nil, target.lifetime.pid > 0, !socketPath.isEmpty,
              current()?.same(target.lifetime) == true, ContinuousClock.now < deadline else { throw disconnected }

        let owner: RuntimeTargetSession<Void, Observation>.Binding
        let result: MailboxBootstrapResult
        do {
            owner = try session.bind(target)
            result = try session.bootstrapMailbox(owner, method: "connect", socketPath: socketPath,
                deadline: deadline, definiteRefusals: ["incompatible"], current: current, dispatch: bootstrap)
        } catch RecoveryFailure.confirmed { throw lost }
        catch is RecoveryFailure { throw WorkerFailure("restart_required", "hades.error.restartRequired") }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
        switch result {
        case .notSent: throw disconnected
        case .refused: throw WorkerFailure("incompatible", "hades.error.unsupportedBuild")
        case .unknown: throw unknown
        case .released: break
        }
        func valid() -> Bool {
            ContinuousClock.now < deadline && current()?.same(owner.lifetime) == true &&
                session.binding == owner && ContinuousClock.now < deadline
        }
        // The provider must Ping the selected endpoint (peer, PID, helper and
        // game UUIDs), reject a tainted lease, and never bootstrap on failure.
        guard valid() else { throw disconnected }
        do {
            guard try verifiedPing(socketPath, owner.lifetime), valid() else { throw disconnected }
        } catch let failure as WorkerFailure { throw failure }
        catch { throw disconnected }

        // Python's initial observation comes from configure, which can install
        // hooks. Reserve its own marker before sending, even for default settings.
        let pending: RecoveryRequest
        do { pending = try journal.begin(owner.lifetime, method: "connect") }
        catch RecoveryFailure.unknown { throw WorkerFailure("restart_required", "hades.error.restartRequired") }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
        guard valid() else {
            guard (try? journal.finish(pending)) == true else { throw unknown }
            throw disconnected
        }
        let id = pending.dispatchID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard let receipt = try? configure(id), valid(), receipt.sequence > 0,
              let observation = try? Observation(receipt.bytes, id: id) else { throw unknown }
        let confirmation: [String: Any] = ["method": "connect", "ackId": id, "ackSequence": receipt.sequence,
                                           "connected": true, "heroId": observation.heroID]
        guard (try? journal.finish(pending, outcome: .confirmed, receipt: confirmation)) == true else { throw unknown }
        guard valid() else { throw lost }
        do { try receipt.acknowledge() } catch { throw lost }
        guard valid(), (try? journal.finish(pending)) == true else { throw lost }
        guard valid() else { throw disconnected }
        do { try session.observe(observation, for: owner, verifiedReady: observation.ready) }
        catch { throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error)) }
    }
}
