import Foundation

/// A worker may release and reacquire a session while the same game is
/// loading. Changing the session must not clear a failed preference write.
final class HadesLockRecovery {
    private var pending: (owner: ProcessLifetime, failure: WorkerFailure)?

    func record(_ failure: WorkerFailure, for owner: ProcessLifetime) {
        pending = (owner, failure)
    }

    func failure(for owner: ProcessLifetime) -> WorkerFailure? {
        guard let pending, !owner.replaces(pending.owner) else { return nil }
        return pending.failure
    }

    func reconcile(_ owner: ProcessLifetime) {
        if let pending, owner.same(pending.owner) { self.pending = nil }
    }
}

extension HadesColdConnect {
    /// During loading the pending profile and current resource locks may differ.
    /// Validate the resident delta against its own snapshot, but apply just the
    /// selected key to durable intent after acknowledgement.
    func changePermanentLock(
        resource: String, locked: Bool, expectedOwner: String?, requestID: String, preferences: VersionedDocumentStore,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        onPersistenceFailure: (WorkerFailure) -> Void,
        dispatch: (String, String, HadesPreferences.Fields) throws -> Receipt
    ) throws -> Observation {
        guard HadesPreferences.resources.contains(resource) else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        guard let before = observed, before.hasLoadedResources else {
            throw WorkerFailure("runtime_not_ready", "hades.error.resourcesNotReady")
        }
        guard let expectedOwner, before.resourceOwnerMatches(expectedOwner) else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        guard before.hasValidLocks, let previous = try? HadesPreferences.resourceLocks(before.fields["resourceLocks"]) else {
            throw WorkerFailure("debugger_protocol", "hades.error.connectionReplyInvalid")
        }
        var desired = try HadesPreferences.load(from: preferences)
        var locks = try HadesPreferences.resourceLocks(desired["resourceLocks"])
        let method = SelectedWorkerCommand.lockResource.rawValue
        let result = try perform(method, scope: .loadedSave, requestID: requestID, deadline: deadline, current: current,
            validate: { row in
                guard row.resourceOwnerMatches(expectedOwner), row.hasValidLocks,
                      let actual = try? HadesPreferences.resourceLocks(row.fields["resourceLocks"]),
                      (actual[resource] != nil) == locked else { return false }
                var expected = previous
                expected[resource] = actual[resource]
                guard actual == expected else { return false }
                if let value = actual[resource] {
                    guard let counts = row.fields["resources"] as? HadesPreferences.Fields,
                          let count = try? HadesPreferences.number(counts[resource], 0...1_000_000_000, integral: true),
                          count == Double(value) else { return false }
                }
                locks[resource] = actual[resource]
                return true
            }, dispatch: { try dispatch($0, method, ["resource": resource, "locked": locked,
                                                    "expectedResourceOwner": expectedOwner]) })
        desired["resourceLocks"] = locks
        do { try HadesPreferences.save(desired, to: preferences) }
        catch let failure as WorkerFailure {
            // A write can report an error after publishing. Only a complete
            // document matching the merged intent confirms persistence.
            if let saved = try? HadesPreferences.existing(from: preferences),
               (saved as NSDictionary).isEqual(to: desired) { return result }
            onPersistenceFailure(failure)
            throw failure
        }
        return result
    }

    /// Permanent balances belong to the exact observed loaded save, not a Hero
    /// or a run. The same resident can adopt another GameState/inventory.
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
        let expectedOwner = params["expectedResourceOwner"] as? String
        guard let expectedOwner, before.resourceOwnerMatches(expectedOwner) else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        let previous = try HadesPreferences.load(from: preferences)
        guard before.hasValidLocks, let locks = try? HadesPreferences.resourceLocks(before.fields["resourceLocks"]),
              let durable = try? HadesPreferences.resourceLocks(previous["resourceLocks"]), locks == durable,
              let counts = before.fields["resources"] as? HadesPreferences.Fields,
              let count = try? HadesPreferences.number(counts[resource], 0...Double.greatestFiniteMagnitude),
              locks[resource].map({ Double($0) == count }) ?? true else {
            throw WorkerFailure("debugger_protocol", "hades.error.connectionReplyInvalid")
        }
        let method = SelectedWorkerCommand.setResource.rawValue
        let arguments: HadesPreferences.Fields = ["resource": resource, "value": Int(value), "requestId": requestID,
                                                 "expectedResourceOwner": expectedOwner]
        let locked = locks[resource] != nil
        var next = previous
        let result = try perform(method, scope: .loadedSave, requestID: requestID, deadline: deadline, current: current, validate: { row in
            guard row.resourceOwnerMatches(expectedOwner), row.hasValidLocks,
                  let observed = try? HadesPreferences.resourceLocks(row.fields["resourceLocks"]),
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
                guard before.ready, result.ready, before.heroID.utf8.elementsEqual(result.heroID.utf8),
                      let metricOwner = result.metricOwner else {
                    detach()
                    throw error
                }
                let rollbackTarget: HadesPreferences.Fields = ["heroId": result.heroID, "metricOwner": metricOwner]
                _ = try restoreLocks(previous, deadline: deadline, current: current, validate: { row in
                    row.resourceOwnerMatches(expectedOwner) && row.metricTargetMatches(rollbackTarget)
                }) { id, params in
                    var scoped = params
                    scoped["target"] = rollbackTarget
                    scoped["expectedResourceOwner"] = expectedOwner
                    return try dispatch(id, "configure_locks", scoped)
                }
                throw error
            }
        }
        let actual = (result.fields["resources"] as! HadesPreferences.Fields)[resource] as! NSNumber
        try Self.requireValueReadback(actual: actual.doubleValue, requested: value)
        return result
    }
}
