import Foundation

/// Only the acknowledged process-speed preference belongs to a preset.
/// Native save/scene/physical item ownership, armed one-shot selections and
/// current effect readbacks never become a reusable profile payload.
struct DemonicMahjongProfiles {
    private let store: ProfileStore

    init(dataDirectory: URL) {
        store = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                             payloadKey: "settings", gameID: WorkerConfiguration.identity.gameID) { payload, _ in
            ["speedPoints": try Self.speedPoints(payload)]
        }
    }

    private static func speedPoints(_ payload: [String: Any]) throws -> Int {
        guard Set(payload.keys) == ["speedPoints"], let points = BackendFiles.integer(payload["speedPoints"]),
              (25...300).contains(points) else { throw BackendStorageError.invalidPayload }
        return points
    }

    func run(_ action: ProfileCommandAction, params: [String: Any], currentPoints: Int)
        throws -> (result: [String: Any], loadedPoints: Int?) {
        var loaded: Int?
        let result = try ProfileCommands.run(action: action, params: params, store: store,
            errors: Self.errors, repairingCorruptJSON: true,
            savePayload: { ["speedPoints": currentPoints] }, loadResult: { record in
                guard let payload = record["settings"] as? [String: Any] else { throw BackendStorageError.invalidPayload }
                loaded = try Self.speedPoints(payload)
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
