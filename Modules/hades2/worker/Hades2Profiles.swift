import Foundation

/// Offline configuration for the Hades II worker. A preset snapshots durable
/// intent, never a live projection. Publish it only after desired-state commits.
final class Hades2Profiles {
    typealias Fields = [String: Any]
    private static let versions = 3...7
    private static let aliases = ["godMode": "invincibility", "applyNextRoomReward": "applyWorldExit"]
    private let profiles: ProfileStore
    private let legacy: Hades2LegacyData
    private let desired: VersionedDocumentStore
    private(set) var scan: Hades2DetachedScan
    private var writeFailure: WorkerFailure?
    var values: Fields = [:]
    var initialized = false
    var runtimeDirty = false
    var persistenceDirty = false
    var isWriteBlocked: Bool { legacy.desiredBlocked || writeFailure != nil }
    var isPreferenceDirty: Bool { runtimeDirty || persistenceDirty }

    init(directory: URL, home: URL, manifest: Fields, recovery: Fields?) throws {
        scan = try Hades2DetachedScan(home: home, manifest: manifest, recovery: recovery)
        legacy = Hades2LegacyData(directory: directory)
        desired = VersionedDocumentStore(path: directory.appendingPathComponent("desired-state.json"),
                                         versions: Hades2Preferences.versions, quarantineCorrupt: true)
        profiles = ProfileStore(root: directory.appendingPathComponent("profiles"), versions: Self.versions,
            payloadKey: "desired", slugLength: 24,
            payloadVersion: ("desiredSchemaVersion", Hades2Preferences.versions.upperBound),
            retiredActions: Set(Self.aliases.keys).union(["gardenQoL", "damageEnabled"]),
            quarantineCorrupt: true, futureError: { field, version in
                field == "newerPayloadVersion"
                    ? Self.schema("Profile desired-state", version, Hades2Preferences.versions.upperBound)
                    : Self.schema("Profile", version, Self.versions.upperBound)
            }, migrate: Self.migrate, normalize: Hades2Preferences.normalize)
        reload()
    }

    private static func migrate(_ raw: Fields, _ version: Int) -> Fields {
        var fields = raw
        if version == 3 {
            fields["desiredSchemaVersion"] = 3
            if raw["shortcuts"] != nil {
                let keys = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
                var shortcuts = Fields()
                for (action, value) in raw["shortcuts"] as? Fields ?? [:] {
                    guard action != ProfileShortcuts.marker, let digit = BackendFiles.integer(value),
                          keys.indices.contains(digit) else { continue }
                    shortcuts[action] = ["keyCode": keys[digit], "modifiers": (1 << 11) | (1 << 12),
                                         "keyLabel": String(digit)] as Fields
                }
                fields["shortcuts"] = shortcuts
            }
        } else if version == 4 {
            fields["desiredSchemaVersion"] = (raw["desired"] as? Fields)?["nextRoomRewardToken"] == nil ? 3 : 4
        }
        if var shortcuts = fields["shortcuts"] as? Fields {
            for (old, current) in aliases {
                if let value = shortcuts.removeValue(forKey: old), shortcuts[current] == nil { shortcuts[current] = value }
            }
            fields["shortcuts"] = shortcuts
        }
        return fields
    }

    private static func schema(_ kind: String, _ version: String, _ supported: Int, older: Bool = false) -> WorkerFailure {
        WorkerFailure("unsupported_schema", older ? "hades2.error.preferenceOlderFormat" : "hades2.error.preferenceNewerFormat",
                      arguments: [kind, version, String(supported)])
    }

    private func desiredFailure(_ error: Error, reading: Bool) -> WorkerFailure {
        if case BackendStorageError.unsupportedVersion(let version) = error {
            return Self.schema("desired-state", String(version), desired.versions.upperBound)
        }
        if case BackendStorageError.oversizedVersion = error,
           let data = try? BackendFiles.read(desired.path),
           let version = try? OpaqueProfile.oversizedSchema("schemaVersion", in: data) {
            return Self.schema("desired-state", version, desired.versions.upperBound)
        }
        return WorkerFailure("persistence_failed", reading ? "hades2.error.preferenceWriteBlocked" : "hades2.error.localWriteFailed",
                             diagnostic: BackendDiagnostic.detail(for: error))
    }

    func reload() {
        do {
            let stored = try desired.load()
            let document: Fields
            if var loaded = stored?.document {
                loaded.removeValue(forKey: "schemaVersion")
                document = loaded
            } else {
                document = [:]
            }
            values = try Hades2Preferences.normalize(document, stored?.version ?? desired.versions.upperBound)
            writeFailure = nil
            initialized = stored != nil
            runtimeDirty = stored != nil
            persistenceDirty = false
        } catch {
            values = (try? Hades2Preferences.normalize([:], 0)) ?? [:]
            writeFailure = desiredFailure(error, reading: true)
            initialized = false
        }
    }

    func observation(_ extra: Fields = [:]) -> WorkerReply {
        var state = Hades2Preferences.detached(values, version: scan.version, recovery: scan.recovery)
        if legacy.warning && !legacy.backupBlocked { state["warnings"] = ["hades2.warning.dataMigrationFailed"] }
        for (key, value) in scan.fields { state[key] = value }
        if legacy.backupBlocked {
            state["warnings"] = (state["warnings"] as? [String] ?? []) + ["hades2.warning.legacySettingsBackupFailed"]
        }
        for (key, value) in extra { state[key] = value }
        let target: Fields = scan.pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
        return WorkerReply(state, target: target)
    }

