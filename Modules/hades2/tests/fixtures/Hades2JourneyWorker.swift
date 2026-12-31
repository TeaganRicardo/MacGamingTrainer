import Foundation

/// The native UI talks to the shipping JSONL router, codec and transaction engine.
enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
    // The standalone Pack is immutable; its authored save/test observations
    // belong to the separate disposable fixture directory.
    static let base = ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_FIXTURE"]
        .map { URL(fileURLWithPath: $0) } ?? manifestURL.deletingLastPathComponent()
    private static let hello = try! BackendFiles.json(Data(contentsOf: base.appendingPathComponent("fixture-hello.json")))
    static let identity = BackendProtocolExpectation(gameID: "hades2",
        hostProtocolVersion: hello["hostVersion"] as! Int, moduleProtocolVersion: hello["moduleVersion"] as! Int)
    static let backendVersion = "save-journey-fixture"
    static let gameJSON = hello["gameJSON"] as! String
    static let displayName = "Hades II"
}

/// Faults are armed only by the disposable Save transaction tests; ordinary journeys use the real provider.
private final class Hades2TransactionProbe: SaveProvider {
    let root: URL
    let names: Hades2SaveProvider
    let mode: String
    let original: Data
    let displaced: Data?
    var installedReads = 0
    var fired = false

    init(_ root: URL, mode: String, names: Hades2SaveProvider) throws {
        self.root = root
        self.mode = mode
        self.names = names
        original = try Data(contentsOf: root.appendingPathComponent("transaction-original.sav"))
        let external = root.appendingPathComponent("transaction-displaced.sav")
        displaced = try FileManager.default.fileExists(atPath: external.path) ? Data(contentsOf: external) : nil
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
        guard !fired, mode != "busy", let file = declared.first(where: { $0.key.relativePath == "Profile1.sav" })
        else { return keys }
        let bytes = try file.data()
        guard bytes != original, bytes != displaced else { return keys }
        installedReads += 1
        if mode == "after-reopen" && installedReads == 1 { return keys }
        try record(mode)
        switch mode {
        case "lost-ack", "exit-during-rollback":
            if mode == "lost-ack" {
                try bytes.write(to: root.appendingPathComponent("interrupted-candidate.sav"))
            }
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

/// The historical Save entry used fake process discovery, but real selected-bundle
/// text loading. Keep that unique behavior in the existing offline fixture.
private func historicalInstallation(base: URL, manifest: SaveObject) throws -> Hades2Installation {
    let target = manifest["targetApplication"] as! SaveObject
    let name = target["processName"] as! String
    let path = base.appendingPathComponent("Running.app/Contents/MacOS/" + name).path

    func select(_ pids: [Int32], replaced: Bool = false, readable: Bool = true) throws -> Hades2Installation {
        var seen = false
        let probe = try BackendTargetProbe(targetApplication: target,
            candidates: { pids.map { .init(pid: $0, command: name) } },
            path: { _ in readable ? path : nil },
            identify: { pid in
                defer { seen = true }
                return ProcessLifetime(pid: pid, identity: seen && replaced ? "new" : "original")
            })
        return try Hades2Installation(home: base, manifest: manifest, probe: probe)
    }
    let installed = try select([])
    let running = try select([10])
    precondition(installed.provider.locationName("MetaCurrency", "en") == "Ashes")
    precondition(running.provider.locationName("MetaCurrency", "en") == "Running copy")
    let ambiguous = try select([10, 11])
    let unreadable = try select([10], readable: false)
    let replaced = try select([10], replaced: true)
    guard case .unavailable(BackendTargetError.ambiguous) = ambiguous,
          case .unavailable(BackendTargetError.identityUnavailable) = unreadable,
          case .unavailable(BackendTargetError.replaced) = replaced else {
        preconditionFailure("Invalid target must not borrow Steam text.")
    }
    for rejected in [ambiguous, unreadable, replaced] {
        precondition(rejected.text == nil)
    }
    return installed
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
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let installation: Hades2Installation
        if FileManager.default.fileExists(atPath: base.appendingPathComponent("historical-installation").path) {
            installation = try historicalInstallation(base: base, manifest: manifest)
        } else {
            installation = .selected(bundle: game, text: Hades2InstalledText(game: game))
        }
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
        if request.command == "core.save.list" {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        return try dispatch(request).wireResponse
    }

    private func dispatch(_ request: WorkerInvocation) throws -> WorkerReply {
        let command = request.command, params = request.moduleParameters()
        precondition(command.hasPrefix("save_editor_"))
        var record = try JSONSerialization.data(withJSONObject: [
            "command": command, "params": request.params.mapValues(\.foundation), "id": request.id])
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
