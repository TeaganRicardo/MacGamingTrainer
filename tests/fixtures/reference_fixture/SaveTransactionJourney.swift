import Foundation

@main enum SaveTransactionJourney {
    struct FailedVerification: Error {}
    static func require(_ test: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !test() { fatalError(label) }
    }

    static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = home.appendingPathComponent("fixture")
        let spec = SaveManagement(roots: [.init(id: "main", path: root.path, include: ["*.json", "extras/*.json"])],
                                  hotBackup: true, restorePolicy: "stoppedOnly", stagedRestore: true)
        var hot = true
        let service = try CoreSaveService(gameID: "reference_fixture", spec: spec,
                                         dataDirectory: home.appendingPathComponent("data/reference_fixture"),
                                         home: home, running: { hot })
        let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
        let file = try service.live(key)
        let other = root.appendingPathComponent("Slot2.json")
        let extra = root.appendingPathComponent("extras/old.json")
        let newer = root.appendingPathComponent("new.json")
        func value(_ number: Int) -> Data { Data("{\"formatVersion\":1,\"gold\":\(number)}".utf8) }
        func replace(_ number: Int, verify: () throws -> Void = {}) throws -> SaveObject {
            try service.replace([key: value(number)], expectedPaths: [key: file.physicalPath], verify: verify)
        }
        let action = CommandLine.arguments[2]
        if action == "killed" {
            // Terminate after the exchange and before acknowledgement. This is
            // a separate process; the next worker must honor the physical marker.
            _ = try replace(81) { _exit(73) }
            fatalError("Injected loss did not terminate")
        }
        if action == "verify" {
            try require(service.unresolved(for: [key]).count == 1, "lost rollback marker")
            try require(try file.data() == value(81), "automatic replay")
            do { _ = try replace(99); fatalError("overwrote recovery target") }
            catch let failure as SaveFailure { precondition(failure.code == "rollback_failed") }
            return
        }
        if action == "measure" {
            let started = DispatchTime.now().uptimeNanoseconds
            let item = try service.backup()
            let listed = try service.snapshotRows()
            try require(listed.count == 1 && item.files.count == 1, "large file")
            let elapsed = DispatchTime.now().uptimeNanoseconds - started
            print("backup+inventory ns:", elapsed)
            return
        }
        try FileManager.default.createDirectory(at: extra.deletingLastPathComponent(), withIntermediateDirectories: true)
        try value(1).write(to: file.url)
        try value(2).write(to: other)
        try value(3).write(to: extra)
        guard chmod(file.url.path, 0o640) == 0 else { throw savePOSIXError() }
        let manual = try service.backup(name: "手动")
        try require(manual.files.count == 3, "multi-file capture")
        try require(manual.manifest["hot"] as? Bool == true, "hot backup")
        _ = try service.configureRetention(["maxCount": 1, "maxBytes": 1_000_000])
        let first = try replace(11)
        let firstID = first["previousSnapshotId"] as! String
        try require(service.read(key, snapshotID: firstID) == value(1), "first checkpoint")
        try require(try saveStat(file.url)!.st_mode & 0o777 == 0o640, "mode")
        _ = try service.manage("core.save.protect", params: ["snapshotId": firstID, "protected": true])
        let second = try replace(12)
        let third = try replace(13)
        let ids = try Set(service.inventory().map(\.lastPathComponent))
        precondition(!ids.contains(second["previousSnapshotId"] as! String))
        precondition(ids == [manual.id, firstID, third["previousSnapshotId"] as! String])
        do {
            _ = try replace(14) {
                try value(44).write(to: other, options: .atomic)
                throw FailedVerification()
            }
            fatalError("acknowledged a failed edit")
        } catch let failure as SaveFailure { precondition(failure.code == "restore_failed") }
        try require(try file.data() == value(13), "rollback")
        try require(try Data(contentsOf: other) == value(44), "unowned sibling")
        try FileManager.default.removeItem(at: extra)
        try value(55).write(to: newer)
        do {
            _ = try service.transact(snapshot: manual, hot: true) { throw FailedVerification() }
            fatalError("acknowledged a failed restore")
        } catch let failure as SaveFailure { precondition(failure.code == "restore_failed") }
        try require(!FileManager.default.fileExists(atPath: extra.path), "failed restore added member")
        try require(try Data(contentsOf: newer) == value(55), "failed restore removed member")
        try require(try file.data() == value(13), "failed restore changed live bytes")
        try require(try Data(contentsOf: other) == value(44), "failed restore changed sibling")
        let staged = try service.restore(manual.id, preserve: true)
        precondition(staged["staged"] as? Bool == true)
        hot = false
        try require(service.applyStaged(expected: "different")["applied"] as? Bool == false, "wrong claim")
        try require(service.applyStaged(expected: manual.id)["applied"] as? Bool == true, "staged apply")
        try require(!FileManager.default.fileExists(atPath: newer.path), "restore should remove extra member")
        try require(try file.data() == value(1), "restore contents")
        try require(try Data(contentsOf: extra) == value(3), "restore missing member")
        try require(try Data(contentsOf: other) == value(2), "restore sibling")
        try require(service.recoveryFolders().isEmpty, "completed rollback residue")
        print("save-transaction-ok")
    }
}