    func refresh(_ presence: Hades2Presence) throws -> WorkerReply {
        try scan.refresh(presence, migrationWarning: legacy.warning && !legacy.backupBlocked)
        return observation()
    }

    func markRuntimeImageRequired() {
        scan.markRuntimeImageRequired()
    }

    func refreshRecovery(from presence: Hades2Presence) {
        scan.refreshRecovery(from: presence)
    }

    func disconnected(refreshRecoveryFrom presence: Hades2Presence? = nil) -> WorkerReply {
        scan.disconnect(refreshRecoveryFrom: presence)
        return observation()
    }

    private func requireRollbackBackup() throws {
        if legacy.backupBlocked {
            throw WorkerFailure("persistence_failed", "hades2.error.legacySettingsBackupFailed")
        }
    }

    func commit(_ next: Fields) throws {
        try requireRollbackBackup()
        if legacy.desiredBlocked {
            throw WorkerFailure("persistence_failed", "hades2.error.localWriteFailed",
                                diagnostic: "Legacy desired-state migration is incomplete.")
        }
        if let writeFailure { throw writeFailure }
        do { try desired.save(next) }
        catch { throw desiredFailure(error, reading: false) }
        values = next
        initialized = true
        runtimeDirty = true
        persistenceDirty = false
    }

    func saveCurrent() throws {
        try requireRollbackBackup()
        if legacy.desiredBlocked {
            throw WorkerFailure("persistence_failed", "hades2.error.localWriteFailed",
                                diagnostic: "Legacy desired-state migration is incomplete.")
        }
        if let writeFailure { throw writeFailure }
        do {
            try desired.save(values)
            persistenceDirty = false
        } catch {
            persistenceDirty = true
            throw desiredFailure(error, reading: false)
        }
    }

    private static var profileErrors: ProfileCommandErrorMap {
        ProfileCommandErrorMap(
            invalidName: { action, params in
                let id = params["profileId"] as? String ?? ""
                let key: String
                if action == .manageNewer && (id.isEmpty || id.contains("/") || id.contains("\\") || id.contains("\0")) {
                    key = "profileNameSeparator"
                } else if let name = params["name"] as? String, action != .manageNewer || params["action"] as? String == "copy" {
                    key = name.contains("/") || name.contains("\\") ? "profileNameSeparator" : "profileNameLength"
                } else {
                    key = "profileNameInvalid"
                }
                return WorkerFailure("invalid_request", "hades2.error." + key)
            },
            invalidShortcuts: WorkerFailure("invalid_request", "hades2.error.profileShortcutsInvalid"),
            notFound: { _, _ in WorkerFailure("invalid_request", "hades2.error.profileNotFound") },
            unsupportedSchema: { version, _ in
                guard let version else { return nil }
                return Self.schema("Profile", String(version), Self.versions.upperBound, older: version < Self.versions.lowerBound)
            },
            malformed: WorkerFailure("invalid_request", "hades2.error.profileCorrupt"),
            invalidPayload: WorkerFailure("invalid_request", "hades2.error.profileCorrupt"),
            fallback: { error, writing in
                WorkerFailure("persistence_failed", writing ? "hades2.error.localWriteFailed" : "hades2.error.profileReadFailed",
                              diagnostic: BackendDiagnostic.detail(for: error))
            }
        )
    }

    func loadProfileForConnected(_ name: Any?) throws -> (name: Any, shortcuts: Any, profiles: [Fields]) {
        try ProfileCommands.translate(action: .load, params: ["name": name as Any], errors: Self.profileErrors) {
            let row = try profiles.load(name)
            try commit(row["desired"] as! Fields)
            runtimeDirty = true
            let list = try profiles.list()
            return (row["name"]!, row["shortcuts"]!, list)
        }
    }

    func run(_ action: SelectedWorkerCommand, _ params: Fields) throws -> WorkerReply {
        switch action {
        case .reloadPreferences:
            reload()
            return observation()
        case .resetDesired, .setDesired, .setBoonRarityDesired, .setGatheringDesired, .setChaosGateDesired:
            do {
                try commit(Hades2Preferences.applying(action, params, to: values))
                return observation()
            } catch let failure as WorkerFailure {
                throw failure
            } catch {
                throw Self.profileErrors.fallback(error, false)
            }
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            let mapped: ProfileCommandAction
            switch action {
            case .listProfiles: mapped = .list
            case .saveProfile: mapped = .save
            case .loadProfile: mapped = .load
            case .deleteProfile: mapped = .delete
            case .manageNewerProfile: mapped = .manageNewer
            default: preconditionFailure("Not a profile command")
            }
            var loadedObservation: WorkerReply?
            let result = try ProfileCommands.run(
                action: mapped,
                params: params,
                store: profiles,
                errors: Self.profileErrors,
                beforeWrite: { needsWrite in
                    if needsWrite { try self.requireRollbackBackup() }
                },
                savePayload: { self.values },
                saveResult: { clean, saved in
                    ["saved": true, "name": clean, "profiles": saved.profiles]
                },
                loadResult: { row in
                    try self.commit(row["desired"] as! Fields)
                    loadedObservation = self.observation([
                        "loadedProfile": row["name"]!,
                        "shortcuts": row["shortcuts"]!,
                        "profiles": try self.profiles.list(),
                    ])
                    return [:]
                },
                deleteResult: { clean, list in
                    ["deleted": true, "name": clean, "profiles": list]
                }
            )
            return loadedObservation ?? WorkerReply(result)
        default:
            preconditionFailure("Not a profile command")
        }
    }
}
