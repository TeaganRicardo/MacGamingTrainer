import Foundation

enum WorkerConfiguration {
    private static let base = URL(fileURLWithPath: CommandLine.arguments[1])
    private static let probe = CommandLine.arguments.count == 3
    static let manifestURL = probe ? base.appendingPathComponent("module.json") : base
    private static let hello = try! BackendFiles.json(Data(contentsOf:
        manifestURL.deletingLastPathComponent().appendingPathComponent("fixture-hello.json")))
    static let identity = probe
        ? BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: 1, moduleProtocolVersion: 1)
        : BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: hello["hostVersion"] as! Int,
                                     moduleProtocolVersion: hello["moduleVersion"] as! Int)
    static let backendVersion = "hades-save-fixture"
    static let gameJSON = hello["gameJSON"] as! String
}

/// The existing codec probes and Host JSONL journeys share one Save-only binary.
final class SelectedWorkerAdapter: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>

    init(dataDirectory: URL) throws {
        let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
        let running = ProcessInfo.processInfo.environment["MGT_TEST_HADES_RUNNING"] == "1"
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: HadesSaveProvider(), running: { running })
    }

    func dispatch(_ command: String, params: SaveObject, requestID: String) throws -> WorkerReply {
        precondition(command.hasPrefix("save_editor_") || command.hasPrefix("core.save."))
        return WorkerReply(try saves.hades(command, params: params))
    }

    func close() { saves.editor.close() }

    static func helper(_ mode: String) -> Int32 {
        do {
            switch mode {
            case "codec": try saveDocument()
            case "deep": try saveDeep()
            case "progress": try saveProgress()
            case "reward": try saveReward()
            case "workspace": try saveWorkspace(); try saveWorkspaceConflicts(); try saveWorkspaceCaptureRace()
            default: fatalError("Unknown Hades Save case: \(mode)")
            }
            return 0
        } catch {
            fputs("Hades Save probe \(mode): \(error)\n", stderr)
            return 1
        }
    }
}
