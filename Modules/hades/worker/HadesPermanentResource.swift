import Foundation

extension HadesColdConnect {
    /// Like the resident, this uses the loaded GameState, not a Hero target.
    /// The status protocol does not identify individual save slots.
    func editPermanentResource(
        params: HadesPreferences.Fields, requestID: String, preferences: VersionedDocumentStore,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        dispatch: (String, String, HadesPreferences.Fields) throws -> Receipt
    ) throws -> Observation {
        guard let before = observed, isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        guard let resource = params["resource"] as? String, HadesPreferences.resources.contains(resource),
              let value = try? HadesPreferences.number(params["value"], 0...1_000_000_000, integral: true),
              WorkerRouter.validID(requestID) != nil else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        guard before.hasLoadedResources else {
            throw WorkerFailure("runtime_not_ready", "hades.error.resourcesNotReady")
        }
        let previous = try HadesPreferences.load(from: preferences)
        guard before.hasValidLocks, let locks = try? HadesPreferences.resourceLocks(before.fields["resourceLocks"]),
              let durable = try? HadesPreferences.resourceLocks(previous["resourceLocks"]), locks == durable,
              let counts = before.fields["resources"] as? HadesPreferences.Fields,
              let count = try? HadesPreferences.number(counts[resource], 0...Double.greatestFiniteMagnitude),
              locks[resource].map({ Double($0) == count }) ?? true else {
            throw WorkerFailure("debugger_protocol", "hades.error.debuggerProtocol")
        }
        let method = SelectedWorkerCommand.setResource.rawValue
        let arguments: HadesPreferences.Fields = ["resource": resource, "value": Int(value), "requestId": requestID]
        let locked = locks[resource] != nil
        var next = previous
        let result = try perform(method, scope: .loadedSave, requestID: requestID, deadline: deadline, current: current, validate: { row in
            guard row.hasValidLocks, let observed = try? HadesPreferences.resourceLocks(row.fields["resourceLocks"]),
                  let balances = row.fields["resources"] as? HadesPreferences.Fields,
                  let balance = try? HadesPreferences.number(balances[resource], 0...1_000_000_000, integral: true),
                  !locked || balance == value else { return false }
            // Unlocked balances are observations: the game can adjust a
            // requested amount. A fixed lock must advance to the exact value.
            var expected = locks
            if locked { expected[resource] = Int(value) }
            guard observed == expected else { return false }
            next["resourceLocks"] = observed
            return true
        }, dispatch: { try dispatch($0, method, arguments) })
        if locked {
            do { try HadesPreferences.save(next, to: preferences) }
            catch {
                // Never send a Hero-wide rollback to a missing or different
                // Hero. Reconnect can reconcile the durable document later.
                guard before.ready, result.ready, before.heroID.utf8.elementsEqual(result.heroID.utf8) else {
                    detach()
                    throw error
                }
                _ = try restoreLocks(previous, deadline: deadline, current: current) {
                    try dispatch($0, "configure_locks", $1)
                }
                throw error
            }
        }
        return result
    }
}
