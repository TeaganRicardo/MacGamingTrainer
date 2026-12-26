import Foundation

/// Named copies of the sample's settings, in the files and with the commands every game uses.
struct ReferencePackProfiles {
    typealias Settings = (enabled: Bool, values: [String: Double])

    private let store: ProfileStore
    /// Nil for settings this Worker does not know.
    let settings: ([String: Any]) -> Settings?

    init(dataDirectory: URL, ranges: [String: ClosedRange<Double>], isNative: @escaping (String, Double) -> Bool) {
        let read = { (payload: [String: Any]) -> Settings? in
            guard payload.count == 2, let enabled = payload["enabled"] as? Bool, let raw = payload["values"] as? [String: Any],
                  Set(raw.keys) == Set(ranges.keys) else { return nil }
            let values = raw.compactMapValues { BackendFiles.number($0) }
            let known = ranges.allSatisfy { field, range in values[field].map { range.contains($0) || isNative(field, $0) } == true }
            return known ? (enabled, values) : nil
        }
        settings = read
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "settings", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            guard read(payload) != nil else { throw BackendStorageError.malformed }
            return payload
        }
    }

    func count() throws -> Int { try store.list().count }

    /// `apply` runs only for a profile that was read and accepted.
    func run(_ command: SelectedWorkerCommand?, params: [String: Any], current: Settings,
             apply: (Settings) -> Void) throws -> [String: Any] {
        let action: ProfileCommandAction = switch command {
        case .saveProfile: .save
        case .loadProfile: .load
        case .deleteProfile: .delete
        case .manageNewerProfile: .manageNewer
        default: .list
        }
        return try ProfileCommands.run(
            action: action, params: params, store: store, errors: Self.errors, repairingCorruptJSON: true,
            savePayload: { ["enabled": current.enabled, "values": current.values] },
            loadResult: { record in
                apply(settings(record["settings"] as! [String: Any])!)
                return ["profiles": try store.list(), "shortcuts": record["shortcuts"] ?? [:]]
            }
        )
    }

    private static let errors = ProfileCommandErrorMap(
        invalidName: { _, _ in WorkerFailure("profile_invalid", "referencePack.error.profileName") },
        invalidShortcuts: .invalid("shortcuts must be an object"),
        notFound: { _, _ in WorkerFailure("profile_not_found", "referencePack.error.profileMissing") },
        unsupportedSchema: { version, oversized in
            oversized || version.map { $0 > 1 } == true
                ? WorkerFailure("profile_unsupported_schema", "referencePack.error.profileNewer") : nil
        },
        malformed: nil, invalidPayload: nil,
        fallback: { error, _ in
            WorkerFailure("profile_unavailable", "referencePack.error.profileUnavailable", diagnostic: String(describing: error))
        }
    )
}
