import Foundation

@main enum SaveTransactionJourney {
    struct FailedVerification: Error {}
    static func require(_ test: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !test() { fatalError(label) }
    }

    static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let action = CommandLine.arguments[2]
        if action == "reference-editor" {
            return try exerciseReferenceSave(
                home: home,
                manifest: URL(fileURLWithPath: CommandLine.arguments[3]),
                expected: URL(fileURLWithPath: CommandLine.arguments[4])
            )
        }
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
        if action == "retention-contracts" { return try checkAdditionalRetention(home) }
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

private extension SaveTransactionJourney {
    struct LocalizedBackupName: SaveProvider {
        func describeSnapshot(files: [SaveFile], createdAt: String) throws -> SaveObject? {
            ["defaultName": "Before edit", "localizedPresentation": ["en": ["name": "Before edit", "details": []]]]
        }
    }

    struct RetentionFixture {
        let home: URL
        let service: CoreSaveService
        let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
        let peer = SaveKey(rootID: "main", relativePath: "Slot2.json")

        init(_ base: URL, _ name: String, hot: Bool = false, provider: any SaveProvider = DefaultSaveProvider()) throws {
            home = base.appendingPathComponent(name, isDirectory: true)
            let root = home.appendingPathComponent("fixture", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let spec = SaveManagement(roots: [.init(id: "main", path: root.path, include: ["*.json"])],
                                      hotBackup: true, restorePolicy: "stoppedOnly", stagedRestore: true)
            service = try CoreSaveService(gameID: "reference_fixture", spec: spec,
                                          dataDirectory: home.appendingPathComponent("data/reference_fixture"),
                                          home: home, provider: provider, running: { hot })
            try value(1).write(to: service.live(key).url)
            try value(2).write(to: service.live(peer).url)
        }

        func value(_ gold: Int) -> Data { Data("{\"formatVersion\":1,\"gold\":\(gold)}".utf8) }
        var policy: URL { service.saveRoot.appendingPathComponent("automatic-backup-policy.json") }

        func configure(_ count: Int = 1, _ bytes: Int = 1_048_576) throws {
            _ = try service.configureRetention(["maxCount": count, "maxBytes": bytes])
        }

        func replace(_ gold: Int, at destination: SaveKey? = nil, verify: () throws -> Void = {}) throws -> SaveObject {
            let selected = destination ?? key
            return try service.replace([selected: value(gold)], expectedPaths: [selected: service.live(selected).physicalPath],
                                       verify: verify)
        }

        func rows() throws -> [String: SaveObject] {
            try Dictionary(uniqueKeysWithValues: service.snapshotRows().map { ($0["id"] as! String, $0) })
        }

        func assertNoStagedPolicy() throws {
            let names = try FileManager.default.contentsOfDirectory(atPath: service.saveRoot.path)
            try require(!names.contains { $0.hasPrefix(".automatic-backup-policy.json.") }, "policy staging residue")
        }
    }

    static func expectSaveFailure(_ code: String, _ body: () throws -> Void) throws {
        do {
            try body()
            fatalError("expected \(code)")
        } catch let failure as SaveFailure {
            try require(failure.code == code, "expected \(code), got \(failure)")
        }
    }

