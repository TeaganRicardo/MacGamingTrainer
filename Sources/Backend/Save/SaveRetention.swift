import Foundation

private struct BackupPolicy {
    let maxCount: Int
    let maxBytes: Int
    // Empty when the limits were read; otherwise the reason they are unknown.
    let warning: String

    var valid: Bool { warning.isEmpty }
    var fields: SaveObject { ["maxCount": maxCount, "maxBytes": maxBytes] }

    init(warning: String = "") {
        self.warning = warning
        maxCount = 20
        maxBytes = 256 * 1024 * 1024
    }

    init(_ fields: SaveObject) throws {
        guard let count = BackendFiles.integer(fields["maxCount"]), let bytes = BackendFiles.integer(fields["maxBytes"]) else {
            throw SaveFailure.request("Invalid automatic backup limits.")
        }
        try self.init(maxCount: count, maxBytes: bytes)
    }

    init(maxCount count: Int, maxBytes bytes: Int) throws {
        guard (1...10000).contains(count), (1...9_007_199_254_740_991).contains(bytes) else {
            throw SaveFailure.request("Invalid automatic backup limits.")
        }
        warning = ""
        maxCount = count
        maxBytes = bytes
    }

    func exceeded(_ count: Int, _ bytes: Int) -> Bool { count > maxCount || bytes > maxBytes }
}

private func isNewerPolicy(_ document: SaveObject) -> Bool {
    if let value = document["schemaVersion"] as? NSNumber { return value.doubleValue > 1 }
    return (try? BackendFiles.newerVersion(of: document, than: 1)) != nil
}

private func eligible(_ row: SaveObject) -> Bool {
    row["valid"] as? Bool == true && row["origin"] as? String == "automaticPreEdit"
        && row["retentionEligible"] as? Bool == true && row["protected"] as? Bool == false
}

extension CoreSaveService {
    private var policyURL: URL { saveRoot.appendingPathComponent("automatic-backup-policy.json") }

    private func policy() -> BackupPolicy {
        do {
            guard let info = try saveStat(policyURL) else { return BackupPolicy() }
            guard info.saveKind == S_IFREG else { return BackupPolicy(warning: "policy_invalid") }
            let value = try BackendFiles.versionedJSON(SaveDirectory(root: saveRoot).read(policyURL.lastPathComponent), through: 1)
            if isNewerPolicy(value) { return BackupPolicy(warning: "policy_newer") }
            guard try BackendFiles.schemaVersion(value) == 1 else { return BackupPolicy(warning: "policy_invalid") }
            return try BackupPolicy(value)
        } catch {
            return BackupPolicy(warning: "policy_invalid")
        }
    }

    func configureRetention(_ params: SaveObject) throws -> SaveObject {
        try persistRetention(BackupPolicy(params))
    }

    func configureRetention(maxCount: Int, maxBytes: Int) throws -> SaveObject {
        try persistRetention(BackupPolicy(maxCount: maxCount, maxBytes: maxBytes))
    }

    private func persistRetention(_ policy: BackupPolicy) throws -> SaveObject {
        _ = try ensureStorage(create: true)
        let directory = try SaveDirectory(root: saveRoot)
        func checkDestination() throws {
            try directory.verify()
            guard let info = try saveStat(policyURL) else { return }
            guard info.saveKind == S_IFREG else { throw SaveFailure.invalid("Unsafe backup policy.") }
            let raw = try directory.read(policyURL.lastPathComponent)
            // Explicit configuration may repair malformed settings but never downwrites a future version.
            if let prior = try? BackendFiles.versionedJSON(raw, through: 1), isNewerPolicy(prior) {
                throw SaveFailure.newer("host.save.error.newerPolicy", "\(prior["schemaVersion"]!)")
            }
        }
        try checkDestination()
        var document = policy.fields
        document["schemaVersion"] = 1
        // Only publication must exclude a cleanup using the previous limits.
        // A pending restore need not be read, changed or cancelled.
        var owner: SaveDirectory?
        defer { if let owner { _ = flock(owner.fd, LOCK_UN) } }
        try writeSaveJSON(document, at: policyURL) {
            owner = try ownRestore()
            try checkDestination()
        }
        retentionWarning = ""
        return policy.fields
    }

