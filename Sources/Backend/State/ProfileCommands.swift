import Foundation

enum ProfileCommandAction {
    case list
    case save
    case load
    case delete
    case manageNewer
}

struct ProfileCommandErrorMap {
    let invalidName: (_ action: ProfileCommandAction, _ params: [String: Any]) -> WorkerFailure
    let invalidShortcuts: WorkerFailure
    let notFound: (_ action: ProfileCommandAction, _ params: [String: Any]) -> WorkerFailure
    let unsupportedSchema: (_ version: Int?, _ oversized: Bool) -> WorkerFailure?
    let malformed: WorkerFailure?
    let invalidPayload: WorkerFailure?
    let fallback: (_ error: Error, _ writing: Bool) -> WorkerFailure
}

/// Shared dispatch and error translation for `list_profiles`, `save_profile`,
/// `load_profile`, `delete_profile`, and `manage_newer_profile`. Modules keep
/// ownership of their reply wire envelopes, schema normalization, and error codes.
enum ProfileCommands {
    static func translate<T>(
        action: ProfileCommandAction,
        params: [String: Any],
        errors: ProfileCommandErrorMap,
        _ work: () throws -> T
    ) throws -> T {
        do {
            return try work()
        } catch let failure as WorkerFailure {
            throw failure
        } catch ProfileFailure.invalidName {
            throw errors.invalidName(action, params)
        } catch ProfileFailure.invalidShortcuts {
            throw errors.invalidShortcuts
        } catch ProfileFailure.notFound {
            throw errors.notFound(action, params)
        } catch BackendStorageError.unsupportedVersion(let version) {
            if let mapped = errors.unsupportedSchema(version, false) { throw mapped }
            throw errors.fallback(BackendStorageError.unsupportedVersion(version), isWriting(action, params))
        } catch BackendStorageError.oversizedVersion {
            if let mapped = errors.unsupportedSchema(nil, true) { throw mapped }
            throw errors.fallback(BackendStorageError.oversizedVersion, isWriting(action, params))
        } catch BackendStorageError.malformed {
            if let mapped = errors.malformed { throw mapped }
            throw errors.fallback(BackendStorageError.malformed, isWriting(action, params))
        } catch BackendStorageError.fileChanged where params["expectedProfileRevision"] != nil {
            throw WorkerFailure("profile_changed", "host.profile.revisionChanged")
        } catch BackendStorageError.invalidPayload {
            if let mapped = errors.invalidPayload { throw mapped }
            throw errors.fallback(BackendStorageError.invalidPayload, isWriting(action, params))
        } catch {
            throw errors.fallback(error, isWriting(action, params))
        }
    }

    static func run(
        action: ProfileCommandAction,
        params: [String: Any],
        store: ProfileStore,
        errors: ProfileCommandErrorMap,
        repairingCorruptJSON: Bool = false,
        beforeWrite: (_ writing: Bool) throws -> Void = { _ in },
        savePayload: () throws -> [String: Any],
        saveResult: (_ name: String, _ saved: (profiles: [[String: Any]], recovery: URL?)) -> [String: Any] = { _, saved in
            var result: [String: Any] = ["profiles": saved.profiles]
            if let path = saved.recovery?.path { result["profileRecoveryPath"] = path }
            return result
        },
        loadResult: (_ record: [String: Any]) throws -> [String: Any],
        deleteResult: (_ name: String, _ profiles: [[String: Any]]) -> [String: Any] = { _, profiles in
            ["profiles": profiles]
        }
    ) throws -> [String: Any] {
        try translate(action: action, params: params, errors: errors) {
            let name = params["name"]
            switch action {
            case .list:
                let protectsRevision = params["profileRevisionProtection"] as? Bool == true
                var result: [String: Any] = ["profiles": try store.list(includeRevision: protectsRevision)]
                if protectsRevision { result["profileRevisionProtection"] = true }
                return result
            case .save:
                let revision = try expectedRevision(params)
                try beforeWrite(true)
                let payload = try savePayload()
                let saved = try store.save(name, payload: payload, shortcuts: params["shortcuts"],
                                           repairingCorruptJSON: repairingCorruptJSON, expectedRevision: revision)
                return saveResult(try ProfileStore.name(name), saved)
            case .load:
                let record = try store.load(name)
                return try loadResult(record)
            case .delete:
                let revision = try expectedRevision(params)
                try beforeWrite(true)
                let profiles = try store.delete(name, expectedRevision: revision)
                return deleteResult(try ProfileStore.name(name), profiles)
            case .manageNewer:
                let subaction = params["action"] as? String ?? ""
                let revision = try expectedRevision(params)
                try beforeWrite(subaction != "export")
                return try store.manageNewer(
                    action: subaction,
                    identifier: params["profileId"] as? String ?? "",
                    name: name, expectedRevision: revision,
                    includeRevision: params["profileRevisionProtection"] as? Bool == true
                )
            }
        }
    }

    private static func expectedRevision(_ params: [String: Any]) throws -> String? {
        guard let raw = params["expectedProfileRevision"] else { return nil }
        guard let revision = raw as? String, BackendProfileRevision.isCondition(revision) else {
            throw BackendStorageError.invalidPayload
        }
        return revision
    }

    private static func isWriting(_ action: ProfileCommandAction, _ params: [String: Any]) -> Bool {
        action == .save || action == .delete || (action == .manageNewer && params["action"] as? String != "export")
    }
}
