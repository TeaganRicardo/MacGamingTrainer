import Foundation

extension SaveTransactionJourney {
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
    }
}
