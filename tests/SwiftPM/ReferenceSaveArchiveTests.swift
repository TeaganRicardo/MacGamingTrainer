import Foundation
import XCTest
@testable import ReferenceFixtureWorker

final class ReferenceSaveArchiveTests: XCTestCase {
    private enum SaveFixtureFailure: Error { case conditionFailed }

    private static func require(_ test: @autoclosure () throws -> Bool, _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        guard try test() else {
            XCTFail(label, file: file, line: line)
            throw SaveFixtureFailure.conditionFailed
        }
    }

    private func withHome(_ check: (URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try check(home)
    }

    func testBackupRetentionAndSnapshotProtection() throws {
        try withHome(Self.checkAdditionalRetention)
    }

    func testSnapshotInventoryIgnoresFinderMetadataButRejectsUnexpectedPayload() throws {
        try withHome { home in
            let fixture = try RetentionFixture(home, "finder-metadata")
            let backup = try fixture.service.backup()
            let payload = backup.directory.appendingPathComponent("files", isDirectory: true)
            let nested = payload.appendingPathComponent("main", isDirectory: true)
            try Data("finder-root-metadata".utf8).write(to: payload.appendingPathComponent(".DS_Store"))
            try Data("finder-nested-metadata".utf8).write(to: nested.appendingPathComponent(".DS_Store"))

            let verified = try fixture.service.snapshot(backup.id)
            XCTAssertEqual(verified.id, backup.id)
            XCTAssertEqual(verified.directory, backup.directory)
            XCTAssertEqual(Set(verified.files.map(\.key)), Set([fixture.key, fixture.peer]))
            let validRows = try fixture.service.snapshotRows()
            XCTAssertEqual(validRows.count, 1)
            let valid = try XCTUnwrap(validRows.first)
            XCTAssertEqual(valid["id"] as? String, backup.id)
            XCTAssertEqual(valid["valid"] as? Bool, true)
            XCTAssertEqual(valid["error"] as? String, "")
            XCTAssertEqual(SaveSnapshot.displayTimestamp(for: "2026-12-13T03:45:12Z"), "2026-12-13 03:45")
            let defaultName = try XCTUnwrap(valid["name"] as? String)
            XCTAssertNotNil(defaultName.wholeMatch(of: #/\A[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\z/#))

            try Data("unlisted-payload".utf8).write(to: nested.appendingPathComponent("unlisted.bin"))
            let invalidRows = try fixture.service.snapshotRows()
            XCTAssertEqual(invalidRows.count, 1)
            let invalid = try XCTUnwrap(invalidRows.first)
            XCTAssertEqual(invalid["id"] as? String, backup.id)
            XCTAssertEqual(invalid["valid"] as? Bool, false)
            XCTAssertFalse(try XCTUnwrap(invalid["error"] as? String).isEmpty)
            XCTAssertThrowsError(try fixture.service.snapshot(backup.id))
        }
    }

    func testApplyChecksTheConfirmedTargetBeforeWritingOrBackingUp() throws {
        // Reference's ordinary fixture exposes only Slot1; use the same byte codec with two explicit members.
        struct MultiSlotCodec: SaveEditorCodec {
            typealias Document = ReferenceSaveCodec.Document
            let reference = ReferenceSaveCodec()
            func sources(_ files: [SaveFile]) -> [SaveObject] { files.map { $0.key.identity } }
            func defaultSource(_ files: [SaveFile]) -> SaveKey? { files.first?.key }
            func decode(_ bytes: Data) throws -> Document { try reference.decode(bytes) }
            func encode(_ document: Document) -> Data { reference.encode(document) }
            func domains(_ document: Document, language: String) -> [SaveObject] { reference.domains(document, language: language) }
            func rows(_ document: Document, language: String) -> [SaveObject] { reference.rows(document, language: language) }
            func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
                try reference.edit(&draft, entryID: entryID, operation: operation, value: value)
            }
        }
        try withHome { home in
            let f = try RetentionFixture(home, "retarget-without-receipt")
            let editor = CoreSaveEditor(service: f.service, codec: MultiSlotCodec())
            let opened = try editor.dispatch("save_editor_open", params: [
                "contract": TrainerSaveEditorContract.version, "source": f.key.identity, "target": f.key.identity
            ])
            let scope = opened.filter { ["workspaceId", "baselineGeneration"].contains($0.key) }
            _ = try editor.dispatch("save_editor_stage", params: scope.merging([
                "entryId": "gold", "operation": "set", "value": 46
            ]) { _, new in new })

            // The Worker changed the write target but the old Host never received that retarget receipt.
            _ = try editor.dispatch("save_editor_target", params: scope.merging(["target": f.peer.identity]) { _, new in new })
            try Self.expectSaveFailure("save_target_changed") {
                _ = try editor.dispatch("save_editor_apply", params: scope.merging([
                    "expectedTarget": f.key.identity
                ]) { _, new in new })
            }
            try Self.require(f.service.live(f.key).data() == f.value(1) && f.service.live(f.peer).data() == f.value(2),
                             "A rejected target write altered a save")
            try Self.require(f.rows().isEmpty, "A wrong target request made a backup before refusal")
            let draft = try editor.dispatch("save_editor_review", params: ["workspaceId": scope["workspaceId"]!])
            XCTAssertEqual(draft["count"] as? Int, 1)

            // A new explicit target selection can apply the same preserved draft without replay or guessing.
            _ = try editor.dispatch("save_editor_target", params: scope.merging(["target": f.peer.identity]) { _, new in new })
            let applied = try editor.dispatch("save_editor_apply", params: scope.merging([
                "expectedTarget": f.peer.identity
            ]) { _, new in new })
            XCTAssertEqual(applied["target"] as? [String: String], f.peer.identity)
            XCTAssertEqual(applied["verified"] as? Bool, true)
            try Self.require(f.service.live(f.key).data() == f.value(1)
                && ReferenceSaveCodec().decode(f.service.live(f.peer).data()).gold == 46,
                "The confirmed target did not receive exactly the staged edit")
        }
    }

    func testHistoricalArchivesRestoreAndEditExactBytes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        try withHome { home in
            try Self.exerciseHistoricalReferenceSaves(
                home: home,
                fixture: root.appendingPathComponent("tests/fixtures/reference_fixture/historical_reference_save"),
                manifest: root.appendingPathComponent("ContractFixtures/reference_module/module.json")
            )
        }
    }

    func testMixedManagementReceiptsKeepCompleteWireBodiesAndScope() throws {
        let wide = UInt64.max
        let empty = NSNull()
        let checks: [SaveObject] = [["id": "check", "name": "fixture.check", "ok": true,
            "detail": "fixture.detail", "detailArguments": ["one"], "opaqueCount": wide]]
        let profile: SaveObject = ["profiles": [["id": "p", "name": "Fixture", "updatedAt": "now",
            "future": ["n": wide, "optional": empty]]], "loadedProfile": "Fixture",
            "shortcuts": ["layoutVersion": 1, "future": [wide, empty]],
            "connected": true, "dynamic": ["value": 9_007_199_254_740_993 as Int64]]
        let diagnostic: SaveObject = ["checks": checks, "state": ["wide": wide, "empty": empty],
            "reportExtension": [wide, empty]]
        let malformedOptional: SaveObject = ["profiles": [false, empty], "loadedProfile": empty, "shortcuts": "legacy"]
        let identity = BackendProtocolExpectation(gameID: "reference_fixture", hostProtocolVersion: 1, moduleProtocolVersion: 1)
        let cases: [SaveObject] = [profile, malformedOptional,
            ["diagnostics": diagnostic, "connected": false, "outside": wide], ["diagnostics": empty]]
        for original in cases {
            let reply = WorkerReply(original, target: ["kind": "process", "pid": 42])
            let envelope = try BackendFiles.json(reply.wireResponse.encode(id: "fixture", identity: identity))
            XCTAssertEqual(envelope["id"] as? String, "fixture")
            XCTAssertEqual(envelope["ok"] as? Bool, true)
            let scope = try XCTUnwrap(envelope["targetScope"] as? SaveObject)
            XCTAssertEqual(scope["kind"] as? String, "process")
            XCTAssertEqual(BackendFiles.integer(scope["pid"]), 42)
            let result = try XCTUnwrap(envelope["result"] as? SaveObject)
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: original, options: .sortedKeys),
                           try JSONSerialization.data(withJSONObject: result, options: .sortedKeys))
        }
        let state = try XCTUnwrap(WorkerReply(["v": wide], target: ["kind": "process", "pid": 42]).errorObservation)
        XCTAssertEqual(state.fields["v"], .unsigned(wide))
        guard case .process(42) = state.target else { return XCTFail("Error state lost the process scope.") }
        let invalid = WorkerReply(["nonfinite": Double.nan])
        XCTAssertNil(invalid.errorObservation)
        let deferred = invalid.wireResponse
        XCTAssertThrowsError(try deferred.encode(id: "fixture", identity: identity))
    }

    func testManagementReceiptKeepsOpaqueRowsAndCommittedWarning() throws {
        try withHome { home in
            let f = try RetentionFixture(home, "typed-management", hot: true, provider: LocalizedBackupName())
            let identity = BackendProtocolExpectation(gameID: f.service.gameID, hostProtocolVersion: 1, moduleProtocolVersion: 1)

            func send(_ command: TrainerSaveRequest.Command, _ fields: BackendFields = [:]) throws -> SaveObject {
                let reply = try f.service.managementReply(command.rawValue, fields: fields)
                let encoded = try reply.encode(id: "save", identity: identity)
                let envelope = try BackendFiles.json(encoded)
                XCTAssertEqual(envelope["id"] as? String, "save")
                XCTAssertEqual(envelope["ok"] as? Bool, true)
                XCTAssertEqual((envelope["targetScope"] as? SaveObject)?["kind"] as? String, "independent")
                XCTAssertNil(envelope["state"])
                return try XCTUnwrap(envelope["result"] as? SaveObject)
            }

            let inventoryKeys: Set<String> = ["snapshots", "retention", "storageUsage", "pendingRestore",
                                               "pendingRestoreSnapshotIds", "recoveryPaths", "leftovers", "namingWarning"]
            let empty = try send(.list)
            XCTAssertEqual(Set(empty.keys), inventoryKeys)
            XCTAssertTrue(empty["pendingRestore"] is NSNull)
            XCTAssertEqual(empty["pendingRestoreSnapshotIds"] as? [String], [])
            XCTAssertEqual((empty["snapshots"] as? [SaveObject])?.count, 0)

            let backup = try send(.backup)
            XCTAssertEqual(Set(backup.keys), inventoryKeys.union(["operation"]))
            let operation = try XCTUnwrap(backup["operation"] as? SaveObject)
            let id = try XCTUnwrap(operation["id"] as? String)
            let first = try XCTUnwrap((backup["snapshots"] as? [SaveObject])?.first)
            let expected = try f.service.snapshot(id).row
            for row in [first, operation] {
                XCTAssertEqual(try JSONSerialization.data(withJSONObject: row, options: .sortedKeys),
                               try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys))
            }
            XCTAssertEqual((first["localizedPresentation"] as? [String: SaveObject])?["en"]?["name"] as? String,
                           "Before edit")

            let staged = try send(.restore, ["snapshotId": .string(id)])
            let pending = try XCTUnwrap(staged["pendingRestore"] as? SaveObject)
            XCTAssertEqual(staged["pendingRestoreSnapshotIds"] as? [String], [id])
            XCTAssertEqual(pending["snapshotId"] as? String, id)
            XCTAssertEqual(pending["preserveCurrent"] as? Bool, true)
            XCTAssertEqual(pending["canRetryWhileRunning"] as? Bool, false)
            let observation = try XCTUnwrap(pending["observationId"] as? String)
            for bad: BackendValue in [.null, .bool(true), .string(""), .string(observation + "x")] {
                XCTAssertThrowsError(try send(.cancelStaged, ["observationId": bad]))
                XCTAssertThrowsError(try send(.applyStaged, ["snapshotId": .string(id), "observationId": bad]))
            }
            XCTAssertThrowsError(try send(.applyStaged, ["observationId": .string(observation)]))
            XCTAssertThrowsError(try send(.cancelStaged, ["observationId": .string(observation), "snapshotId": .string(id)]))
            let cancelled = try send(.cancelStaged, ["observationId": .string(observation)])
            XCTAssertTrue(cancelled["pendingRestore"] is NSNull)
            XCTAssertEqual((cancelled["operation"] as? SaveObject)?["cancelled"] as? Bool, true)
            XCTAssertEqual((cancelled["operation"] as? SaveObject)?["observationId"] as? String, observation)
            // An older Host sends no additional fields.
            _ = try send(.restore, ["snapshotId": .string(id)])
            XCTAssertTrue(try send(.cancelStaged)["pendingRestore"] is NSNull)

            // The policy update succeeds; only the shared follow-up inventory
            // fails because the isolated recovery directory is now a file.
            try Data().write(to: f.service.transactions)
            XCTAssertThrowsError(try send(.list))
            let bytes: Int64 = 9_007_199_254_740_991
            let committed = try send(.retention, ["maxCount": .integer(3), "maxBytes": .integer(bytes)])
            XCTAssertEqual(Set(committed.keys), ["operation", "stateRefreshFailed"])
            XCTAssertEqual(committed["stateRefreshFailed"] as? Bool, true)
            XCTAssertEqual(BackendFiles.integer((committed["operation"] as? SaveObject)?["maxBytes"]), Int(bytes))
            XCTAssertEqual(try BackendFiles.integer(BackendFiles.json(Data(contentsOf: f.policy))["maxBytes"]), Int(bytes))
            XCTAssertEqual(try Data(contentsOf: f.service.live(f.key).url), f.value(1))
            XCTAssertEqual(try Data(contentsOf: f.service.live(f.peer).url), f.value(2))
        }
    }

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
            XCTFail("expected \(code)"); throw SaveFixtureFailure.conditionFailed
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
                    XCTFail("replaced an unreadable policy"); throw SaveFixtureFailure.conditionFailed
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
            _ = try f.service.manage(.rename(id: automatic, name: "Keep checkpoint"))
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
            _ = try f.service.manage(.protect(id: automatic, protected: false))
            _ = try f.replace(14)
            try require(f.rows()[automatic] == nil && f.rows()[named.id] != nil, "explicit unprotect changed the wrong copy")
        }
    }

    /// Restore exact checkpoints written by old Python without running that oracle.
    private static func exerciseHistoricalReferenceSaves(home: URL, fixture: URL, manifest: URL) throws {
        struct Checkpoint: Decodable { let id: String; let manifestSHA256: String; let memberSHA256: String }
        struct Provenance: Decodable { let pythonApply: Checkpoint; let pythonRestoreOfSwift: Checkpoint }
        struct Manifest: Decodable { let id: String; let saveManagement: SaveManagement }
        let manifestData = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
        let gameID = manifestData.id
        let spec = manifestData.saveManagement
        let original = try Data(contentsOf: fixture.appendingPathComponent("python-pre-apply/files/main/Slot1.json"))
        let updated = try Data(contentsOf: fixture.appendingPathComponent("python-pre-restore/files/main/Slot1.json"))
        let archived = try JSONDecoder().decode(Provenance.self, from: Data(contentsOf: fixture.appendingPathComponent("provenance.json")))
        let cases = [
            ("python-pre-apply", archived.pythonApply, updated, original, 46, 12),
            ("python-pre-restore", archived.pythonRestoreOfSwift, original, updated, 12, 46),
        ]
        let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
        for (name, checkpoint, initial, restored, initialGold, restoredGold) in cases {
            let isolated = home.appendingPathComponent(name)
            let store = try CoreSaveService(gameID: gameID, spec: spec,
                dataDirectory: isolated.appendingPathComponent("data"), home: isolated, running: { false })
            let slot = try store.live(key)
            let files = FileManager.default
            try files.createDirectory(at: slot.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try initial.write(to: slot.url)
            try files.createDirectory(at: store.snapshots, withIntermediateDirectories: true)
            let directory = store.snapshots.appendingPathComponent(checkpoint.id)
            try files.copyItem(at: fixture.appendingPathComponent(name), to: directory)

            let metadata = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
            XCTAssertTrue(saveHash(metadata) == checkpoint.manifestSHA256 && saveHash(restored) == checkpoint.memberSHA256)
            try Self.require(store.read(key, snapshotID: checkpoint.id) == restored, "Historical member did not verify")
            let editor = CoreSaveEditor(service: store, codec: ReferenceSaveCodec())
            func open(_ actual: Data, gold: Int) throws -> SaveObject {
                let opened = try editor.dispatch("save_editor_open", params: ["source": key.identity])
                XCTAssertTrue(opened["sourceSHA256"] as? String == saveHash(actual))
                XCTAssertTrue(opened["recoveryPath"] is NSNull && opened["recoveryUnresolved"] as? Bool == false)
                let context = opened.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
                let page = try editor.dispatch("save_editor_query", params: context.merging(["domain": "inventory"]) { _, new in new })
                let goldRow: SaveObject = [
                    "id": "gold", "baselineGeneration": context["baselineGeneration"]!, "domain": "inventory",
                    "name": "Gold", "englishName": "Gold", "group": "Currency", "groupId": "currency",
                    "owner": "Player", "ownerId": "player", "valueType": "integer", "value": gold, "displayValue": String(gold),
                    "editable": true, "operations": ["set"], "choices": [SaveObject](), "constraints": NSNull(),
                    "warning": NSNull(), "hasChildren": false,
                ]
                let rows = page["rows"] as! [SaveObject]
                // Compare the entire JSON response, without Foundation's platform-dependent collection bridging.
                let actualRows = try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys)
                let expectedRows = try JSONSerialization.data(withJSONObject: [goldRow], options: .sortedKeys)
                try Self.require(actualRows == expectedRows,
                    "\(name): historical Gold row mismatch: \(String(decoding: actualRows, as: UTF8.self))")
                try Self.require(slot.data() == actual, "Historical query changed bytes")
                return context
            }

            _ = try open(initial, gold: initialGold)
            let result = try store.manage(.restore(id: checkpoint.id, preserveCurrent: true))
            let receipt = result["operation"] as! SaveObject
            let previous = receipt["previousSnapshotId"] as! String
            XCTAssertTrue(receipt["restored"] as? Bool == true && receipt["snapshotId"] as? String == checkpoint.id)
            XCTAssertTrue((result["snapshots"] as? [SaveObject])?.count == 2)
            try Self.require(slot.data() == restored, "Historical restore changed bytes")
            try Self.require(store.read(key, snapshotID: previous) == initial, "Historical restore lost the replaced file")

            editor.close()
            let context = try open(restored, gold: restoredGold)
            let stage = context.merging(["entryId": "gold", "operation": "set", "value": initialGold]) { _, new in new }
            let reviewed = try editor.dispatch("save_editor_stage", params: stage)
            XCTAssertTrue(reviewed["count"] as? Int == 1)
            try Self.require(slot.data() == restored, "Staging a historical slot wrote to disk")
            let applied = try editor.dispatch("save_editor_apply", params: context)
            XCTAssertTrue(applied["verified"] as? Bool == true && applied["changeCount"] as? Int == 1)
            XCTAssertTrue(applied["runtimeReloaded"] as? Bool == false && applied["installedSHA256"] as? String == saveHash(initial))
            XCTAssertTrue(applied["baselineGeneration"] as? String != context["baselineGeneration"] as? String)
            try Self.require(slot.data() == initial, "Swift edit lost historical bytes")
            // The receipt records both sides of the edit; later replies describe the file now on disk.
            XCTAssertTrue(applied["sourceSHA256"] as? String == saveHash(restored))
            let rotated = applied.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
            let retargeted = try editor.dispatch("save_editor_target",
                params: rotated.merging(["target": key.identity]) { _, new in new })
            XCTAssertTrue(retargeted["sourceSHA256"] as? String == saveHash(initial))
            do { _ = try editor.dispatch("save_editor_stage", params: stage); XCTFail("Accepted the retired generation"); throw SaveFixtureFailure.conditionFailed }
            catch let failure as SaveFailure {
                XCTAssertTrue(failure.code == "stale_baseline" && failure.presentation == "host.saveEditor.staleBaseline")
            }
            editor.close()

            // A backup is not changed by applying it to the live file, so its hash stays.
            let backup = try editor.dispatch("save_editor_open",
                params: ["source": key.identity, "snapshotId": previous, "target": key.identity])
            XCTAssertTrue(backup["sourceSHA256"] as? String == saveHash(initial))
            let fromBackup = backup.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
            _ = try editor.dispatch("save_editor_stage",
                params: fromBackup.merging(["entryId": "gold", "operation": "set", "value": restoredGold]) { _, new in new })
            let written = try editor.dispatch("save_editor_apply", params: fromBackup)
            XCTAssertTrue(written["installedSHA256"] as? String == saveHash(try slot.data()))
            XCTAssertTrue(written["installedSHA256"] as? String != saveHash(initial))
            let next = written.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
            let backupAgain = try editor.dispatch("save_editor_target",
                params: next.merging(["target": key.identity]) { _, new in new })
            XCTAssertTrue(backupAgain["sourceSHA256"] as? String == saveHash(initial))
            editor.close()
            let text = String(decoding: initial, as: UTF8.self)
            for invalid in [
                Data("{".utf8),
                Data(text.replacingOccurrences(of: #""formatVersion":1"#, with: #""formatVersion":2"#).utf8),
                Data(text.replacingOccurrences(of: #""gold" :"#, with: #""gold":0,"gold" :"#).utf8),
            ] {
                try invalid.write(to: slot.url)
                do { _ = try editor.dispatch("save_editor_open", params: ["source": key.identity]); XCTFail("Opened invalid historical bytes"); throw SaveFixtureFailure.conditionFailed }
                catch let failure as SaveFailure {
                    XCTAssertTrue(failure.code == "invalid_request" && failure.presentation == "host.backend.error.invalidRequest")
                }
                try Self.require(slot.data() == invalid, "Refusing an invalid historical slot changed it")
            }
        }
    }

    func testWorkerRouterPropagatesNegotiatedIdentityToDiagnostics() throws {
        final class DiagnosticsPeerAdapter: WorkerAdapter {
            let report: WorkerDiagnosticsReport

            init(dataDirectory: URL) throws {
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
                report = WorkerDiagnosticsReport(
                    manifestURL: root.appendingPathComponent("ContractFixtures/reference_module/module.json")
                )
            }

            func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
                report.configure(identity: identity)
            }

            func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
                XCTAssertEqual(request.command, "diagnostics")
                let check: [String: Any] = ["id": "protocol", "name": "protocol", "ok": true, "detail": "ok",
                                            "detailArguments": [String(report.identity.hostProtocolVersion)]]
                let reply = WorkerReply(["diagnostics": report.make(checks: [check], state: [:])])
                return reply.wireResponse
            }

            func close() {}
        }

        try withHome { home in
            let negotiated = BackendProtocolExpectation(
                gameID: "reference_fixture",
                hostProtocolVersion: 5,
                moduleProtocolVersion: 1,
                hostProtocolRange: BackendHostProtocolRange(minimum: 5, maximum: 6)
            )
            XCTAssertNotEqual(negotiated.hostProtocolVersion, WorkerConfiguration.identity.hostProtocolVersion)
            let router = try WorkerRouter(adapter: try DiagnosticsPeerAdapter(dataDirectory: home), identity: negotiated)

            let helloRequest = try XCTUnwrap(BackendInboundRequest.parse(Data(#"{"id":"h1","command":"hello","params":{}}"#.utf8)))
            let helloJSON = try BackendFiles.json(try router.route(helloRequest))
            XCTAssertEqual(BackendFiles.integer(helloJSON["protocolVersion"]), 5)
            let helloResult = try XCTUnwrap(helloJSON["result"] as? [String: Any])
            XCTAssertEqual(BackendFiles.integer(helloResult["hostProtocolVersion"]), 5)
            let range = try XCTUnwrap(helloResult["hostProtocolRange"] as? [String: Any])
            XCTAssertEqual(BackendFiles.integer(range["minimum"]), 5)
            XCTAssertEqual(BackendFiles.integer(range["maximum"]), 6)

            let diagRequest = try XCTUnwrap(BackendInboundRequest.parse(Data(#"{"id":"d1","command":"diagnostics","params":{}}"#.utf8)))
            let diagJSON = try BackendFiles.json(try router.route(diagRequest))
            XCTAssertEqual(BackendFiles.integer(diagJSON["protocolVersion"]), 5)
            let diagResult = try XCTUnwrap(diagJSON["result"] as? [String: Any])
            let report = try XCTUnwrap(diagResult["diagnostics"] as? [String: Any])
            XCTAssertEqual(BackendFiles.integer(report["protocolVersion"]), 5)
            XCTAssertEqual(BackendFiles.integer(report["moduleProtocolVersion"]), 1)
            let checks = try XCTUnwrap(report["checks"] as? [[String: Any]])
            XCTAssertEqual(checks.first?["detailArguments"] as? [String], ["5"])
        }
    }
}