    func retentionState(rows: [SaveObject], recovery: [URL], interrupted: [SaveObject]) -> (policy: SaveObject, usage: [String: Int]) {
        let policy = policy()
        var usage = [String: Int]()
        func record(_ prefix: String, _ group: [SaveObject]) {
            usage[prefix + "Count"] = group.count
            usage[prefix + "Bytes"] = group.compactMap { $0["storageBytes"] as? Int }.reduce(0, +)
        }
        let automatic = rows.filter(eligible)
        record("snapshot", rows)
        record("automatic", automatic)
        record("protected", rows.filter { $0["origin"] as? String == "automaticPreEdit" && !eligible($0) })
        record("manual", rows.filter { ["manual", "preRestore"].contains($0["origin"] as? String ?? "") })
        record("unclassified", rows.filter { $0["origin"] as? String == "unclassified" })
        usage["unknownSnapshotSizes"] = rows.filter { $0["storageBytes"] is NSNull }.count
        record("interrupted", interrupted)
        usage["unknownInterruptedSizes"] = interrupted.filter { $0["storageBytes"] is NSNull }.count
        let known = recovery.compactMap(SaveSnapshot.storageBytes)
        usage["recoveryBytes"] = known.reduce(0, +)
        usage["recoveryCount"] = recovery.count
        usage["unknownRecoverySizes"] = recovery.count - known.count
        var retention = policy.fields
        retention["minimumCount"] = 1
        retention["policyValid"] = policy.valid
        // Limits that could not be read are not a budget to exceed.
        retention["overBudget"] = policy.valid && policy.exceeded(automatic.count, usage["automaticBytes"]!)
        retention["usageComplete"] = automatic.allSatisfy { $0["storageBytes"] is Int }
        retention["warning"] = policy.valid ? retentionWarning : policy.warning
        return (retention, usage)
    }

    // Only a verified edit allows eviction. Neither a maintenance failure nor a
    // pending recovery can turn a committed edit back into a failed operation.
    func afterSuccessfulEdit(_ id: String) -> SaveObject {
        var deleted = [String]()
        retentionWarning = ""
        do {
            // Marking this checkpoint and deciding which others to retire
            // must not interleave with another Worker's rename or protection.
            let owner = try ownRestore()
            defer { _ = flock(owner.fd, LOCK_UN) }
            _ = try updateSnapshot(id, ownedBy: owner) { manifest in
                guard manifest["origin"] as? String == "automaticPreEdit" else {
                    throw SaveFailure.invalid("Wrong checkpoint origin.")
                }
                manifest["retentionEligible"] = true
            }
            let policy = policy()
            let staged = try stagedState()

            func trim() throws {
                // Resolve recovery first. Protection can change during a
                // provider callback, and blocked cleanup needs no full scan.
                let rows = try snapshotRows().filter(eligible)
                let sizes = rows.compactMap { $0["storageBytes"] as? Int }
                guard sizes.count == rows.count else { retentionWarning = "usage_unavailable"; return }
                guard rows.contains(where: { $0["id"] as? String == id }) else { retentionWarning = "cleanup_failed"; return }
                func order(_ row: SaveObject) -> (UInt64, String) {
                    (UInt64(row["createdAtNs"] as! String) ?? 0, row["id"] as! String)
                }
                var count = rows.count, bytes = sizes.reduce(0, +)
                for row in rows.sorted(by: { order($0) < order($1) }) {
                    guard count > 1, policy.exceeded(count, bytes) else { break }
                    let old = row["id"] as! String
                    if old == id || staged.ids.contains(old) { continue }
                    let reviewed = try openSnapshot(old)
                    if eligible(reviewed.item.row) {
                        // The file may have been replaced outside this Worker
                        // during recovery checks or snapshot verification.
                        let current = self.policy()
                        guard current.valid else { retentionWarning = current.warning; break }
                        guard current.exceeded(count, bytes) else { break }
                        _ = try deleteSnapshot(old, reviewed: reviewed)
                        deleted.append(old)
                    }
                    // A newly protected copy also left the eligible budget.
                    count -= 1
                    bytes -= row["storageBytes"] as! Int
                }
            }
            // The backups that a newer version's queued restore needs are unknown here.
            let unresolvedRestore = staged.pending?["indeterminate"] as? Bool == true
                || staged.pending?["newerSchemaVersion"] != nil
            if !policy.valid { retentionWarning = policy.warning }
            else if try unresolvedRestore || !unresolved().isEmpty { retentionWarning = "recovery_pending" }
            else { try trim() }
        } catch let failure as SaveFailure where failure.code == "save_busy" {
            retentionWarning = "recovery_pending"
        } catch {
            retentionWarning = "cleanup_failed"
            NSLog("Save backup maintenance failed: %@", SaveFailure.diagnostic(for: error))
        }
        return ["deletedIds": deleted, "warning": retentionWarning]
    }
}
