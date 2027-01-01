import Foundation

enum WorkerConfiguration {
    private static let base = URL(fileURLWithPath: CommandLine.arguments[1])
    private static let probe = CommandLine.arguments.count == 3
    static let manifestURL = probe ? base.appendingPathComponent("module.json") : base
    private static let hello = try! BackendFiles.json(Data(contentsOf:
        manifestURL.deletingLastPathComponent().appendingPathComponent("fixture-hello.json")))
    static let identity = probe
        ? BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: 1, moduleProtocolVersion: 1)
        : BackendProtocolExpectation(gameID: "hades",
                                     hostProtocolVersion: (hello["hostProtocolRange"] as! [String: Any])["maximum"] as! Int,
                                     moduleProtocolVersion: hello["moduleVersion"] as! Int)
    static let backendVersion = "hades-save-fixture"
    static let gameJSON = hello["gameJSON"] as! String
    static let displayName = "Hades"
}

/// Inject one I/O failure only after Core has installed the new bytes.
private final class InterruptedSaveInstall: SaveProvider {
    let provider = HadesSaveProvider()
    let evidence: URL
    let saves: URL
    private var before: Data?
    private var attempted: Data?

    init(home: URL, evidence: URL) {
        self.evidence = evidence
        saves = home.appendingPathComponent("saves")
    }

    func prepare(_ requestID: String) throws {
        switch requestID {
        case "interrupt":
            precondition(before == nil)
            for name in ["Profile1.sav", "Profile2.sav", "activeProfile"] {
                let data = try Data(contentsOf: evidence.appendingPathComponent("new-" + name))
                try data.write(to: saves.appendingPathComponent(name), options: .atomic)
                if name == "Profile2.sav" { before = data }
            }
        case "retry":
            try attempted!.write(to: evidence.appendingPathComponent("attempt.sav"))
            try FileManager.default.copyItem(at: saves, to: evidence.appendingPathComponent("rolled-back"))
        default: break
        }
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        let keys = try provider.resolve(roots: roots, declared: declared)
        if let before, attempted == nil,
           let target = declared.first(where: { $0.key.relativePath == "Profile2.sav" }) {
            let bytes = try target.data()
            if bytes != before {
                attempted = bytes
                throw SaveFailure.restore("Interrupted post-install verification")
            }
        }
        return keys
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> SaveObject? {
        provider.describeSnapshot(files: files, createdAt: createdAt)
    }
}

/// The existing codec probes and Host JSONL journeys share one Save-only binary.
final class SelectedWorkerAdapter: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>
    private let interrupted: InterruptedSaveInstall?

    init(dataDirectory: URL) throws {
        let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
        let environment = ProcessInfo.processInfo.environment
        let running = environment["MGT_TEST_HADES_RUNNING"] == "1"
        let home = URL(fileURLWithPath: environment["HOME"]!, isDirectory: true)
        let evidence = home.appendingPathComponent("interrupted-install")
        let provider: any SaveProvider
        if FileManager.default.fileExists(atPath: evidence.path) {
            let fault = InterruptedSaveInstall(home: home, evidence: evidence)
            interrupted = fault
            provider = fault
        } else {
            interrupted = nil
            provider = HadesSaveProvider()
        }
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: provider, running: { running })
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try interrupted?.prepare(request.id)
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        precondition(request.command.hasPrefix("save_editor_"))
        return WorkerReply(try saves.hades(request.command, params: request.moduleParameters())).wireResponse
    }

    func close() { saves.editor.close() }

    static func helper(_ mode: String) -> Int32 {
        do {
            switch mode {
            case "unbound":
                let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
                do {
                    _ = try CoreSaveService(dataDirectory: home.appendingPathComponent("trainer"), provider: HadesSaveProvider(),
                                            running: { preconditionFailure("Unbound Save probed the target") })
                    preconditionFailure("A worker without Save or a target bound a workspace")
                } catch let failure as WorkerFailure {
                    precondition(failure.code == "save_unsupported" && failure.presentation == "host.save.error.unsupported")
                    precondition(failure.presentationArguments.isEmpty && !failure.outcomeUnknown)
                }
            case "readonly-scope": try saveReadonlyScope()
            case "codec": try saveDocument()
            case "deep": try saveDeep()
            case "progress": try saveProgress()
            case "reward": try saveReward()
            case "workspace":
                try saveWorkspace()
                try saveWorkspaceConflicts()
                try saveWorkspaceCaptureRace()
                try saveWorkspaceMarkerRotation()
                try saveWorkspaceRecovery()
            case "workspace-restart": try saveWorkspaceRecoveryAfterRestart()
            default: fatalError("Unknown Hades Save case: \(mode)")
            }
            return 0
        } catch {
            fputs("Hades Save probe \(mode): \(error)\n", stderr)
            return 1
        }
    }
}
