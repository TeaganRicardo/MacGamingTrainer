import Foundation

/// The native UI talks to the shipping JSONL router, codec and transaction engine.
enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
    static let base = manifestURL.deletingLastPathComponent()
    private static let hello = try! BackendFiles.json(Data(contentsOf: base.appendingPathComponent("fixture-hello.json")))
    static let identity = BackendProtocolExpectation(gameID: "hades2",
        hostProtocolVersion: hello["hostVersion"] as! Int, moduleProtocolVersion: hello["moduleVersion"] as! Int)
    static let backendVersion = "save-journey-fixture"
    static let gameJSON = hello["gameJSON"] as! String
}

final class SelectedWorkerAdapter: WorkerAdapter {
    private let base = WorkerConfiguration.base
    private let codec: Hades2SaveCodec
    private let saves: WorkerSave<Hades2SaveCodec>
    private let commands: FileHandle

    init(dataDirectory: URL) throws {
        let game = base.appendingPathComponent("native-game")
        let installation = Hades2Installation.selected(bundle: game, text: Hades2InstalledText(game: game))
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let readTrace = FileHandle(forWritingAtPath: base.appendingPathComponent("installed-source-reads.txt").path)
        codec = Hades2SaveCodec(installation: installation, manifest: manifest) { file in
            if let readTrace { try! readTrace.write(contentsOf: Data((file.path + "\n").utf8)) }
            return FileManager.default.contents(atPath: file.path)
        }
        let root = base
        let fs = FileManager.default
        saves = try WorkerSave(dataDirectory: root.appendingPathComponent("data"), codec: codec,
                               provider: installation.provider, running: {
            let running = root.appendingPathComponent(".target-running")
            let launch = root.appendingPathComponent(".launch-after-staging")
            if fs.fileExists(atPath: launch.path),
               try fs.contentsOfDirectory(atPath: root.appendingPathComponent("saves").path)
                   .contains(where: { $0.hasPrefix(".trainer-hot-save-") }) {
                try fs.moveItem(at: launch, to: running)
            }
            return fs.fileExists(atPath: running.path)
        })
        let log = base.appendingPathComponent("commands.jsonl")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        commands = try FileHandle(forWritingTo: log)
    }

    func dispatch(_ command: String, params: SaveObject, requestID: String) throws -> WorkerReply {
        precondition(command.hasPrefix("save_editor_"))
        var record = try JSONSerialization.data(withJSONObject: ["command": command, "params": params, "id": requestID])
        record.append(10)
        try commands.write(contentsOf: record)
        let gate = base.appendingPathComponent(".hold-" + command)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while FileManager.default.fileExists(atPath: gate.path) {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "Journey did not release \(command)")
            Thread.sleep(forTimeInterval: 0.005)
        }
        defer { codec.finishRequest() }
        return WorkerReply(try saves.hades2(command, params: params))
    }

    func close() {
        saves.editor.close()
        try! commands.close()
    }
}
