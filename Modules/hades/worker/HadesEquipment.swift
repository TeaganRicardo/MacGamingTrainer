import CoreFoundation
import Foundation

extension HadesColdConnect {
    /// The provider owns pacing and bounds each exchange by the caller's
    /// deadline. Polling can never resubmit an equipment change.
    enum TraitStep {
        case submit(SelectedWorkerCommand, [String: Any])
        case poll
    }

    /// Connected traits, equipment and the direct sell-menu operation.
    /// None is a durable preference. Only the resident owns what changed.
    func traitAction(
        _ action: SelectedWorkerCommand, params: [String: Any], requestID: String, catalog: HadesCatalog,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        exchange: (String, TraitStep) throws -> Receipt
    ) throws -> Observation {
        guard ready, let previous = observed, isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        guard let target = params["target"] as? [String: Any],
              let hero = target["heroId"] as? String, !hero.isEmpty else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        guard hero.utf8.elementsEqual(previous.heroID.utf8) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTarget")
        }
        var values: [String: Any] = ["target": ["heroId": hero], "requestId": requestID]
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        guard WorkerRouter.validID(requestID) != nil else { throw invalid }
        let validate: (Observation) -> Bool
        let noOpOwner: String?
        switch action {
        case .openSellTraits:
            guard previous.scene == "run" else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            guard previous.fields["canOpenSellTraits"] as? Bool == true else {
                throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
            }
            return try perform(action.rawValue, requestID: requestID, deadline: deadline, current: current,
                validate: { $0.scene == "run" && $0.fields["canOpenSellTraits"] as? Bool == false },
                dispatch: { try exchange($0, .submit(action, values)) })
        case .addTrait:
            guard let name = params["trait"] as? String, let entry = catalog.traitEntry(name),
                  let kind = entry["kind"] as? String, ["keepsake", "companion"].contains(kind),
                  entry["acquirable"] as? Bool != false,
                  let rarity = params["rarity"] as? String,
                  (entry["rarities"] as? [String])?.contains(rarity) == true,
                  (try? HadesPreferences.number(params["level"], 1...1)) != nil else { throw invalid }
            values["trait"] = name
            values["rarity"] = rarity
            values["level"] = 1
            noOpOwner = (previous.fields["traits"] as? [[String: Any]])?.first {
                $0["name"] as? String == name && $0["rarity"] as? String == rarity
            }?["instanceId"] as? String
            validate = { observation in
                guard let traits = observation.fields["traits"] as? [[String: Any]] else { return false }
                let slot = traits.filter { row in
                    guard let id = row["name"] as? String else { return false }
                    return catalog.traitEntry(id)?["kind"] as? String == kind
                }
                guard slot.count == 1, let item = slot.first else { return false }
                return item["name"] as? String == name && item["rarity"] as? String == rarity &&
                    (item["instanceId"] as? String)?.isEmpty == false &&
                    (try? HadesPreferences.number(item["level"], 1...1)) != nil
            }
        case .updateTrait, .removeTrait, .expireTrait, .setTraitUses, .refreshTrait:
            let edit = try HadesTraitEdit(action, params: params, previous: previous, catalog: catalog)
            values.merge(edit.values) { _, new in new }
            validate = edit.confirmed
            noOpOwner = edit.noOpOwner
        default: throw invalid
        }
        return try perform(action.rawValue, requestID: requestID, deadline: deadline, current: current,
            validate: validate, dispatch: { id in
                let submitted = try exchange(id, .submit(action, values))
                return try traitCompletion(submitted, id: id, action: action, noOpOwner: noOpOwner,
                    deadline: deadline, current: current, poll: { try exchange(id, .poll) })
            })
    }

    private func traitCompletion(
        _ submitted: Receipt, id: String, action: SelectedWorkerCommand, noOpOwner: String?,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        poll: () throws -> Receipt
    ) throws -> Receipt {
        let unknown = BackendStorageError.malformed
        var frame = submitted
        var running = false
        var sawMutation = false
        while frame.sequence > 0, isCurrent(deadline: deadline, current: current) {
            let raw = try BackendFiles.json(frame.bytes)
            guard raw["id"] as? String == id, let state = raw["state"] as? String,
                  let started = raw["mutationStarted"] as? NSNumber, CFGetTypeID(started) == CFBooleanGetTypeID(),
                  !sawMutation || started.boolValue else { throw unknown }
            // A no-op can finish without ever starting a mutation. Once observed,
            // however, mutationStarted cannot be withdrawn by a later frame.
            sawMutation = started.boolValue
            switch state {
            case "pending", "running":
                guard raw["result"] == nil, raw["error"] == nil,
                      state == "running" || (!running && !started.boolValue) else { throw unknown }
                running = state == "running"
                // A transport failure after submit cannot veto the original action,
                // even if the separate poll itself was definitely not sent.
                guard (try? frame.acknowledge()) != nil, isCurrent(deadline: deadline, current: current),
                      let next = try? poll() else { throw unknown }
                frame = next
            case "complete":
                // Normalize only a matching completion. The shared reader
                // verifies the owner and journals confirmation before ACK.
                guard let result = raw["result"] as? [String: Any], raw["error"] == nil else { throw unknown }
                if started.boolValue {
                    // Native re-equipping rebuilds the selected instance.
                    if let noOpOwner, let rows = result["traits"] as? [[String: Any]],
                       rows.contains(where: { $0["instanceId"] as? String == noOpOwner }) { throw unknown }
                } else {
                    guard noOpOwner != nil else { throw unknown }
                    // A legitimate unstarted success did not acquire a new
                    // instance or change the owner's existing trait set.
                    guard let old = observed?.fields["traits"] as? NSArray,
                          let new = result["traits"] as? NSArray, old.isEqual(new) else { throw unknown }
                }
                let bytes = try JSONSerialization.data(withJSONObject: [
                    "__mgtReceipt": ["id": id, "method": action.rawValue], "result": result,
                ])
                return Receipt(bytes: bytes, sequence: frame.sequence, acknowledge: frame.acknowledge)
            case "cancelled", "error":
                guard !running, !started.boolValue, raw["result"] == nil else { throw unknown }
                let reason: Refusal.Reason
                if state == "cancelled" && raw["error"] == nil {
                    reason = .cancelledBeforeStart
                } else {
                    // Lua assertions can prefix a known refusal with source:line.
                    guard state == "error", let detail = raw["error"] as? String else { throw unknown }
                    switch detail.components(separatedBy: ": ").last {
                    case "hades.error.staleTarget": reason = .staleTarget
                    case "hades.error.staleTrait": reason = .staleTrait
                    case "hades.error.unsupportedTrait": reason = .unsupportedTrait
                    case "hades.error.invalidValue": reason = .invalidValue
                    default: throw unknown
                    }
                }
                guard (try? frame.acknowledge()) != nil else { throw unknown }
                throw Refusal(id: id, reason: reason)
            default: throw unknown
            }
        }
        throw unknown
    }
}
