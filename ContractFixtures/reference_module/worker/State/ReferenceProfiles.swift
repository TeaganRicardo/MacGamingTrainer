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

    func dispatch(_ command: String, params: [String: Any], enabled: inout Bool, scale: inout Double, chance: inout Double) throws -> [String: Any] {
        do {
            let name = params["name"]
            switch SelectedWorkerCommand(rawValue: command) {
            case .saveProfile:
                var features: [String: Any] = ["enabled": enabled]
                if scale != SelectedWorkerCommand.SampleScale.defaultValue { features["sampleScale"] = scale }
                if chance != SelectedWorkerCommand.SampleChance.defaultValue { features["sampleChance"] = chance }
                return ["profiles": try store.save(name, payload: features, shortcuts: params["shortcuts"])]
            case .deleteProfile:
                return ["profiles": try store.delete(name)]
            case .loadProfile:
                let record = try store.load(name)
                let features = record["features"] as! [String: Any]
                enabled = features["enabled"] as! Bool
                scale = Self.number(features["sampleScale"]) ?? SelectedWorkerCommand.SampleScale.defaultValue
                chance = Self.number(features["sampleChance"]) ?? SelectedWorkerCommand.SampleChance.defaultValue
                return ["profiles": try store.list(), "shortcuts": record["shortcuts"]!]
            default:
                return ["profiles": try store.list()]
            }
        } catch ProfileFailure.invalidName {
            throw WorkerFailure("profile_invalid", "referenceFixture.error.profileInvalid")
        } catch ProfileFailure.invalidShortcuts {
            throw WorkerFailure("invalid_value", "referenceFixture.error.invalidValue")
        } catch ProfileFailure.notFound {
            throw WorkerFailure("profile_not_found", "referenceFixture.error.profileNotFound")
        } catch BackendStorageError.unsupportedVersion(let version) where version > store.versions.upperBound {
            throw WorkerFailure("profile_unsupported_schema", "referenceFixture.error.profileNewerFormat")
        } catch {
            if command == "save_profile" || command == "delete_profile" {
                throw WorkerFailure("profile_write_failed", "referenceFixture.error.profileWriteFailed",
                                    diagnostic: String(describing: error))
            }
            throw WorkerFailure("profile_read_failed", "referenceFixture.error.profileReadFailed",
                                diagnostic: String(describing: error))
        }
    }
}
