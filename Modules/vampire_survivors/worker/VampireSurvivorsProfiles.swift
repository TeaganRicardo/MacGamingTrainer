import Foundation

/// Persists reusable Vampire Survivors preferences (toggles, multipliers, Game Speed)
/// and shortcuts. Never stores run-specific readings, equipped items, or permanent unlocks.
struct VampireSurvivorsProfiles {
    private let store: ProfileStore

    init(dataDirectory: URL) {
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "settings", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            try Self.settings(payload).fields.mapValues(\.foundation)
        }
    }

    private static func settings(_ payload: [String: Any]) throws -> VampireSurvivorsSettings {
        do { return try VampireSurvivorsSettings(fields: payload.mapValues(BackendValue.init)) }
        catch { throw BackendStorageError.invalidPayload }
    }

    func count() throws -> Int { try store.list().count }

    func run(_ action: ProfileCommandAction, params: [String: Any], current: VampireSurvivorsSettings)
        throws -> (result: [String: Any], loaded: VampireSurvivorsSettings?) {
        var loaded: VampireSurvivorsSettings?
        let result = try ProfileCommands.run(action: action, params: params, store: store,
            errors: Self.errors, repairingCorruptJSON: true,
            savePayload: { current.fields.mapValues(\.foundation) }, loadResult: { record in
                guard let payload = record["settings"] as? [String: Any] else { throw BackendStorageError.invalidPayload }
                loaded = try Self.settings(payload)
                return ["profiles": try store.list(), "shortcuts": record["shortcuts"] ?? [:]]
            })
        return (result, loaded)
    }

    private static let errors = ProfileCommandErrorMap(
        invalidName: { _, _ in WorkerFailure("profile_invalid", "vampireSurvivors.profile.invalidName") },
        invalidShortcuts: .invalid("shortcuts must be an object"),
        notFound: { _, _ in WorkerFailure("profile_not_found", "vampireSurvivors.profile.missing") },
        unsupportedSchema: { version, oversized in
            oversized || version.map { $0 > 1 } == true
                ? WorkerFailure("profile_unsupported_schema", "vampireSurvivors.profile.newer") : nil
        },
        malformed: nil, invalidPayload: nil,
        fallback: { error, _ in
            WorkerFailure("profile_unavailable", "vampireSurvivors.profile.unavailable", diagnostic: BackendDiagnostic.detail(for: error))
        })
}
