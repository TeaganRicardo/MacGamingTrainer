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

/// Faults are armed only by the disposable Save transaction tests; ordinary journeys use the real provider.
private final class Hades2TransactionProbe: SaveProvider {
    let root: URL
    let names: Hades2SaveProvider
    let mode: String
    let original: Data
    var installedReads = 0
    var fired = false

    init(_ root: URL, mode: String, names: Hades2SaveProvider) throws {
        self.root = root
        self.mode = mode
        self.names = names
        original = try Data(contentsOf: root.appendingPathComponent("transaction-original.sav"))
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        names.describeSnapshot(files: files, createdAt: createdAt)
    }

    func restoreBusy(files: [SaveFile]) throws -> Bool {
        guard mode == "busy", !fired else { return false }
        precondition(files.contains { $0.key.relativePath == "Profile1.sav" })
        try record("busy")
        return true
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        let keys = declared.map(\.key)
        guard !fired, mode != "busy", let file = declared.first(where: { $0.key.relativePath == "Profile1.sav" }),
              try file.data() != original else { return keys }
        installedReads += 1
        if mode == "after-reopen" && installedReads == 1 { return keys }
        try record(mode)
        switch mode {
        case "lost-ack", "exit-during-rollback":
            throw SaveFailure.restore("The installed fixture was not acknowledged.")
        case "after-reopen":
            // Second post-install resolve: the codec's exact round-trip already succeeded.
            try Data(contentsOf: root.appendingPathComponent("transaction-newer.sav")).write(to: file.url, options: .atomic)
        case "failed-rollback":
            let directory = file.url.deletingLastPathComponent()
            let holds = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".trainer-hot-save-") }
            precondition(holds.count == 1)
            try FileManager.default.removeItem(at: holds[0])
            throw SaveFailure.restore("The disposable rollback holder was interrupted.")
        case "exit-after-install":
            // Simulate process loss after the exchange, before the request can be acknowledged.
            exit(73)
        default:
            preconditionFailure("Unknown Save transaction fixture mode: \(mode)")
        }
        return keys
    }

    private func record(_ event: String) throws {
        fired = true
        try Data("\(event) \(installedReads)".utf8).write(to: root.appendingPathComponent("transaction-event"))
    }
}

enum Hades2RollbackInterruption {
    static func beforeReplacement(_ target: String) throws {
        let root = WorkerConfiguration.base
        let event = root.appendingPathComponent("transaction-event")
        guard FileManager.default.fileExists(atPath: event.path),
              try String(contentsOf: event, encoding: .utf8) == "exit-during-rollback 1" else { return }
        precondition(target == root.appendingPathComponent("saves/Profile1.sav").path)
        try Data("exit-during-rollback 2".utf8).write(to: event)
        exit(73)
    }
}

final class SelectedWorkerAdapter: WorkerAdapter {
    private let base = WorkerConfiguration.base
    private let codec: Hades2SaveCodec
    private let saves: WorkerSave<Hades2SaveCodec>
    private let commands: FileHandle
    #if HADES2_HISTORY_VISITS
    private let reportHistory = FileManager.default.fileExists(
        atPath: WorkerConfiguration.base.appendingPathComponent("history-visits.enabled").path)
    #endif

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
        let modeURL = root.appendingPathComponent("transaction-mode")
        let provider: SaveProvider = try fs.fileExists(atPath: modeURL.path)
            ? Hades2TransactionProbe(root, mode: String(contentsOf: modeURL, encoding: .utf8), names: installation.provider)
            : installation.provider
        saves = try WorkerSave(dataDirectory: root.appendingPathComponent("data"), codec: codec,
                               provider: provider, running: {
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

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: SaveObject, requestID: String) throws -> WorkerReply {
        if command == "core.save.list" {
            return WorkerReply(try saves.dispatch(command, params: params))
        }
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
        #if HADES2_HISTORY_VISITS
        if reportHistory {
            let (result, visits) = try Hades2HistoryVisitProbe.measure {
                try saves.hades2(command, params: params)
            }
            return WorkerReply(result.merging(["historyPhysicalVisits": visits]) { _, added in added })
        }
        #endif
        return WorkerReply(try saves.hades2(command, params: params))
    }

    func close() {
        saves.editor.close()
        try! commands.close()
    }
}
