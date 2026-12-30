import Foundation

/// Only reusable acknowledged preferences belong to a preset.
/// Native save/scene/physical item ownership, armed one-shot selections and
/// current effect readbacks never become a reusable profile payload.
struct DemonicMahjongProfiles {
    private let store: ProfileStore

    init(dataDirectory: URL) {
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "settings", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            try Self.settings(payload).fields.mapValues(\.foundation)
        }
    }

    private static func settings(_ payload: [String: Any]) throws -> DemonicMahjongSettings {
        do { return try DemonicMahjongSettings(fields: payload.mapValues(BackendValue.init)) }
        catch { throw BackendStorageError.invalidPayload }
    }

    func count() throws -> Int { try store.list().count }

    func run(_ action: ProfileCommandAction, params: [String: Any], current: DemonicMahjongSettings)
        throws -> (result: [String: Any], loaded: DemonicMahjongSettings?) {
        var loaded: DemonicMahjongSettings?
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
        invalidName: { _, _ in WorkerFailure("profile_invalid", "demonicMahjong.profile.invalidName") },
        invalidShortcuts: .invalid("shortcuts must be an object"),
        notFound: { _, _ in WorkerFailure("profile_not_found", "demonicMahjong.profile.missing") },
        unsupportedSchema: { version, oversized in
            oversized || version.map { $0 > 1 } == true
                ? WorkerFailure("profile_unsupported_schema", "demonicMahjong.profile.newer") : nil
        },
        malformed: nil, invalidPayload: nil,
        fallback: { error, _ in
            WorkerFailure("profile_unavailable", "demonicMahjong.profile.unavailable", diagnostic: BackendDiagnostic.detail(for: error))
        })
}
