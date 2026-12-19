import Foundation

/// Observes a real installed document and fires once at the chosen read.
private final class HadesInstalledSaveProbe: SaveProvider {
    let target: SaveKey
    let original: Data
    let readToInterrupt: Int
    let interrupt: (SaveFile) throws -> Void
    private(set) var installedReads = 0
    private(set) var installed: Data?

    init(target: SaveKey, original: Data, readToInterrupt: Int, interrupt: @escaping (SaveFile) throws -> Void) {
        self.target = target
        self.original = original
        self.readToInterrupt = readToInterrupt
        self.interrupt = interrupt
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        let keys = declared.map(\.key)
        guard installed == nil, let file = declared.first(where: { $0.key == target }) else { return keys }
        let current = try file.data()
        guard current != original else { return keys }
        installedReads += 1
        if installedReads == readToInterrupt {
            installed = current
            try interrupt(file)
        }
        return keys
    }
}

private let recoverySource = SaveKey(rootID: "main", relativePath: "Profile12.sav")
private let concurrentTarget = SaveKey(rootID: "main", relativePath: "Profile14.sav")
private let interruptedTarget = SaveKey(rootID: "main", relativePath: "Profile15.sav")
private let interruptedStorage = "failed-rollback-trainer"

private func recoveryWorker(at base: URL, in storage: String, provider: any SaveProvider) throws -> WorkerSave<HadesSaveResources> {
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    return try WorkerSave(dataDirectory: base.appendingPathComponent(storage),
                          codec: HadesSaveResources(catalog: catalog), provider: provider, running: { false })
}

private func stageRecoveryEdit(_ worker: WorkerSave<HadesSaveResources>, opened: SaveObject, amount: Double) throws -> (SaveObject, SaveObject) {
    let owner: SaveObject = ["workspaceId": opened["workspaceId"]!, "baselineGeneration": opened["baselineGeneration"]!]
    let mutation: SaveObject = ["entryId": "resource:MetaPoints", "operation": "set",
                                "value": HadesLuaValue.number(bits: amount.bitPattern).typed]
    let draft = try worker.hades("save_editor_stage", params: owner.merging(mutation) { _, mutation in mutation })
    precondition(draft["count"] as? Int == 1)
    return (owner, draft)
}

private func openRecoveryTarget(_ worker: WorkerSave<HadesSaveResources>, _ target: SaveKey) throws -> SaveObject {
    try worker.hades("save_editor_open", params: ["source": recoverySource.identity, "target": target.identity])
}

private func refusedRecoveryEdit(_ worker: WorkerSave<HadesSaveResources>, owner: SaveObject, code: String) throws -> WorkerFailure {
    do {
        _ = try worker.hades("save_editor_apply", params: owner)
        preconditionFailure("A Save Apply reported success after the injected fault.")
    } catch let failure as WorkerFailure {
        precondition(failure.code == code, "\(failure)")
        return failure
    }
}

private func requireRetainedDraft(_ worker: WorkerSave<HadesSaveResources>, owner: SaveObject, draft: SaveObject) throws {
    let review = try worker.hades("save_editor_review", params: owner)
    let bytes = try JSONSerialization.data(withJSONObject: review, options: .sortedKeys)
    let staged = try JSONSerialization.data(withJSONObject: draft, options: .sortedKeys)
    precondition(bytes == staged && review["baselineGeneration"] as? String == owner["baselineGeneration"] as? String)
}

