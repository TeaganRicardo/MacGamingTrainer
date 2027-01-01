import Foundation

private struct ExitDuringCapture: SaveProvider {
    // The initial capture and its backup copy have finished, but no live write has been armed.
    func describeSnapshot(files: [SaveFile], createdAt: String) throws -> SaveObject? { _exit(74) }
}

func exerciseSaveOwnership(home: URL, action: String) throws {
    let dir = home.appendingPathComponent("fixture")
    let spec = SaveManagement(roots: [.init(id: "main", path: dir.path, include: ["*.json"])],
                              hotBackup: true, restorePolicy: "stoppedOnly", stagedRestore: true)
    var hot = action == "ownership-stage-peer"
    var duringPresence: (() throws -> Void)?
    let provider: any SaveProvider = action == "ownership-capture" ? ExitDuringCapture() : DefaultSaveProvider()
    let service = try CoreSaveService(gameID: "reference_fixture", spec: spec,
                                     dataDirectory: home.appendingPathComponent("data/reference_fixture"),
                                     home: home, provider: provider, running: { try duringPresence?(); return hot })
    let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
    let slot = try service.live(key)
    func bytes(_ n: Int) -> Data { Data("{\"formatVersion\":1,\"gold\":\(n)}".utf8) }
    func edit(_ key: SaveKey, to n: Int, verify: () throws -> Void = {}) throws {
        let file = try service.live(key)
        _ = try service.replace([key: bytes(n)], expectedPaths: [key: file.physicalPath], verify: verify)
    }
    func peer(_ step: String, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = [home.path, step] + args
        try p.run()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0, step)
    }
    switch action {
    case "ownership-interrupt":
        var inspected = false
        duringPresence = {
            guard !inspected, let folder = try service.recoveryFolders().first else { return }
            let marker = folder.appendingPathComponent("unresolved-targets.json")
            guard let raw = try BackendFiles.read(marker),
                  let rows = try BackendFiles.json(raw)["targets"] as? [SaveObject], !rows.isEmpty else { return }
            inspected = true
            try peer("ownership-inspect")
        }
        try edit(key, to: 81) { precondition(inspected); _exit(73) }
        fatalError("lost the interruption point")
    case "ownership-inspect":
        let editor = CoreSaveEditor(service: service, codec: ReferenceSaveCodec())
        let opened = try editor.dispatch("save_editor_open", params: ["source": key.identity, "target": key.identity])
        precondition(opened["recoveryUnresolved"] as? Bool == false)
        do { try edit(key, to: 99); fatalError("second writer entered the active exchange") }
        catch let failure as SaveFailure { precondition(failure.code == "save_busy") }
        try edit(SaveKey(rootID: "main", relativePath: "Slot2.json"), to: 27)
    case "ownership-capture":
        try edit(key, to: 81)
        fatalError("lost the capture interruption")
    case "ownership-after-capture":
        let new = SaveKey(rootID: "main", relativePath: "Slot3.json")
        try SaveTransactionJourney.require(try service.unresolved(for: [key, new]).isEmpty, "pre-write capture blocked a save")
        try edit(new, to: 37)
        try SaveTransactionJourney.require(try service.live(new).data() == bytes(37), "unrelated save was blocked")
        let left = try service.leftovers()
        try SaveTransactionJourney.require(left.count == 2 && left.allSatisfy { $0.kind == .interruptedCapture },
                                           "killed capture and backup were not reported")
        for item in left { _ = try service.deleteLeftover(item.url.lastPathComponent) }
        try SaveTransactionJourney.require(try service.leftovers().isEmpty, "killed capture was not removed")
    case "ownership-staged":
        let a = try service.backup(name: "A")
        try bytes(22).write(to: slot.url)
        let b = try service.backup(name: "B")
        try bytes(33).write(to: slot.url)
        hot = true
        _ = try service.restore(a.id, preserve: true)
        hot = false
        var checked = false
        duringPresence = {
            if !checked { checked = true; try peer("ownership-stage-peer", b.id) }
        }
        let stale = try service.applyStaged(expected: a.id)
        try SaveTransactionJourney.require(checked && stale["applied"] as? Bool == false, "stale intent applied")
        try SaveTransactionJourney.require(try slot.data() == bytes(33), "stale restore changed live bytes")
        try SaveTransactionJourney.require(try service.stagedState().pending?["snapshotId"] as? String == b.id,
                                           "stale claimant discarded the new intent")
        let current = try service.applyStaged(expected: b.id)
        try SaveTransactionJourney.require(current["applied"] as? Bool == true, "new intent not applied")
        try SaveTransactionJourney.require(try slot.data() == bytes(22), "new restore wrote the wrong bytes")
        try SaveTransactionJourney.require(try service.applyStaged(expected: b.id)["applied"] as? Bool == false,
                                           "repeated restore")
    case "ownership-restage-identity":
        let snapshot = try service.backup(name: "Saved slot")
        try bytes(33).write(to: slot.url)
        hot = true
        _ = try service.restore(snapshot.id, preserve: true)
        let first = try service.stagedState().marker!
        try SaveTransactionJourney.require(try service.stagedMarkerIsCurrent(first), "first stage not current")

        _ = try service.restore(snapshot.id, preserve: true)
        let second = try service.stagedState().marker!
        try SaveTransactionJourney.require(try !service.stagedMarkerIsCurrent(first), "two identical requests shared an identity")
        try SaveTransactionJourney.require(try service.stagedMarkerIsCurrent(second), "second stage not current")
        try SaveTransactionJourney.require(try slot.data() == bytes(33), "staging changed live bytes")

        hot = false
        let applied = try service.applyStaged(expected: snapshot.id)
        try SaveTransactionJourney.require(applied["applied"] as? Bool == true, "current restore did not apply")
        try SaveTransactionJourney.require(try slot.data() == bytes(1), "current restore installed the wrong bytes")
        try SaveTransactionJourney.require(try !service.stagedMarkerIsCurrent(second), "completed restore still pending")
        try SaveTransactionJourney.require(try service.applyStaged(expected: snapshot.id)["applied"] as? Bool == false,
                                           "completed restore replayed")
    case "ownership-stage-peer":
        let id = CommandLine.arguments[3]
        let result = try service.restore(id, preserve: true)
        precondition(result["staged"] as? Bool == true)
        try SaveTransactionJourney.require(try service.stagedState().pending?["snapshotId"] as? String == id,
                                           "second host did not stage its snapshot")
    default: fatalError(action)
    }
}
