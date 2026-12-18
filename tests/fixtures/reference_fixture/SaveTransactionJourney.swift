import Foundation

@main enum SaveTransactionJourney {
    struct FailedVerification: Error {}
    static func require(_ test: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !test() { fatalError(label) }
    }

    static func verifyPreferenceVersions(_ home: URL) throws {
        let settings = VersionedDocumentStore(path: home.appendingPathComponent("settings.json"), versions: 1...2)
        let old = try settings.load()!
        try require(old.version == 1 && old.document["enabled"] as? Bool == true, "old preference did not load")
        try settings.save(["enabled": false])
        let before = try Data(contentsOf: settings.path)
        do {
            try BackendFiles.write(Data("oops".utf8), to: settings.path) { throw BackendStorageError.fileChanged }
            fatalError("published a refused preference update")
        } catch BackendStorageError.fileChanged {}
        try require(try Data(contentsOf: settings.path) == before, "refused publication changed the preferences")
        let future = VersionedDocumentStore(path: home.appendingPathComponent("future.json"), versions: 1...2)
        do { try future.save([:]); fatalError("overwrote future preferences") }
        catch BackendStorageError.unsupportedVersion(3) {}
    }

    static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let action = CommandLine.arguments[2]
        if action == "reference-history" {
            return try exerciseHistoricalReferenceSaves(
                home: home, fixture: URL(fileURLWithPath: CommandLine.arguments[3]),
                manifest: URL(fileURLWithPath: CommandLine.arguments[4])
            )
        }
        if action == "retention-contracts" { return try checkAdditionalRetention(home) }
        if action == "versions" { return try verifyPreferenceVersions(home) }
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
        if action == "observed-kill" {
            var observed = false
            let writer = try CoreSaveService(gameID: service.gameID, spec: spec, dataDirectory: service.dataDirectory,
                                             home: home, running: {
                if !observed, !(try service.recoveryFolders()).isEmpty {
                    observed = true
                    // Independently opened directory handles, not the writer's lock.
                    try require(try service.unresolved(for: [key]).count == 1, "reader resolved an active writer")
                    let sibling = SaveKey(rootID: "main", relativePath: "Slot2.json")
                    try require(try service.unresolved(for: [sibling]).isEmpty, "observer blocked a sibling")
                }
                return false
            })
            _ = try writer.replace([key: value(81)], expectedPaths: [key: file.physicalPath]) {
                precondition(observed)
                _exit(73)
            }
            fatalError("writer did not exit")
        }
        if action == "capture-exit" {
            // The second resolve is the capture's verification, before publication.
            final class StopDuringCapture: SaveProvider {
                var calls = 0
                func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
                    calls += 1
                    if calls == 2 { _exit(74) }
                    return declared.map(\.key)
                }
            }
            let writer = try CoreSaveService(gameID: service.gameID, spec: spec, dataDirectory: service.dataDirectory,
                                             home: home, provider: StopDuringCapture(), running: { false })
            _ = try writer.replace([key: value(81)], expectedPaths: [key: file.physicalPath]) {}
            fatalError("capture did not exit")
        }
        if action == "after-capture" {
            try require(try service.recoveryFolders().isEmpty, "incomplete capture became a rollback")
            try require(try service.unresolved().isEmpty, "incomplete capture blocked another process")
            _ = try replace(42)
            return
        }
        if action == "restaged" || action == "restaged-identical" {
            let original = try file.data(), first = try service.backup().id
            try value(20).write(to: file.url)
            let second = try service.backup().id
            try value(30).write(to: file.url)
            _ = try service.restore(first, preserve: true)
            let marker = service.saveRoot.appendingPathComponent("staged-restore.json")
            let before = try Data(contentsOf: marker)
            let replacement = action == "restaged-identical" ? first : second
            var replacePending = true
            let claimant = try CoreSaveService(gameID: service.gameID, spec: spec, dataDirectory: service.dataDirectory,
                                              home: home, running: {
                if replacePending {
                    replacePending = false
                    _ = try service.restore(second, preserve: true)
                    if replacement == first {
                        _ = try service.manage("core.save.cancel_staged", params: [:])
                        // A later same-second legacy marker has identical bytes.
                        try BackendFiles.write(before, to: marker)
                    }
                }
                return false
            })
            let stale = try claimant.applyStaged(expected: first)
            try require(stale["applied"] as? Bool == false, "applied a stale restore")
            try require(try file.data() == value(30), "stale restore changed the live bytes")
            try require(try service.stagedState().pending?["snapshotId"] as? String == replacement, "lost newer restore")
            let latest = try claimant.applyStaged(expected: replacement)
            try require(latest["applied"] as? Bool == true, "newer restore did not apply")
            try require(try file.data() == (replacement == first ? original : value(20)), "wrong restore bytes")
            return
        }
        if action == "paired" { return try exercisePairedDraft(service, home: home) }
        if action == "retention-future" {
            do {
                _ = try service.configureRetention(["maxCount": 2, "maxBytes": 4096])
                fatalError("accepted a newer backup policy")
            } catch let failure as SaveFailure {
                precondition(failure.code == "snapshot_invalid")
            }
            // Cross the default 20-snapshot cap: a warning alone does not prove eviction was skipped.
            for gold in 11...31 {
                let write = try replace(gold)
                let retention = write["retention"] as! SaveObject
                try require(retention["warning"] as? String == "policy_invalid", "future policy warning")
                try require(retention["deletedIds"] as? [String] == [], "used default policy with newer settings")
            }
            return
        }
        if action == "retention-pinned" {
            _ = try service.configureRetention(["maxCount": 1, "maxBytes": 1])
            let pinned = try replace(11)["previousSnapshotId"] as! String
            let staged = try service.restore(pinned, preserve: true)
            try require(staged["staged"] as? Bool == true, "restore must remain staged")
            let previous = try replace(12)["previousSnapshotId"] as! String
            let state = try service.listState()
            let policy = state["retention"] as! SaveObject
            try require(policy["overBudget"] as? Bool == true && policy["minimumCount"] as? Int == 1,
                        "keep the verified floor while a restore is staged")
            try require(state["pendingRestoreSnapshotIds"] as? [String] == [pinned], "lost staged restore pin")
            try require(Set(service.inventory().map(\.lastPathComponent)) == [pinned, previous],
                        "pinned or newest checkpoint evicted")

            do {
                _ = try replace(99) { throw FailedVerification() }
                fatalError("acknowledged an unverified save")
            } catch let failure as SaveFailure {
                precondition(failure.code == "restore_failed")
            }
            try require(file.data() == value(12), "failed save did not restore live bytes")
            let afterFailure = try Set(service.inventory().map(\.lastPathComponent))
            try require(afterFailure.count == 3 && [pinned, previous].allSatisfy(afterFailure.contains),
                        "failed verification authorized eviction")

            let successful = try replace(13)
            let latest = successful["previousSnapshotId"] as! String
            let retention = successful["retention"] as! SaveObject
            try require(retention["deletedIds"] as? [String] == [previous], "verified edit pruned the wrong copy")
            try require(service.read(key, snapshotID: latest) == value(12), "lost verified recovery floor")
            return
        }
        if action == "claim" || action == "indeterminate" {
            hot = false
            let result = try service.applyStaged(expected: nil)
            precondition(result["applied"] as? Bool == (action == "claim"))
            if action == "indeterminate" { precondition(result["indeterminate"] as? Bool == true) }
            return
        }
        if action == "tamper" {
            let rows = try service.snapshotRows()
            let item = rows.first { $0["name"] as? String == "手动" }!
            precondition(item["valid"] as? Bool == false)
            do { _ = try service.restore(item["id"] as! String, preserve: true); fatalError("tampered snapshot") }
            catch let failure as SaveFailure { precondition(failure.code == "snapshot_invalid") }
            return
        }
        if action == "moved" || action == "moved-two-writers" {
            let moved = home.appendingPathComponent("moved", isDirectory: true)
            let writer = try FileHandle(forWritingTo: file.url)
            do {
                _ = try replace(81) {
                    // The old descriptor now writes to the retained inode. A
                    // second writer may publish to the relocated live name.
                    try writer.truncate(atOffset: 0)
                    try writer.write(contentsOf: Data("concurrent-held".utf8))
                    try writer.synchronize()
                    try writer.close()
                    try FileManager.default.moveItem(at: root, to: moved)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    try Data("unrelated".utf8).write(to: file.url)
                    if action == "moved-two-writers" {
                        let live = moved.appendingPathComponent(file.url.lastPathComponent)
                        try Data("concurrent-live".utf8).write(to: live, options: .atomic)
                    }
                    throw FailedVerification()
                }
                fatalError("acknowledged an edit in a detached directory")
            } catch let failure as SaveFailure {
                precondition(failure.code == "rollback_failed" && failure.recoveryPath != nil)
            }
            return
        }
        if action == "interrupted" {
            // Remove the disposable holding entry just before rollback. The
            // transaction must retain both the new live bytes and the backup.
            do {
                _ = try replace(81) {
                    let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    let retained = paths.first { $0.lastPathComponent.hasPrefix(".trainer-hot-save-") }!
                    try FileManager.default.removeItem(at: retained)
                    throw FailedVerification()
                }
                fatalError("rollback should have failed")
            } catch let failure as SaveFailure {
                precondition(failure.code == "rollback_failed" && failure.recoveryPath != nil)
            }
            return
        }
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
        if action == "retention-after-interruption" {
            let failed = try service.snapshotRows()
            try require(failed.count == 1 && failed[0]["retentionEligible"] as? Bool == false,
                        "an interrupted edit qualified its checkpoint for eviction")
            let recovery = try service.recoveryFolders()
            try require(recovery.count == 1, "interrupted edit lost its original recovery")
            let baseline = recovery[0].appendingPathComponent("files/main/Slot1.json")
            let original = try Data(contentsOf: baseline)
            try original.write(to: file.url)
            _ = try service.configureRetention(["maxCount": 1, "maxBytes": 1_048_576])
            for gold in 91...93 { _ = try replace(gold) }
            let retained = try service.snapshotRows()
            try require(retained.count == 2 && retained.contains {
                $0["id"] as? String == failed[0]["id"] as? String && $0["retentionEligible"] as? Bool == false
            }, "later verified edits evicted an interrupted checkpoint")
            try require(service.recoveryFolders() == recovery && Data(contentsOf: baseline) == original,
                        "later retention changed the original recovery")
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
        #if canImport(Darwin)
        let attribute = "com.macgamingtrainer.fixture"
        var tag: UInt32 = 0x12345678
        guard setxattr(file.url.path, attribute, &tag, 4, 0, 0) == 0 else { throw savePOSIXError() }
        func checkTag() throws {
            var actual: UInt32 = 0
            guard getxattr(file.url.path, attribute, &actual, 4, 0, 0) == 4, actual == tag else {
                throw SaveFailure.restore("binary metadata lost")
            }
        }
        #endif
        let manual = try service.backup(name: "手动")
        try require(manual.files.count == 3, "multi-file capture")
        try require(manual.manifest["hot"] as? Bool == true, "hot backup")
        _ = try service.configureRetention(["maxCount": 1, "maxBytes": 1_000_000])
        let first = try replace(11)
        #if canImport(Darwin)
        try checkTag()
        #endif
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
        // Fail after exchanging the first member, before the second
        // member can be installed. The entire original set must survive.
        let late = manual.files.first { $0.key.relativePath == "Slot2.json" }!
        let original = try late.data()
        try value(99).write(to: late.url)
        do {
            _ = try service.transact(snapshot: manual, hot: true)
            fatalError("accepted changed source")
        } catch let failure as SaveFailure { precondition(failure.code == "restore_failed") }
        try original.write(to: late.url)
        try require(try file.data() == value(13), "failed second exchange did not restore first")
        try require(try Data(contentsOf: other) == value(44), "failed second exchange touched second")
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
        #if canImport(Darwin)
        try checkTag()
        #endif
        print("save-transaction-ok")
    }
}
