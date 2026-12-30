import Foundation
import TrainerCore

@main
struct SaveJourneysMain {
    private static let environment = ProcessInfo.processInfo.environment
    private static let package = URL(fileURLWithPath: environment["MGT_SAVE_JOURNEY_PACK"]!)
    private static let base = URL(fileURLWithPath: environment["MGT_SAVE_JOURNEY_FIXTURE"]!)

    @MainActor
    static func session() throws -> TrainerBackendSession {
        let location = try GamePackLocation.loadStandalonePack(at: package)
        let session = try TrainerBackendSession(packLocation: location)
        try session.start(descriptor: location.makeDescriptor(),
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        return session
    }

    /// Seal the exact watchdog launcher and declared Save commands/resources.
    /// The launcher executes the native instrumented Save Worker, not a fake
    /// bundled path. All mutable test saves and markers live outside this Pack.
    private static func stagePack(ownedWorker: URL) throws {
        let source = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("module.json"))) as! [String: Any]
        let workerPath = "worker/hades2-worker"
        let worker = package.appendingPathComponent(workerPath)
        let files = FileManager.default
        try files.createDirectory(at: worker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: ownedWorker, to: worker)
        let resources = ["hades2.en.json", "hades2.zh-CN.json", "hades2.installed_source_hashes.json"]
        for path in resources {
            try files.copyItem(at: base.appendingPathComponent(path), to: package.appendingPathComponent(path))
        }
        let inventory = try ([workerPath] + resources).sorted().map { path in
            let data = try Data(contentsOf: package.appendingPathComponent(path))
            return GamePackManifest.FileEntry(path: path, sha256: try GamePackValidator.sha256Hex(of: data), bytes: Int64(data.count))
        }
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("declared-commands.json"))) as! [[String: Any]]
        let declarations = rows.filter { ($0["name"] as! String).hasPrefix("save_editor_") }
            .map { $0.filter { $0.key != "controls" } }
        let decoder = JSONDecoder()
        let commands = try decoder.decode([TrainerCommandRule].self, from: JSONSerialization.data(withJSONObject: declarations))
        let save = try decoder.decode(GamePackManifest.SaveManagement.self,
                                      from: JSONSerialization.data(withJSONObject: source["saveManagement"]!))
        let target = try decoder.decode(GamePackManifest.TargetApplication.self,
                                        from: JSONSerialization.data(withJSONObject: source["targetApplication"]!))
        let manifest = GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion, id: "hades2",
            displayName: "Hades II", packVersion: source["packVersion"] as! String,
            moduleProtocolVersion: source["protocolVersion"] as! Int,
            hostProtocolRange: GamePackValidator.defaultCoreHostRange, requiredCoreCapabilities: ["file_channel_v1"],
            worker: .init(path: workerPath, architectures: ["arm64"], sha256: inventory.first(where: { $0.path == workerPath })!.sha256,
                          signingIdentifier: "com.example.mgt.hades2-worker"),
            targetApplication: target, steamAppId: source["steamAppId"] as? String, saveManagement: save,
            supportedBuild: nil,
            capabilities: .init(recoversLostOutcomes: false, quitResetSettingsPaths: [], presentationKeyPrefix: "hades2."),
            commands: commands, resources: resources.sorted(), files: inventory)
        try JSONEncoder().encode(manifest).write(to: package.appendingPathComponent(GamePackManifest.fileName))
    }

    @MainActor
    static func main() throws {
        guard let kind = environment["MGT_SAVE_JOURNEY_KIND"] else {
            fputs("MGT_SAVE_JOURNEY_KIND is required\n", stderr)
            exit(2)
        }
        try stagePack(ownedWorker: URL(fileURLWithPath: CommandLine.arguments[1]))
        switch kind {
        case "core":
            try SaveCoreEditorJourney.run()
        default:
            fputs("Unknown MGT_SAVE_JOURNEY_KIND: \(kind)\n", stderr)
            exit(2)
        }
    }
}