func saveWorkspaceRecovery() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let folder = base.appendingPathComponent("saves")
    let target = folder.appendingPathComponent(concurrentTarget.relativePath)
    let original = try Data(contentsOf: target)
    let foreign = try Data(contentsOf: base.appendingPathComponent("post-verify-newer.sav"))
    let companion = folder.appendingPathComponent("Profile14.sjson")
    let settings = Data("concurrent-unrelated-settings".utf8)
    let concurrent = HadesInstalledSaveProbe(target: concurrentTarget, original: original, readToInterrupt: 2) { file in
        // The first post-install read passed, followed by Hades codec verification.
        try foreign.write(to: file.url)
        try settings.write(to: companion)
    }
    let worker = try recoveryWorker(at: base, in: "post-verify-trainer", provider: concurrent)
    let (owner, draft) = try stageRecoveryEdit(worker, opened: openRecoveryTarget(worker, concurrentTarget), amount: 55)
    let race = try refusedRecoveryEdit(worker, owner: owner, code: "save_target_changed")
    precondition(race.recoveryPath == nil && concurrent.installedReads == 2 && concurrent.installed != foreign)
    let latest = try Data(contentsOf: target)
    let latestSettings = try Data(contentsOf: companion)
    let mode = try saveStat(target)!.st_mode
    precondition(latest == foreign && latestSettings == settings && mode & 0o777 == 0o600)
    try requireRetainedDraft(worker, owner: owner, draft: draft)
    let state = try worker.service.listState()
    let snapshots = state["snapshots"] as! [SaveObject]
    precondition(snapshots.count == 1 && (state["recoveryPaths"] as! [String]).isEmpty)
    let id = snapshots[0]["id"] as! String
    let captured = try worker.service.read(concurrentTarget, snapshotID: id)
    let capturedSettings = try worker.service.read(SaveKey(rootID: "main", relativePath: "Profile14.sjson"), snapshotID: id)
    precondition(captured == original && capturedSettings == Data("original-unrelated-settings".utf8))

    let uncertain = folder.appendingPathComponent(interruptedTarget.relativePath)
    let previous = try Data(contentsOf: uncertain)
    let interrupted = HadesInstalledSaveProbe(target: interruptedTarget, original: previous, readToInterrupt: 1) { file in
        let holdings = try FileManager.default.contentsOfDirectory(at: file.url.deletingLastPathComponent(),
                                                                    includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".trainer-hot-save-") }
        precondition(holdings.count == 1)
        try FileManager.default.removeItem(at: holdings[0])
        throw SaveFailure.restore("Synthetic lost acknowledgement and interrupted rollback.")
    }
    let failing = try recoveryWorker(at: base, in: interruptedStorage, provider: interrupted)
    let (pending, edits) = try stageRecoveryEdit(failing, opened: openRecoveryTarget(failing, interruptedTarget), amount: 55)
    let error = try refusedRecoveryEdit(failing, owner: pending, code: "rollback_failed")
    let evidence = URL(fileURLWithPath: error.recoveryPath!, isDirectory: true)
    let installed = try Data(contentsOf: uncertain)
    let identity = try saveStat(uncertain)!.st_ino
    precondition(interrupted.installedReads == 1 && interrupted.installed == installed)
    try requireRetainedDraft(failing, owner: pending, draft: edits)

    // This is another real Apply call, not a router-cached reply.
    let blocked = try refusedRecoveryEdit(failing, owner: pending, code: "rollback_failed")
    precondition(blocked.recoveryPath == error.recoveryPath)
    let afterRetry = try Data(contentsOf: uncertain)
    let afterIdentity = try saveStat(uncertain)!.st_ino
    precondition(afterRetry == installed && afterIdentity == identity)
    try requireRetainedDraft(failing, owner: pending, draft: edits)
    let lostState = try failing.service.listState()
    let lostSnapshots = lostState["snapshots"] as! [SaveObject]
    precondition(lostSnapshots.count == 1 && lostState["recoveryPaths"] as? [String] == [evidence.path])
    let rollbackBytes = try Data(contentsOf: evidence.appendingPathComponent("files/main/" + interruptedTarget.relativePath))
    precondition(rollbackBytes == previous)
    print("hades_swift_save_post_verification_writer_and_unresolved_rollback_ok")
}

func saveWorkspaceRecoveryAfterRestart() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let target = base.appendingPathComponent("saves/" + interruptedTarget.relativePath)
    let installed = try Data(contentsOf: target)
    let identity = try saveStat(target)!.st_ino
    let worker = try recoveryWorker(at: base, in: interruptedStorage, provider: HadesSaveProvider())
    let opened = try openRecoveryTarget(worker, interruptedTarget)
    let recovery = opened["recoveryPath"] as! String
    precondition(opened["recoveryUnresolved"] as? Bool == true && opened["recoveryPaths"] as? [String] == [recovery])
    let (owner, draft) = try stageRecoveryEdit(worker, opened: opened, amount: 56)
    let blocked = try refusedRecoveryEdit(worker, owner: owner, code: "rollback_failed")
    precondition(blocked.recoveryPath == recovery)
    try requireRetainedDraft(worker, owner: owner, draft: draft)
    let state = try worker.service.listState()
    let snapshots = state["snapshots"] as! [SaveObject]
    precondition(state["recoveryPaths"] as? [String] == [recovery] && snapshots.count == 1)
    let current = try Data(contentsOf: target)
    let currentIdentity = try saveStat(target)!.st_ino
    precondition(current == installed && currentIdentity == identity)
    print("hades_swift_save_recovery_evidence_survives_restart_without_replaying_ok")
}
