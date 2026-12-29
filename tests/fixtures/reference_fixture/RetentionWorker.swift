import Foundation

typealias SelectedWorkerAdapter = RetentionWorker

private struct RetentionProvider: SaveProvider {
    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        [
            "defaultName": "自动快照",
            "nameDetails": ["默认详情"],
            "localizedPresentation": ["en": ["name": "Auto Snapshot", "details": ["Localized detail"]]],
        ]
    }
}

private final class RetentionTarget {
    var running = false
}

final class RetentionWorker: WorkerAdapter {
    private let saves: WorkerSave<ReferenceSaveCodec>
    private var service: CoreSaveService { saves.service }
    private var policy: URL { service.saveRoot.appendingPathComponent("automatic-backup-policy.json") }
    private let target: RetentionTarget
    private let trace: FileHandle
    private var nextListing: [String: Any]?

    init(dataDirectory: URL) throws {
        let workspace = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let folder = workspace.appendingPathComponent("fixture-saves")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let slot = folder.appendingPathComponent("Profile1.sav")
        try Data("original temporary fixture".utf8).write(to: slot)
        let log = workspace.appendingPathComponent("commands.jsonl")
        try Data().write(to: log)
        trace = try FileHandle(forWritingTo: log)
        let target = RetentionTarget()
        self.target = target
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: ReferenceSaveCodec(),
                               provider: RetentionProvider(), running: { target.running })
        let key = SaveKey(rootID: "main", relativePath: "Profile1.sav")
        let edited = Data("edited temporary fixture".utf8)
        _ = try service.replace([key: edited], expectedPaths: [key: try service.live(key).physicalPath], verify: {})
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request).wireResponse
    }

    private func dispatch(_ request: WorkerInvocation) throws -> WorkerReply {
        let command = request.command, params = request.moduleParameters(), requestID = request.id
        let wire = ["id": requestID, "command": command, "params": request.params.mapValues(\.foundation)] as [String: Any]
        try trace.write(contentsOf: JSONSerialization.data(withJSONObject: wire) + Data([10]))
        switch command {
        case "fixture.interrupted_restore":
            let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-invalid.json")
            try Data("{interrupted".utf8).write(to: claim)
        case "fixture.set_running":
            target.running = params["running"] as! Bool
        case "fixture.seed_recovery":
            let recovery = service.transactions.appendingPathComponent(".rollback-fixture")
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            try Data("recovery".utf8).write(to: recovery.appendingPathComponent("save.bak"))
        case "fixture.seed_leftovers":
            let capture = service.snapshots.appendingPathComponent(".snapshot-" + String(repeating: "a", count: 32))
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
            try Data("incomplete".utf8).write(to: capture.appendingPathComponent("Profile1.sav"))
            try writeSaveJSON(["snapshotId": "snap-20260101-000000-00000000", "preserveCurrent": true, "stagedAt": "now"],
                              at: service.staged)
        case "fixture.next_listing":
            nextListing = params
        case "core.save.list" where nextListing != nil:
            defer { nextListing = nil }
            return WorkerReply(nextListing!)
        case "fixture.seed_later_version":
            // What a later version may leave in the same data folder.
            let backup = try service.backup()
            var manifest = backup.manifest
            manifest["schemaVersion"] = 2
            try writeSaveJSON(manifest, at: backup.directory.appendingPathComponent("manifest.json"))
            try writeSaveJSON(["schemaVersion": 2, "maxCount": 1], at: policy)
            try writeSaveJSON(["schemaVersion": 2, "snapshotId": backup.id], at: service.staged)
        case "fixture.clear_later_version":
            for url in [service.snapshots, policy, service.staged] { try FileManager.default.removeItem(at: url) }
        case "fixture.observe_policy":
            _ = try service.configureRetention(["maxCount": 9, "maxBytes": 8 * 1024 * 1024])
        default:
            let result = try saves.dispatch(command, params: params)
            // Allow the actual sheet to show its pending or optimistic state.
            if command == "core.save.rename" { Thread.sleep(forTimeInterval: 0.35) }
            if command == "core.save.set_retention" || command == "core.save.protect" {
                Thread.sleep(forTimeInterval: 0.25)
            }
            return WorkerReply(result)
        }
        return WorkerReply([:])
    }

    func close() {
        saves.editor.close()
        try? trace.close()
    }
}
