import Foundation

/// Profiles and in-memory restoration share the exact same admissible choices.
/// A profile never contains a last-known character, reading or refill request.
struct LiesOfPProfiles {
    private let store: ProfileStore

    init(dataDirectory: URL) {
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "settings", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            guard let settings = try LiesOfPSettings(fields: payload.mapValues(BackendValue.init)) else {
                throw BackendStorageError.invalidPayload
            }
            return settings.fields.mapValues(\.foundation)
        }
    }

    func count() throws -> Int { try store.list().count }

    func run(_ action: ProfileCommandAction, params: [String: Any], current: LiesOfPSettings)
        throws -> (result: [String: Any], settings: LiesOfPSettings?) {
        var loaded: LiesOfPSettings?
        let result = try ProfileCommands.run(
            action: action, params: params, store: store, errors: Self.errors, repairingCorruptJSON: true,
            savePayload: { current.fields.mapValues(\.foundation) },
            loadResult: { record in
                guard let payload = record["settings"] as? [String: Any],
                      let settings = try LiesOfPSettings(fields: payload.mapValues(BackendValue.init)) else {
                    throw BackendStorageError.invalidPayload
                }
                loaded = settings
                return ["profiles": try store.list(), "shortcuts": record["shortcuts"] ?? [:]]
            }
        )
        return (result, loaded)
    }

    private static let errors = ProfileCommandErrorMap(
        invalidName: { _, _ in WorkerFailure("profile_invalid", "liesOfP.error.profileName") },
        invalidShortcuts: .invalid("shortcuts must be an object"),
        notFound: { _, _ in WorkerFailure("profile_not_found", "liesOfP.error.profileMissing") },
        unsupportedSchema: { version, oversized in
            oversized || version.map { $0 > 1 } == true
                ? WorkerFailure("profile_unsupported_schema", "liesOfP.error.profileNewer") : nil
        },
        malformed: nil, invalidPayload: nil,
        fallback: { error, _ in
            WorkerFailure("profile_unavailable", "liesOfP.error.profileUnavailable", diagnostic: BackendDiagnostic.detail(for: error))
        }
    )
}