    static func checkAdditionalRetention(_ home: URL) throws {
        do {
            let f = try RetentionFixture(home, "default-cap")
            var latest = ""
            for gold in 11...32 { latest = try f.replace(gold)["previousSnapshotId"] as! String }
            let rows = try f.rows()
            try require(rows.count == 20 && rows[latest] != nil, "default retention cap")
            try require(rows.values.allSatisfy {
                $0["valid"] as? Bool == true && $0["origin"] as? String == "automaticPreEdit"
                    && $0["retentionEligible"] as? Bool == true
            }, "default retention eligibility")
            try require(f.service.read(f.key, snapshotID: latest) == f.value(31), "newest checkpoint bytes")
        }
        do {
            let f = try RetentionFixture(home, "configure")
            for gold in 11...13 { _ = try f.replace(gold) }
            try f.configure()
            try require(f.rows().count == 3, "configuring pruned before a verified edit")
            let reloaded = try CoreSaveService(gameID: f.service.gameID, spec: f.service.spec,
                                               dataDirectory: f.service.dataDirectory, home: f.home, running: { false })
            try require((reloaded.listState()["retention"] as? SaveObject)?["maxCount"] as? Int == 1, "policy reload")
            _ = try f.replace(14)
            try require(f.rows().count == 1, "next verified edit did not apply policy")
            let previous = try Data(contentsOf: f.policy)
            for (count, size) in [(0, 10), (true, 10), (1, 0), (1, false)] as [(Any, Any)] {
                try expectSaveFailure("invalid_request") {
                    _ = try f.service.configureRetention(["maxCount": count, "maxBytes": size])
                }
            }
            try require(Data(contentsOf: f.policy) == previous, "invalid policy changed saved bytes")
            try "{invalid".write(to: f.policy, atomically: true, encoding: .utf8)
            let written = try f.replace(15)
            try require(f.rows().count == 2, "malformed policy authorized pruning")
            try require((written["retention"] as? SaveObject)?["warning"] as? String == "policy_invalid",
                        "invalid policy warning")
            try require((f.service.listState()["retention"] as? SaveObject)?["policyValid"] as? Bool == false,
                        "malformed policy reported valid")
            try f.configure(3, 4096)
            let repaired = try f.service.listState()["retention"] as! SaveObject
            try require(repaired["policyValid"] as? Bool == true && repaired["maxCount"] as? Int == 3
                        && repaired["maxBytes"] as? Int == 4096, "explicit repair")
            if geteuid() != 0 {
                let original = try Data(contentsOf: f.policy)
                guard chmod(f.policy.path, 0) == 0 else { throw savePOSIXError() }
                defer { _ = chmod(f.policy.path, 0o600) }
                do {
                    try f.configure()
                    fatalError("replaced an unreadable policy")
                } catch POSIXError.EACCES {}
                guard chmod(f.policy.path, 0o600) == 0 else { throw savePOSIXError() }
                try require(Data(contentsOf: f.policy) == original, "denied read changed the policy")
                try f.assertNoStagedPolicy()
                try f.configure(2, 8192)
                try require((f.service.listState()["retention"] as? SaveObject)?["maxCount"] as? Int == 2,
                            "policy was not writable after access recovered")
            }
        }
        do {
            let f = try RetentionFixture(home, "snapshot-protection", provider: LocalizedBackupName())
            let manual = try f.service.backup()
            try require(manual.row["automaticName"] as? Bool == true, "provider did not supply an automatic name")
            let legacy = try f.service.backup()
            _ = try f.service.updateSnapshot(legacy.id) {
                for field in ["origin", "protected", "retentionEligible", "createdAtNs"] { $0.removeValue(forKey: field) }
            }
            let automatic = try f.replace(11)["previousSnapshotId"] as! String
            _ = try f.service.manage("core.save.rename", params: ["snapshotId": automatic, "name": "Keep checkpoint"])
            let named = try f.service.createSnapshot(hot: false, origin: "automaticPreEdit", name: "Explicit") {
                try f.service.resolve()
            }
            _ = try f.service.updateSnapshot(named.id) { $0["retentionEligible"] = true }
            try f.configure()
            _ = try f.replace(12)
            let latest = try f.replace(13)["previousSnapshotId"] as! String
            let rows = try f.rows()
            try require(Set(rows.keys) == [manual.id, legacy.id, automatic, named.id, latest], "pruned a protected copy")
            try require(rows[manual.id]?["origin"] as? String == "manual"
                        && rows[legacy.id]?["origin"] as? String == "unclassified", "name inferred snapshot origin")
            try require(rows[automatic]?["origin"] as? String == "automaticPreEdit"
                        && rows[automatic]?["protected"] as? Bool == true
                        && rows[named.id]?["protected"] as? Bool == true, "rename or explicit name did not protect")
            _ = try f.service.manage("core.save.protect", params: ["snapshotId": automatic, "protected": false])
            _ = try f.replace(14)
            try require(f.rows()[automatic] == nil && f.rows()[named.id] != nil, "explicit unprotect changed the wrong copy")
        }
        do {
            let f = try RetentionFixture(home, "byte-floor")
            try f.configure(1, 1)
            _ = try f.replace(11)
            let latest = try f.replace(12)["previousSnapshotId"] as! String
            let state = try f.service.listState()
            try require(Set(f.rows().keys) == [latest], "byte budget removed the recovery floor")
            try require((state["retention"] as? SaveObject)?["overBudget"] as? Bool == true
                        && ((state["storageUsage"] as? SaveObject)?["automaticBytes"] as? Int ?? 0) > 1,
                        "underreported the recovery floor")
            try require(f.service.read(f.key, snapshotID: latest) == f.value(11), "unverified byte-budget checkpoint")
        }
        do {
            let f = try RetentionFixture(home, "indeterminate-claim", hot: true)
            try f.configure()
            let pinned = try f.replace(11)["previousSnapshotId"] as! String
            try require(f.service.restore(pinned, preserve: true)["staged"] as? Bool == true, "not staged")
            let latest = try f.replace(12)["previousSnapshotId"] as! String
            try require(Set(f.rows().keys) == [pinned, latest], "pruned a staged input")
            let marker = f.service.saveRoot.appendingPathComponent("staged-restore.json")
            let claim = marker.deletingLastPathComponent().appendingPathComponent(".staged-restore-applying-fixture.json")
            try FileManager.default.moveItem(at: marker, to: claim)
            let written = try f.replace(13)
            try require((written["retention"] as? SaveObject)?["warning"] as? String == "recovery_pending"
                        && f.rows().count == 3 && FileManager.default.fileExists(atPath: claim.path),
                        "indeterminate claim permitted eviction")
        }
        do {
            let f = try RetentionFixture(home, "rollback-retention", hot: true)
            try f.configure()
            let prior = try f.replace(11)["previousSnapshotId"] as! String
            try expectSaveFailure("rollback_failed") {
                _ = try f.replace(81) {
                    let folder = try f.service.live(f.key).url.deletingLastPathComponent()
                    let held = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                        .first { $0.lastPathComponent.hasPrefix(".trainer-hot-save-") }!
                    try FileManager.default.removeItem(at: held)
                    throw FailedVerification()
                }
            }
            let before = try Set(f.rows().keys)
            let recovery = try f.service.recoveryFolders()
            try require(recovery.count == 1, "retention lost rollback evidence")
            try expectSaveFailure("rollback_failed") { _ = try f.replace(99) }
            let sibling = try f.replace(22, at: f.peer)
            let peerID = sibling["previousSnapshotId"] as! String
            try require(sibling["replaced"] as? Bool == true
                        && (sibling["retention"] as? SaveObject)?["warning"] as? String == "recovery_pending",
                        "unresolved target blocked the peer or authorized pruning")
            try require(f.service.live(f.key).data() == f.value(81)
                        && f.service.live(f.peer).data() == f.value(22)
                        && before.isSubset(of: Set(f.rows().keys)), "unresolved target or retained copy changed")
            let baseline = recovery[0].appendingPathComponent("files/main/Slot1.json")
            try Data(contentsOf: baseline).write(to: f.service.live(f.key).url)
            let next = try f.replace(33)
            let outcome = next["retention"] as! SaveObject
            try require(outcome["warning"] as? String == ""
                        && Set(outcome["deletedIds"] as! [String]) == [prior, peerID],
                        "verified recovery did not restore normal retention")
            try require(before.subtracting([prior]).isSubset(of: Set(f.rows().keys))
                        && f.service.recoveryFolders() == recovery
                        && Data(contentsOf: baseline) == f.value(11), "pruned failed backup or resolved recovery")
        }
        do {
            let f = try RetentionFixture(home, "legacy-recovery")
            try f.configure()
            let folder = f.service.transactions.appendingPathComponent(".rollback-legacy/files/main")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let baseline = folder.appendingPathComponent("Slot1.json")
            try f.value(1).write(to: baseline)
            try f.value(2).write(to: folder.appendingPathComponent("Slot2.json"))
            try f.value(99).write(to: f.service.live(f.key).url)
            try expectSaveFailure("rollback_failed") { _ = try f.replace(11) }
            try Data(contentsOf: baseline).write(to: f.service.live(f.key).url)
            let first = try f.replace(11)["previousSnapshotId"] as! String
            let reloaded = try CoreSaveService(gameID: f.service.gameID, spec: f.service.spec,
                                               dataDirectory: f.service.dataDirectory, home: f.home, running: { false })
            let live = try reloaded.live(f.key)
            let next = try reloaded.replace([f.key: f.value(12)], expectedPaths: [f.key: live.physicalPath], verify: {})
            let outcome = next["retention"] as! SaveObject
            try require(outcome["warning"] as? String == "" && outcome["deletedIds"] as? [String] == [first]
                        && live.data() == f.value(12) && Data(contentsOf: baseline) == f.value(1),
                        "restart reopened a resolved pre-marker recovery")
        }
        do {
            let f = try RetentionFixture(home, "unverified-checkpoint")
            try f.configure()
            let first = try f.replace(11)["previousSnapshotId"] as! String
            let result = try f.replace(12) {
                let latest = try f.service.inventory().first { $0.lastPathComponent != first }!
                try f.value(99).write(to: latest.appendingPathComponent("files/main/Slot1.json"))
            }
            try require(result["replaced"] as? Bool == true
                        && (result["retention"] as? SaveObject)?["warning"] as? String == "cleanup_failed"
                        && f.rows().count == 2 && f.service.live(f.key).data() == f.value(12),
                        "corrupt checkpoint authorized eviction or hid the committed edit")
        }
        do {
            let f = try RetentionFixture(home, "inventory")
            let backup = try f.service.backup()
            let malformed = try f.service.backup()
            _ = try f.service.updateSnapshot(malformed.id) { $0["origin"] = ["automaticPreEdit"] }
            let corrupted = Data("larger corrupt payload".utf8)
            let extra = Data("additional bytes".utf8)
            let outside = f.home.appendingPathComponent("outside")
            try Data(repeating: 0, count: 10_000).write(to: outside)
            try corrupted.write(to: backup.directory.appendingPathComponent("files/main/Slot1.json"))
            try extra.write(to: backup.directory.appendingPathComponent("extra"))
            try FileManager.default.createSymbolicLink(at: backup.directory.appendingPathComponent("link"), withDestinationURL: outside)
            let rows = try f.rows()
            let expected = corrupted.count + extra.count + f.value(2).count + outside.path.utf8.count
                + (try Data(contentsOf: backup.directory.appendingPathComponent("manifest.json"))).count
            let bad = rows[backup.id]!
            try require(bad["valid"] as? Bool == false && bad["origin"] as? String == "unclassified"
                        && bad["storageBytes"] as? Int == expected && expected < 10_000,
                        "invalid backup ignored bytes or followed an external link")
            let wrongOrigin = rows[malformed.id]!
            try require(wrongOrigin["valid"] as? Bool == false && wrongOrigin["origin"] as? String == "unclassified",
                        "malformed origin became eligible")
            let summed = rows.values.compactMap { $0["storageBytes"] as? Int }.reduce(0, +)
            try require((f.service.listState()["storageUsage"] as? SaveObject)?["snapshotBytes"] as? Int == summed,
                        "inventory did not count invalid copies")
        }
        if geteuid() != 0 {
            let f = try RetentionFixture(home, "unknown-size")
            try f.configure()
            _ = try f.replace(11)
            var denied = [URL]()
            defer { for url in denied { _ = chmod(url.path, 0o700) } }
            let result = try f.replace(12) {
                for copy in try f.service.inventory() {
                    let hidden = copy.appendingPathComponent("unreadable", isDirectory: true)
                    try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: false)
                    guard chmod(hidden.path, 0) == 0 else { throw savePOSIXError() }
                    denied.append(hidden)
                }
            }
            let state = try f.service.listState()
            try require((result["retention"] as? SaveObject)?["warning"] as? String == "usage_unavailable"
                        && (state["storageUsage"] as? SaveObject)?["unknownSnapshotSizes"] as? Int == 2
                        && (state["retention"] as? SaveObject)?["usageComplete"] as? Bool == false
                        && f.rows().count == 2, "unknown backup size treated as zero or permitted eviction")
        }
        print("save-retention-contracts-ok")
    }
}
