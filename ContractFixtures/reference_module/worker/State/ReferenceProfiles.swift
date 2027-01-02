import CoreFoundation
import Foundation

struct ReferenceProfiles {
    private let store: ProfileStore

    static func number(_ raw: Any?) -> Double? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    init(dataDirectory: URL) {
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "features", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            let enabled = payload["enabled"] ?? SelectedWorkerCommand.SampleFeature.defaultValue
            guard let value = enabled as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw BackendStorageError.malformed
            }
            var result: [String: Any] = ["enabled": value.boolValue]
            for (key, bounds) in [("sampleScale", SelectedWorkerCommand.SampleScale.bounds),
                                  ("sampleChance", SelectedWorkerCommand.SampleChance.bounds)] {
                if let raw = payload[key] {
                    guard let number = Self.number(raw), bounds.contains(number) else { throw BackendStorageError.malformed }
                    result[key] = number
                }
            }
            return result
        }
    }

    func count() throws -> Int { try store.list().count }

    struct Result {
        let rows: [[String: Any]]
        var shortcuts: [String: Any]? = nil
        var profileBytes: String? = nil
        var profileRevisionProtection: Bool? = nil

        var fields: [String: Any] {
            if let profileBytes { return ["profileBytes": profileBytes] }
            var fields: [String: Any] = ["profiles": rows]
            fields["shortcuts"] = shortcuts
            fields["profileRevisionProtection"] = profileRevisionProtection
            return fields
        }

        func typedRows() throws -> [BackendProfileEntry] {
            try rows.map { row in
                guard let id = row["id"] as? String, let name = row["name"] as? String,
                      let updatedAt = row["updatedAt"] as? String else {
                    throw BackendStorageError.malformed
                }
                return BackendProfileEntry(id: id, name: name, updatedAt: updatedAt,
                    newerSchemaVersion: row["newerSchemaVersion"] as? String,
                    newerPayloadVersion: row["newerPayloadVersion"] as? String,
                    shortcuts: try (row["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init),
                    revision: row["revision"] as? String)
            }
        }
    }

    func dispatch(_ command: String, params: [String: Any], enabled: inout Bool, scale: inout Double, chance: inout Double) throws -> Result {
        let mapped: ProfileCommandAction
        switch SelectedWorkerCommand(rawValue: command) {
        case .saveProfile: mapped = .save
        case .deleteProfile: mapped = .delete
        case .loadProfile: mapped = .load
        case .manageNewerProfile: mapped = .manageNewer
        default: mapped = .list
        }
        var output = Result(rows: [])
        let result = try ProfileCommands.run(
            action: mapped,
            params: params,
            store: store,
            errors: Self.errors(for: store),
            savePayload: {
                var features: [String: Any] = ["enabled": enabled]
                if scale != SelectedWorkerCommand.SampleScale.defaultValue { features["sampleScale"] = scale }
                if chance != SelectedWorkerCommand.SampleChance.defaultValue { features["sampleChance"] = chance }
                return features
            },
            saveResult: { _, saved in
                output = Result(rows: saved.profiles)
                return [:]
            },
            loadResult: { record in
                let features = record["features"] as! [String: Any]
                enabled = features["enabled"] as! Bool
                scale = BackendFiles.number(features["sampleScale"]) ?? SelectedWorkerCommand.SampleScale.defaultValue
                chance = BackendFiles.number(features["sampleChance"]) ?? SelectedWorkerCommand.SampleChance.defaultValue
                output = Result(rows: try store.list(), shortcuts: record["shortcuts"] as? [String: Any])
                return [:]
            },
            deleteResult: { _, profiles in
                output = Result(rows: profiles)
                return [:]
            }
        )
        switch mapped {
        case .list:
            return Result(rows: result["profiles"] as? [[String: Any]] ?? [],
                          profileRevisionProtection: result["profileRevisionProtection"] as? Bool)
        case .manageNewer:
            return Result(rows: result["profiles"] as? [[String: Any]] ?? [],
                          profileBytes: result["profileBytes"] as? String)
        case .save, .load, .delete:
            return output
        }
    }

    private static func errors(for store: ProfileStore) -> ProfileCommandErrorMap {
        ProfileCommandErrorMap(
            invalidName: { _, _ in WorkerFailure("profile_invalid", "referenceFixture.error.profileInvalid") },
            invalidShortcuts: WorkerFailure("invalid_value", "referenceFixture.error.invalidValue"),
            notFound: { _, _ in WorkerFailure("profile_not_found", "referenceFixture.error.profileNotFound") },
            unsupportedSchema: { version, oversized in
                guard oversized || version.map({ $0 > store.versions.upperBound }) == true else { return nil }
                return WorkerFailure("profile_unsupported_schema", "referenceFixture.error.profileNewerFormat")
            },
            malformed: nil,
            invalidPayload: WorkerFailure("profile_read_failed", "referenceFixture.error.profileReadFailed"),
            fallback: { error, writing in
                WorkerFailure(writing ? "profile_write_failed" : "profile_read_failed",
                              writing ? "referenceFixture.error.profileWriteFailed" : "referenceFixture.error.profileReadFailed",
                              diagnostic: String(describing: error))
            }
        )
    }
}
