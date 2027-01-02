import Foundation
import XCTest
@testable import ReferenceFixtureWorker

/// Core Save keeps documents it cannot use: those from a later version, those it
/// failed to read, and the leftovers of an interrupted operation.
final class SaveManagementSafetyTests: XCTestCase {
    private typealias Fixture = ReferenceSaveArchiveTests.RetentionFixture

    /// Runs inside a capture, after its directory exists and before it is published.
    private final class CaptureHook: SaveProvider {
        var action: (() throws -> Void)?
        func describeSnapshot(files: [SaveFile], createdAt: String) throws -> SaveObject? {
            try action?()
            return nil
        }
    }

    private var home = URL(fileURLWithPath: "/")

    func testBackupIsNamedFromItsOwnCopies() throws {
        final class Naming: SaveProvider {
            var beforeNaming: (() throws -> Void)?
            func describeSnapshot(files: [SaveFile], createdAt: String) throws -> SaveObject? {
                try beforeNaming?()
                let bytes = try files[0].data()
                return ["defaultName": String(decoding: bytes, as: UTF8.self)]
            }
        }
        let naming = Naming()
        let f = try Fixture(home, "captured-name", hot: true, provider: naming)
        // The running game saves again once the copies are complete.
        naming.beforeNaming = { try f.value(9).write(to: f.service.live(f.key).url) }
        let backup = try f.service.backup()
        XCTAssertEqual(try f.service.read(f.key, snapshotID: backup.id), f.value(1))
        XCTAssertEqual(backup.row["name"] as? String, String(decoding: f.value(1), as: UTF8.self))
        XCTAssertEqual(try f.service.live(f.key).data(), f.value(9))
    }

    func testBackupDescriptionKeepsCompleteBoundedSummaries() throws {
        let timestamp = "2027-01-02T09:30:00Z"
        let boundary = String(repeating: "e\u{301}", count: 32)
        let tooManyScalars = boundary + "e\u{301}"
        let longAmount = "Count: " + String(repeating: "9", count: 65)
        let first = "Slot 0: 12,345"
        let next = "Slot 0: 98,765"
        let entries = [first, tooManyScalars, boundary, longAmount, next, "Slot 1: 42", "Broken\nline"]
        let payload = try XCTUnwrap(saveDescription(createdAt: timestamp) { _ in entries })
        let expected = [first, boundary, next, "+4"]
        XCTAssertEqual(payload["defaultName"] as? String, "2027-01-02 09:30")
        XCTAssertEqual(try SaveSnapshot.details(payload["nameDetails"]), expected)
        let localized = try SaveSnapshot.localized(payload["localizedPresentation"])
        XCTAssertEqual((localized["en"] as? SaveObject)?["details"] as? [String],
                       [first, boundary, next, "4 additional summaries omitted"])
        XCTAssertEqual((localized["zh-CN"] as? SaveObject)?["details"] as? [String],
                       [first, boundary, next, "另有 4 条摘要未显示"])
        // A too-long value alone is not a shorter, apparently precise value.
        let omitted = try XCTUnwrap(saveDescription(createdAt: timestamp) { _ in [longAmount] })
        XCTAssertEqual(try SaveSnapshot.details(omitted["nameDetails"]), ["+1"])
        let omittedPresentation = try SaveSnapshot.localized(omitted["localizedPresentation"])
        XCTAssertEqual((omittedPresentation["en"] as? SaveObject)?["details"] as? [String],
                       ["1 additional summary omitted"])
        // Literal detail strings are not omission tokens and must survive unchanged.
        let literal = try XCTUnwrap(saveDescription(createdAt: timestamp) { _ in [first, "+2"] })
        XCTAssertEqual(try SaveSnapshot.details(literal["nameDetails"]), [first, "+2"])
        let literalPresentation = try SaveSnapshot.localized(literal["localizedPresentation"])
        XCTAssertEqual((literalPresentation["en"] as? SaveObject)?["details"] as? [String], [first, "+2"])
        let complete = [first, boundary, next, "Slot 1: 42"]
        let unchanged = try XCTUnwrap(saveDescription(createdAt: timestamp) { _ in complete })
        XCTAssertEqual(try SaveSnapshot.details(unchanged["nameDetails"]), complete)
        XCTAssertNil(saveDescription(createdAt: timestamp) { _ in [] })
    }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    /// The same data directory with the game closed, as the next worker sees it.
    private func stopped(_ f: Fixture, running: @escaping () throws -> Bool = { false }) throws -> CoreSaveService {
        try CoreSaveService(gameID: f.service.gameID, spec: f.service.spec, dataDirectory: f.service.dataDirectory,
                            home: f.home, running: running)
    }

    private func expect(_ code: String, _ presentation: String, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) {
            XCTAssertEqual(($0 as? SaveFailure)?.code, code, line: line)
            XCTAssertEqual(($0 as? SaveFailure)?.presentation, presentation, line: line)
        }
    }

    private func pending(_ service: CoreSaveService) throws -> SaveObject? {
        try service.manage(.list).observation?.pendingRestore
    }

    private func observeQueue(_ service: CoreSaveService) throws -> String {
        try XCTUnwrap(pending(service)?["observationId"] as? String)
    }

    private func leftovers(_ service: CoreSaveService) throws -> [SaveObject] {
        try XCTUnwrap(service.manage(.list).observation).leftovers
    }

    func testFutureSaveDocumentsCanContainNumbersOutsideThisWorkersRange() throws {
        for (index, version) in ["2", String(repeating: "9", count: 350)].enumerated() {
            let f = try Fixture(home, "opaque-\(index)")
            let backup = try f.service.backup()
            let manifest = backup.directory.appendingPathComponent("manifest.json")
            let bytes = Data("{\"schemaVersion\":\(version),\"opaque\":{\"weight\":1e400}}\r\n".utf8)
            try bytes.write(to: manifest)
            XCTAssertEqual(try f.rows()[backup.id]?["newerSchemaVersion"] as? String, version)
            for request: TrainerSaveRequest in [.rename(id: backup.id, name: "Edit"), .delete(id: backup.id)] {
                expect("newer_format", "host.save.error.newerSnapshot") { _ = try f.service.manage(request) }
            }
            XCTAssertEqual(try Data(contentsOf: manifest), bytes)

            try bytes.write(to: f.policy)
            expect("newer_format", "host.save.error.newerPolicy") { try f.configure() }
            XCTAssertEqual(try Data(contentsOf: f.policy), bytes)

            try bytes.write(to: f.service.staged)
            XCTAssertEqual(try pending(f.service)?["newerSchemaVersion"] as? String, version)
            expect("newer_format", "host.save.error.stagedNewer") { _ = try f.service.manage(.cancelStaged) }
            XCTAssertEqual(try Data(contentsOf: f.service.staged), bytes)
        }
    }

    func testNewerBackupIsRefusedUnchanged() throws {
        for version in ["2", "18446744073709551617"] {
            let f = try Fixture(home, "newer-backup-" + version)
            let old = try f.service.backup()
            let backup = try f.service.backup()
            let manifest = backup.directory.appendingPathComponent("manifest.json")
            let text = try String(contentsOf: manifest, encoding: .utf8)
            let future = Data((text.replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : \(version)")
                + "\r\n").utf8)
            XCTAssertNotEqual(future, Data(text.utf8))
            try future.write(to: manifest)

            let rows = try f.rows()
            XCTAssertNotNil(rows[backup.id]?["newerSchemaVersion"])
            if version == "2" { XCTAssertEqual(rows[backup.id]?["newerSchemaVersion"] as? String, "2") }
            XCTAssertEqual(rows[backup.id]?["valid"] as? Bool, false)
            XCTAssertEqual(rows[old.id]?["valid"] as? Bool, true)
            XCTAssertNil(rows[old.id]?["newerSchemaVersion"])

            let requests: [TrainerSaveRequest] = [
                .restore(id: backup.id, preserveCurrent: true), .rename(id: backup.id, name: "Renamed"),
                .protect(id: backup.id, protected: false), .delete(id: backup.id),
            ]
            for request in requests {
                expect("newer_format", "host.save.error.newerSnapshot") { _ = try f.service.manage(request) }
            }
            XCTAssertEqual(try Data(contentsOf: manifest), future)
            XCTAssertEqual(try SaveSnapshot.members(in: backup.directory.appendingPathComponent("files")).count, 2)
            XCTAssertEqual(try f.service.live(f.key).data(), f.value(1))
            XCTAssertEqual(try f.service.manage(.restore(id: old.id, preserveCurrent: true))
                            .operation?["restored"] as? Bool, true)
        }
    }

    func testNewerRetentionPolicyIsRefusedUnchanged() throws {
        let f = try Fixture(home, "newer-policy")
        _ = try f.service.backup()
        let future = Data("{\"schemaVersion\":2,\"maxCount\":1,\"maxBytes\":1,\"opaque\":[1.0]}\r\n".utf8)
        try future.write(to: f.policy)
        for gold in 11...12 { _ = try f.replace(gold) }
        let retention = try XCTUnwrap(f.service.manage(.list).observation).retention
        XCTAssertEqual(retention["warning"] as? String, "policy_newer")
        XCTAssertEqual(retention["policyValid"] as? Bool, false)
        XCTAssertEqual(retention["overBudget"] as? Bool, false)
        expect("newer_format", "host.save.error.newerPolicy") { try f.configure() }
        let owner = try f.service.ownRestore()
        defer { _ = flock(owner.fd, LOCK_UN) }
        expect("newer_format", "host.save.error.newerPolicy") { try f.configure() }
        XCTAssertEqual(try Data(contentsOf: f.policy), future)
        XCTAssertEqual(try f.rows().count, 3)
    }

    private final class ResolutionHook: SaveProvider {
        var action: (() throws -> Void)?
        func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
            let once = action
            action = nil
            try once?()
            return declared.map(\.key)
        }
    }

    // Resolving a legacy rollback calls the provider after reading the
    // policy but before retiring the first eligible snapshot.
    private func prepareLegacyRollback(_ f: Fixture) throws {
        let files = f.service.transactions.appendingPathComponent(".rollback-policy/files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.home.appendingPathComponent("fixture"), to: files.appendingPathComponent("main"))
    }

    func testPolicyCannotChangeBehindAnEvictionDecision() throws {
        let replacements = [
            "relaxed": Data("{\"schemaVersion\":1,\"maxCount\":2,\"maxBytes\":1048576}".utf8),
            "policy_newer": Data("{\"schemaVersion\":2}".utf8),
            "policy_invalid": Data("?".utf8)
        ]
        for scenario in ["plain", "queued", "relaxed", "policy_newer", "policy_invalid"] {
            let hook = ResolutionHook()
            let f = try Fixture(home, "policy-\(scenario)", hot: true, provider: hook)
            let peer = try stopped(f)
            let limit = scenario == "queued" ? 2 : 1
            var pending: Data?
            if scenario == "queued" {
                let pin = try XCTUnwrap(f.replace(2)["previousSnapshotId"] as? String)
                _ = try f.service.restore(pin, preserve: true)
                pending = try Data(contentsOf: f.service.staged)
            }
            try f.configure(limit)
            let originalPolicy = try Data(contentsOf: f.policy)
            let old = try XCTUnwrap(f.replace(3)["previousSnapshotId"] as? String)
            let latest = try f.service.createSnapshot(hot: false, origin: "automaticPreEdit") { try f.service.resolve() }

            try prepareLegacyRollback(f)
            let external = replacements[scenario]
            hook.action = {
                if let external {
                    try external.write(to: f.policy, options: .atomic)
                } else {
                    self.expect("save_busy", "host.save.error.busy") {
                        _ = try peer.manage(.retention(maxCount: limit + 1, maxBytes: 1_048_576))
                    }
                }
            }
            let result = f.service.afterSuccessfulEdit(latest.id)
            XCTAssertNil(hook.action)
            XCTAssertEqual(result["deletedIds"] as? [String], external == nil ? [old] : [])
            XCTAssertEqual(result["warning"] as? String, scenario.hasPrefix("policy_") ? scenario : "")
            XCTAssertEqual(try Data(contentsOf: f.policy), external ?? originalPolicy)
            try f.assertNoStagedPolicy()
            if external == nil {
                _ = try peer.manage(.retention(maxCount: limit + 1, maxBytes: 1_048_576))
                XCTAssertEqual(try f.rows().count, limit)
            }
            XCTAssertEqual(try? Data(contentsOf: f.service.staged), pending)
        }
    }

    func testRetentionCountsProtectionAfterRecoveryResolution() throws {
        for protectFirst in [true, false] {
            let hook = ResolutionHook()
            let f = try Fixture(home, "late-pin-\(protectFirst)", provider: hook)
            try f.configure(2)
            let first = try XCTUnwrap(f.replace(3)["previousSnapshotId"] as? String)
            let second = try XCTUnwrap(f.replace(4)["previousSnapshotId"] as? String)
            let latest = try f.service.createSnapshot(hot: false, origin: "automaticPreEdit") { try f.service.resolve() }
            try prepareLegacyRollback(f)
            let pin = protectFirst ? first : second
            hook.action = {
                // An older Worker can still publish protection independently.
                let selected = try f.service.snapshot(pin)
                var manifest = selected.manifest
                manifest["protected"] = true
                try writeSaveJSON(manifest, at: selected.directory.appendingPathComponent("manifest.json"))
            }
            let result = f.service.afterSuccessfulEdit(latest.id)
            XCTAssertNil(hook.action)
            XCTAssertEqual(result["deletedIds"] as? [String], [])
            let rows = try f.rows()
            XCTAssertEqual(Set(rows.keys), [first, second, latest.id])
            XCTAssertEqual(rows[pin]?["protected"] as? Bool, true)
        }
    }

    func testNewerQueuedRestoreIsRefusedUnchanged() throws {
        for name in ["staged-restore.json", ".staged-restore-applying-later.json"] {
            let f = try Fixture(home, "newer-queue-" + name, hot: true)
            let backup = try f.service.backup()
            try f.configure()
            let queued = try f.replace(11)["previousSnapshotId"] as! String
            let marker = f.service.saveRoot.appendingPathComponent(name)
            // The backup is named by a field that this version does not know.
            let future = Data("{\"schemaVersion\":2,\"backup\":\"\(queued)\",\"snapshotId\":\"\(backup.id)\"}\r\n".utf8)
            try future.write(to: marker)

            let service = try stopped(f)
            XCTAssertEqual(try pending(service)?["newerSchemaVersion"] as? String, "2")
            XCTAssertEqual(try service.applyStaged(expected: nil)["applied"] as? Bool, false)
            expect("newer_format", "host.save.error.stagedNewer") { _ = try service.manage(.delete(id: queued)) }
            expect("newer_format", "host.save.error.stagedNewer") { _ = try service.manage(.cancelStaged) }
            if name == "staged-restore.json" {
                for worker in [service, f.service] {
                    expect("newer_format", "host.save.error.stagedNewer") {
                        _ = try worker.manage(.restore(id: backup.id, preserveCurrent: true))
                    }
                }
            }
            // Which backups that restore needs is unknown, so none is cleaned up.
            for gold in 12...13 {
                XCTAssertEqual((try f.replace(gold)["retention"] as? SaveObject)?["warning"] as? String, "recovery_pending")
            }
            XCTAssertNotNil(try f.rows()[queued])
            XCTAssertEqual(try Data(contentsOf: marker), future)
            XCTAssertEqual(try service.live(f.key).data(), f.value(13))
            XCTAssertEqual(try leftovers(service).count, 0)
        }
    }

    func testNewerClaimRefusesImmediateRestore() throws {
        let f = try Fixture(home, "newer-claim-immediate", hot: true)
        let backup = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        let claim = f.service.saveRoot.appendingPathComponent(".staged-restore-applying-later.json")
        let future = Data("{\"schemaVersion\":2,\"backup\":\"\(backup.id)\"}\r\n".utf8)
        try future.write(to: claim)
        let service = try stopped(f)

        expect("newer_format", "host.save.error.stagedNewer") {
            _ = try service.manage(.restore(id: backup.id, preserveCurrent: true))
        }
        XCTAssertEqual(try service.live(f.key).data(), f.value(7))
        XCTAssertEqual(try Data(contentsOf: claim), future)
        XCTAssertEqual(try f.rows().count, 1)
    }

    func testInterruptedClaimBlocksRestoreBeforeReplacingTheQueue() throws {
        let f = try Fixture(home, "interrupted-claim", hot: true)
        let backup = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        _ = try f.service.restore(backup.id, preserve: true)
        let service = try stopped(f)
        let queued = try Data(contentsOf: service.staged)
        let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-interrupted.json")
        for interrupted in [queued, Data("{".utf8)] {
            // The worker died after claiming the restore, before publishing a rollback folder.
            try interrupted.write(to: claim)
            XCTAssertTrue(try service.recoveryFolders().isEmpty)
            XCTAssertEqual(try pending(service)?["indeterminate"] as? Bool, true)
            for worker in [service, f.service] {
                expect("staged_indeterminate", "host.save.error.stagedIndeterminate") {
                    _ = try worker.manage(.restore(id: backup.id, preserveCurrent: true))
                }
            }
            XCTAssertEqual(try? Data(contentsOf: service.staged), queued)
            XCTAssertEqual(try Data(contentsOf: claim), interrupted)
            XCTAssertEqual(try service.live(f.key).data(), f.value(7))
            XCTAssertEqual(try f.rows().count, 1)
        }
        _ = try service.manage(.cancelStaged)
        XCTAssertNil(try pending(service))
        _ = try service.restore(backup.id, preserve: true)
        XCTAssertEqual(try service.live(f.key).data(), f.value(1))
    }

    func testCancellationChecksAllVersionsBeforeRemovingAnyMarker() throws {
        let f = try Fixture(home, "cancel-preflight", hot: true)
        let backup = try f.service.backup()
        _ = try f.service.restore(backup.id, preserve: true)
        let service = try stopped(f)
        let queued = try Data(contentsOf: service.staged)
        let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-interrupted.json")
        let future = Data("{\"schemaVersion\":2,\"backup\":\"\(backup.id)\"}".utf8)
        for (marker, intent) in [(queued, future), (future, queued)] {
            try marker.write(to: service.staged)
            try intent.write(to: claim)
            expect("newer_format", "host.save.error.stagedNewer") { _ = try service.manage(.cancelStaged) }
            XCTAssertEqual(try Data(contentsOf: service.staged), marker)
            XCTAssertEqual(try Data(contentsOf: claim), intent)
        }
    }

    func testCancellationBindsQueuedRestoreAndAllInterruptedClaims() throws {
        let f = try Fixture(home, "queue-review", hot: true)
        let first = try f.service.backup(), second = try f.service.backup()
        let service = try stopped(f)
        _ = try f.service.restore(first.id, preserve: true)
        let initial = try observeQueue(service)
        _ = try f.service.restore(second.id, preserve: true)
        let queued = try Data(contentsOf: service.staged)
        func stale(_ observation: String?) {
            expect("staged_changed", "host.save.error.stagedChanged") {
                _ = try service.manage(.cancelStaged(observationID: observation))
            }
            XCTAssertEqual(try? Data(contentsOf: service.staged), queued)
        }
        stale(initial)
        stale(nil) // An older Host listed this queue before its bare request.

        let beforeClaim = try observeQueue(service)
        let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-one.json")
        let other = service.saveRoot.appendingPathComponent(".staged-restore-applying-two.json")
        try queued.write(to: claim)
        stale(beforeClaim)
        let beforeSecond = try observeQueue(service)
        try Data("{".utf8).write(to: other)
        stale(beforeSecond)
        let beforeEdit = try observeQueue(service)
        try Data("?".utf8).write(to: other)
        stale(beforeEdit)
        let beforeRemoval = try observeQueue(service)
        try FileManager.default.removeItem(at: claim)
        stale(beforeRemoval)
        let beforeReplacement = try observeQueue(service)
        try Data("?".utf8).write(to: other, options: .atomic)
        stale(beforeReplacement)
        XCTAssertEqual(try Data(contentsOf: other), Data("?".utf8))

        let current = try observeQueue(service)
        stale(beforeReplacement)
        let reply = try service.manage(.cancelStaged(observationID: current))
        let operation = try XCTUnwrap(reply.operation)
        XCTAssertEqual(operation["cancelled"] as? Bool, true)
        XCTAssertEqual(operation["observationId"] as? String, current)
        XCTAssertNil(try saveStat(other))
        XCTAssertNil(try saveStat(service.staged))
    }

    func testManualRetryAndCancelRejectAnIdenticalRestagedRestore() throws {
        let f = try Fixture(home, "same-queue-review", hot: true)
        let backup = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        _ = try f.service.restore(backup.id, preserve: true)
        let service = try stopped(f)
        let previous = try observeQueue(service)
        let bytes = try Data(contentsOf: service.staged)
        // Staging the same backup twice in one second can produce identical bytes.
        try bytes.write(to: service.staged, options: .atomic)
        for action: TrainerSaveRequest in [
            .applyStaged(id: backup.id, observationID: previous), .applyStaged(id: backup.id),
            .cancelStaged(observationID: previous), .cancelStaged
        ] {
            expect("staged_changed", "host.save.error.stagedChanged") { _ = try service.manage(action) }
            XCTAssertEqual(try service.live(f.key).data(), f.value(7))
            XCTAssertEqual(try Data(contentsOf: service.staged), bytes)
        }
        let current = try observeQueue(service)
        let restarted = try stopped(f)
        expect("staged_changed", "host.save.error.stagedChanged") {
            _ = try restarted.manage(.cancelStaged(observationID: current))
        }
        let reply = try service.manage(.applyStaged(id: backup.id, observationID: current))
        let operation = try XCTUnwrap(reply.operation)
        XCTAssertEqual(operation["applied"] as? Bool, true)
        XCTAssertEqual(operation["observationId"] as? String, current)
        XCTAssertEqual(try service.live(f.key).data(), f.value(1))
        XCTAssertNil(try saveStat(service.staged))
    }

    func testQueueReviewSurvivesIncidentalObservationButNotAnUnreadableClaim() throws {
        try XCTSkipIf(geteuid() == 0, "root ignores file permissions")
        let f = try Fixture(home, "unchanged-queue-review", hot: true)
        let backup = try f.service.backup()
        _ = try f.service.restore(backup.id, preserve: true)
        let service = try stopped(f)
        let initial = try observeQueue(service)
        XCTAssertEqual(try observeQueue(service), initial)
        let incidental = try service.manage(.openFolder(id: backup.id))
        XCTAssertEqual(incidental.observation?.pendingRestore?["observationId"] as? String, initial)
        let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-incomplete.json")
        try Data(contentsOf: service.staged).write(to: claim)
        XCTAssertEqual(chmod(claim.path, 0), 0)
        let incomplete = try XCTUnwrap(pending(service))
        XCTAssertEqual(incomplete["unreadable"] as? Bool, true)
        XCTAssertNil(incomplete["observationId"])
        expect("staged_unreadable", "host.save.error.stagedUnreadable") {
            _ = try service.manage(.cancelStaged(observationID: initial))
        }
        try FileManager.default.removeItem(at: claim)
        expect("staged_changed", "host.save.error.stagedChanged") { _ = try service.manage(.cancelStaged) }
        let fresh = try observeQueue(service)
        XCTAssertNotEqual(initial, fresh)
        _ = try service.manage(.openFolder(id: nil))
        _ = try service.manage(.cancelStaged(observationID: fresh))
        XCTAssertNil(try saveStat(service.staged))
    }

    func testFirstLegacyCancellationCannotBeReplayedAfterTheQueueEmpties() throws {
        let f = try Fixture(home, "legacy-cancel-review", hot: true)
        let first = try f.service.backup(), second = try f.service.backup()
        _ = try f.service.restore(first.id, preserve: true)
        let service = try stopped(f)
        let cleared = try service.manage(.cancelStaged)
        XCTAssertNil(try XCTUnwrap(cleared.observation).pendingRestore)
        XCTAssertEqual(cleared.operation?["cancelled"] as? Bool, true)
        _ = try f.service.restore(second.id, preserve: true)
        expect("staged_changed", "host.save.error.stagedChanged") { _ = try service.manage(.cancelStaged) }
        XCTAssertEqual(try pending(service)?["snapshotId"] as? String, second.id)
        _ = try service.manage(.cancelStaged)
        XCTAssertNil(try saveStat(service.staged))
    }

    #if canImport(Darwin)
    func testInterruptedCancellationCannotReplaySupersededQueue() throws {
        for freezeQueue in [true, false] {
            let f = try Fixture(home, "interrupted-clear-\(freezeQueue)", hot: true)
            let backup = try f.service.backup()
            _ = try f.service.restore(backup.id, preserve: true)
            let service = try stopped(f)
            let queued = try Data(contentsOf: service.staged)
            let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-interrupted.json")
            try queued.write(to: claim)
            try f.value(7).write(to: service.live(f.key).url)
            let frozen = freezeQueue ? service.staged : claim
            let flags = try XCTUnwrap(saveStat(frozen)).st_flags
            do {
                XCTAssertEqual(chflags(frozen.path, flags | UInt32(UF_IMMUTABLE)), 0)
                defer { XCTAssertEqual(chflags(frozen.path, flags), 0) }
                XCTAssertThrowsError(try service.manage(.cancelStaged))
            }
            let restarted = try stopped(f)
            XCTAssertEqual(try? Data(contentsOf: claim), queued)
            XCTAssertEqual(try? Data(contentsOf: restarted.staged), freezeQueue ? queued : nil)
            XCTAssertEqual(try restarted.applyStaged(expected: nil)["indeterminate"] as? Bool, true)
            XCTAssertEqual(try restarted.live(f.key).data(), f.value(7))
            _ = try restarted.manage(.cancelStaged)
            XCTAssertNil(try pending(restarted))
        }
    }
    #endif

    func testAnotherWorkerCannotClearALiveClaimOrStartASecondRestore() throws {
        let f = try Fixture(home, "active-claim", hot: true)
        let backup = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        _ = try f.service.restore(backup.id, preserve: true)
        let peer = try stopped(f)
        var checked = false
        let owner = try stopped(f) {
            if !checked, try self.pending(peer)?["indeterminate"] as? Bool == true {
                checked = true
                XCTAssertTrue(try peer.recoveryFolders().isEmpty)
                self.expect("save_busy", "host.save.error.busy") { _ = try peer.manage(.cancelStaged) }
                self.expect("save_busy", "host.save.error.busy") { _ = try peer.restore(backup.id, preserve: true) }
                XCTAssertEqual(try peer.live(f.key).data(), f.value(7))
            }
            return false
        }
        XCTAssertEqual(try owner.applyStaged(expected: nil)["applied"] as? Bool, true)
        XCTAssertTrue(checked)
        XCTAssertNil(try pending(peer))
        XCTAssertEqual(try peer.live(f.key).data(), f.value(1))
        XCTAssertEqual(try f.rows().count, 2)
    }

    func testImmediateRestoreOwnsTheEmptyQueueUntilItSettles() throws {
        let f = try Fixture(home, "active-immediate", hot: true)
        let first = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        let second = try f.service.backup()
        let peer = try stopped(f)
        var checks = 0
        let owner = try stopped(f) {
            checks += 1
            if checks == 2 {
                self.expect("save_busy", "host.save.error.busy") { _ = try f.service.restore(second.id, preserve: true) }
                self.expect("save_busy", "host.save.error.busy") { _ = try peer.manage(.delete(id: first.id)) }
                XCTAssertNil(try self.pending(peer))
            }
            return false
        }
        _ = try owner.restore(first.id, preserve: true)
        XCTAssertEqual(try peer.live(f.key).data(), f.value(1))
        _ = try f.service.restore(second.id, preserve: true)
        XCTAssertEqual(try pending(peer)?["snapshotId"] as? String, second.id)
        XCTAssertEqual(try peer.applyStaged(expected: nil)["applied"] as? Bool, true)
        XCTAssertEqual(try peer.live(f.key).data(), f.value(7))
    }

    func testRetentionCannotConsumeTheQueueDuringAnImmediateRestore() throws {
        let f = try Fixture(home, "retention-immediate", hot: true)
        try f.configure()
        let first = try XCTUnwrap(f.replace(5)["previousSnapshotId"] as? String)
        let second = try f.service.backup()
        _ = try f.service.restore(first, preserve: true)
        let original = try Data(contentsOf: f.service.staged)
        var calls = 0
        let owner = try stopped(f) {
            calls += 1
            if calls == 2 {
                _ = try f.replace(7)
                XCTAssertNotNil(try f.rows()[first])
                return true
            }
            return false
        }
        expect("save_target_running", "host.save.error.targetRunning") {
            _ = try owner.restore(second.id, preserve: true)
        }
        XCTAssertEqual(try pending(owner)?["snapshotId"] as? String, first)
        XCTAssertEqual(try? Data(contentsOf: owner.staged), original)
        XCTAssertEqual(try owner.live(f.key).data(), f.value(7))
    }

    func testABackupThatNeedsTheClosedGameSaysSo() throws {
        let f = try Fixture(home, "closed-backup")
        let spec = SaveManagement(roots: f.service.spec.roots, hotBackup: false, restorePolicy: "stoppedOnly", stagedRestore: false)
        var running = true
        let owner = try CoreSaveService(gameID: f.service.gameID, spec: spec, dataDirectory: f.service.dataDirectory,
                                        home: f.home, running: { running })
        expect("save_target_running", "host.save.error.targetRunning") { _ = try owner.backup() }
        running = false
        XCTAssertFalse(try owner.backup().id.isEmpty)
    }

    func testBusyHotRestoreDoesNotOverwriteAnotherWorkersAcceptedQueue() throws {
        final class Busy: SaveProvider {
            var check: (() throws -> Void)?
            func restoreBusy(files: [SaveFile]) throws -> Bool {
                try check?()
                return true
            }
        }
        let f = try Fixture(home, "hot-fallback", hot: true)
        let prior = try f.service.backup()
        try f.value(5).write(to: f.service.live(f.key).url)
        let replacement = try f.service.backup()
        _ = try f.service.restore(prior.id, preserve: true)
        let spec = SaveManagement(roots: f.service.spec.roots, hotBackup: true, restorePolicy: "hotPreferred", stagedRestore: true)
        let busy = Busy()
        let owner = try CoreSaveService(gameID: f.service.gameID, spec: spec, dataDirectory: f.service.dataDirectory,
                                        home: f.home, provider: busy, running: { true })
        var checked = false
        busy.check = {
            checked = true
            self.expect("save_busy", "host.save.error.busy") { _ = try f.service.restore(prior.id, preserve: true) }
        }
        XCTAssertEqual(try owner.restore(replacement.id, preserve: true)["staged"] as? Bool, true)
        XCTAssertTrue(checked)
        XCTAssertEqual(try pending(owner)?["snapshotId"] as? String, replacement.id)
        XCTAssertEqual(try pending(owner)?["indeterminate"] as? Bool, false)
    }

    func testDirectHotRetryUsesTheQueueJustStagedAfterAnEmptyList() throws {
        final class Gate: SaveProvider {
            var busy = true
            func restoreBusy(files: [SaveFile]) throws -> Bool { busy }
        }
        let f = try Fixture(home, "direct-hot-retry", hot: true)
        let backup = try f.service.backup()
        try f.value(7).write(to: f.service.live(f.key).url)
        let spec = SaveManagement(roots: f.service.spec.roots, hotBackup: true, restorePolicy: "hotPreferred", stagedRestore: true)
        let gate = Gate()
        let owner = try CoreSaveService(gameID: f.service.gameID, spec: spec, dataDirectory: f.service.dataDirectory,
                                        home: f.home, provider: gate, running: { true })
        XCTAssertNil(try pending(owner))
        XCTAssertEqual(try owner.restore(backup.id, preserve: true)["staged"] as? Bool, true)
        expect("save_busy", "host.save.error.busy") { _ = try owner.applyStaged(expected: backup.id) }
        XCTAssertEqual(try owner.live(f.key).data(), f.value(7))
        gate.busy = false
        let applied = try owner.applyStaged(expected: backup.id)
        XCTAssertEqual(applied["applied"] as? Bool, true)
        XCTAssertEqual(try owner.live(f.key).data(), f.value(1))
        XCTAssertNil(try pending(owner))

        // The startup path runs without a user review or a prior list.
        try f.value(8).write(to: f.service.live(f.key).url)
        _ = try f.service.restore(backup.id, preserve: true)
        let startup = try stopped(f)
        XCTAssertEqual(try startup.applyStaged(expected: nil)["applied"] as? Bool, true)
        XCTAssertEqual(try startup.live(f.key).data(), f.value(1))
    }

    func testImmediateCommitKeepsAReplacedMarkerEvenWithIdenticalBytes() throws {
        let f = try Fixture(home, "replaced-queue", hot: true)
        let first = try f.service.backup()
        try f.value(5).write(to: f.service.live(f.key).url)
        let second = try f.service.backup()
        _ = try f.service.restore(first.id, preserve: true)
        let original = try Data(contentsOf: f.service.staged)
        var calls = 0
        let owner = try stopped(f) {
            calls += 1
            // An older Worker may not know about restore ownership.
            if calls == 2 { try BackendFiles.write(original, to: f.service.staged) }
            return false
        }
        XCTAssertEqual(try owner.restore(second.id, preserve: true)["restored"] as? Bool, true)
        XCTAssertEqual(try? Data(contentsOf: owner.staged), original)
        XCTAssertEqual(try pending(owner)?["indeterminate"] as? Bool, false)
    }

    func testImmediateRollbackFailureFencesThePreviousQueue() throws {
        let f = try Fixture(home, "rollback-immediate", hot: true)
        let first = try f.service.backup()
        let target = try f.service.live(f.key).url
        try f.value(5).write(to: target)
        let second = try f.service.backup()
        try f.value(8).write(to: target)
        _ = try f.service.restore(first.id, preserve: true)
        let original = try Data(contentsOf: f.service.staged)
        var changed = false
        let owner = try stopped(f) {
            // A new game save wins after the first file exchange. The
            // uncheckpointed original cannot be silently discarded on undo.
            if !changed, try Data(contentsOf: target) == f.value(5) {
                changed = true
                try f.value(99).write(to: target, options: .atomic)
                return true
            }
            return false
        }
        expect("rollback_failed", "host.save.error.rollbackFailed") {
            _ = try owner.restore(second.id, preserve: false)
        }
        let next = try stopped(f)
        XCTAssertTrue(changed)
        XCTAssertFalse(try next.recoveryFolders().isEmpty)
        XCTAssertEqual(try? Data(contentsOf: next.staged), original)
        let state = try next.stagedState()
        XCTAssertEqual(state.pending?["indeterminate"] as? Bool, true)
        XCTAssertEqual(state.pending?["snapshotId"] as? String, second.id)
        XCTAssertEqual(state.ids, [first.id, second.id])
        for id in [first.id, second.id] {
            XCTAssertThrowsError(try next.manage(.delete(id: id)))
        }
        XCTAssertEqual(try next.applyStaged(expected: nil)["indeterminate"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: target), f.value(99))
    }

    func testFailedImmediateRestoreKeepsTheQueuedOne() throws {
        let f = try Fixture(home, "failed-immediate", hot: true)
        let first = try f.service.backup()
        try f.value(5).write(to: f.service.live(f.key).url)
        let second = try f.service.backup()
        _ = try f.service.manage(.restore(id: first.id, preserveCurrent: true))
        let service = try stopped(f)
        let queued = try Data(contentsOf: service.staged)

        // The game starts while the restore is being prepared, so it fails.
        var calls = 0, meanwhile: Data?
        let interrupted = try stopped(f) {
            calls += 1
            if calls == 2, let meanwhile { try BackendFiles.write(meanwhile, to: service.staged) }
            return calls > 1
        }
        let fail = {
            self.expect("save_target_running", "host.save.error.targetRunning") {
                _ = try interrupted.manage(.restore(id: second.id, preserveCurrent: true))
            }
        }
        fail()
        XCTAssertEqual(try? Data(contentsOf: service.staged), queued)
        XCTAssertEqual(try pending(service)?["snapshotId"] as? String, first.id)
        XCTAssertEqual(try service.live(f.key).data(), f.value(5))

        // A restore that another worker queued in the meantime is the later choice.
        let later = Data(String(decoding: queued, as: UTF8.self).replacingOccurrences(of: first.id, with: second.id).utf8)
        XCTAssertNotEqual(later, queued)
        (calls, meanwhile) = (0, later)
        fail()
        XCTAssertEqual(try Data(contentsOf: service.staged), later)

        // A restore that happens does replace the queued one.
        _ = try service.manage(.restore(id: second.id, preserveCurrent: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.staged.path))
    }

    func testQueuedRestoreAlwaysKeepsTheCurrentSave() throws {
        for legacy in [true, false] {
            let f = try Fixture(home, "keep-current-\(legacy)", hot: true)
            let backup = try f.service.backup()
            let marker = f.service.staged
            if legacy {
                // Exactly what a version before the marker had a schema wrote.
                try Data("""
                {"preserveCurrent": false, "snapshotId": "\(backup.id)", "stagedAt": "2026-01-01T00:00:00"}
                """.utf8).write(to: marker)
            } else {
                _ = try f.service.manage(.restore(id: backup.id, preserveCurrent: false))
                let written = try BackendFiles.json(Data(contentsOf: marker))
                XCTAssertEqual(BackendFiles.integer(written["schemaVersion"]), 1)
                XCTAssertEqual(written["preserveCurrent"] as? Bool, true)
            }
            XCTAssertEqual(try pending(f.service)?["preserveCurrent"] as? Bool, true)
            try f.value(7).write(to: f.service.live(f.key).url)

            var claims = [Int?]()
            let service = try stopped(f) {
                let files = try FileManager.default.contentsOfDirectory(at: f.service.saveRoot, includingPropertiesForKeys: nil)
                for url in files where url.lastPathComponent.hasPrefix(".staged-restore-applying-") {
                    let claim = try BackendFiles.json(Data(contentsOf: url))
                    if claim["previousSnapshotId"] != nil { claims.append(BackendFiles.integer(claim["schemaVersion"])) }
                }
                return false
            }
            let applied = try service.applyStaged(expected: nil)
            XCTAssertEqual(applied["applied"] as? Bool, true)
            let previous = try XCTUnwrap((applied["restore"] as? SaveObject)?["previousSnapshotId"] as? String)
            XCTAssertEqual(try service.read(f.key, snapshotID: previous), f.value(7))
            XCTAssertEqual(try service.live(f.key).data(), f.value(1))
            XCTAssertFalse(claims.isEmpty)
            XCTAssertTrue(claims.allSatisfy { $0 == 1 })
        }
        // An immediate restore still follows the player's choice.
        let f = try Fixture(home, "immediate")
        let backup = try f.service.backup()
        let result = try f.service.manage(.restore(id: backup.id, preserveCurrent: false)).operation
        XCTAssertTrue(result?["previousSnapshotId"] is NSNull)
        XCTAssertEqual(try f.rows().count, 1)
    }

    func testDamagedBackupDeletionRequiresTheExactListedFolder() throws {
        let service = try Fixture(home, "damaged-name").service
        let folder = service.snapshots.appendingPathComponent("snap-caf\u{e9}")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appendingPathComponent("recovery")
        try Data("keep".utf8).write(to: marker)
        let listed = try XCTUnwrap(service.inventory().first?.lastPathComponent)
        let composed = listed.precomposedStringWithCanonicalMapping
        let other = composed.utf8.elementsEqual(listed.utf8)
            ? listed.decomposedStringWithCanonicalMapping : composed
        XCTAssertEqual(listed, other)
        XCTAssertFalse(listed.utf8.elementsEqual(other.utf8))
        expect("save_not_found", "host.save.error.notFound") {
            _ = try service.manage(.openFolder(id: other))
        }
        expect("save_not_found", "host.save.error.notFound") {
            _ = try service.manage(.delete(id: other))
        }
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep".utf8))
        _ = try service.manage(.delete(id: listed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSnapshotMetadataAndRetentionOwnTheSameDecision() throws {
        let f = try Fixture(home, "metadata-owner")
        try f.configure()
        let peer = try stopped(f)
        let pin = try XCTUnwrap(f.replace(2)["previousSnapshotId"] as? String)
        let next = try f.service.createSnapshot(hot: false, origin: "automaticPreEdit") { try f.service.resolve() }
        _ = try f.service.updateSnapshot(pin) { metadata in
            // A second Worker arrives after validation but before publication.
            let competing: [TrainerSaveRequest] = [
                .rename(id: pin, name: "other"), .protect(id: pin, protected: true), .delete(id: pin)
            ]
            for action in competing {
                expect("save_busy", "host.save.error.busy") { _ = try peer.manage(action) }
            }
            let result = peer.afterSuccessfulEdit(next.id)
            XCTAssertEqual(result["deletedIds"] as? [String], [])
            XCTAssertEqual(result["warning"] as? String, "recovery_pending")
            metadata["protected"] = true
        }
        XCTAssertEqual(try peer.snapshot(pin).manifest["protected"] as? Bool, true)
        XCTAssertEqual(try peer.snapshot(next.id).manifest["retentionEligible"] as? Bool, false)
        XCTAssertEqual(peer.afterSuccessfulEdit(next.id)["deletedIds"] as? [String], [])
        XCTAssertEqual(try peer.read(f.key, snapshotID: pin), f.value(1))
        _ = try peer.manage(.protect(id: pin, protected: false))
        _ = try f.replace(3)
        XCTAssertNil(try f.rows()[pin])
    }

    func testRetirementRechecksTheProtectedPinBeforeDeletion() throws {
        let f = try Fixture(home, "late-protection")
        let pin = try XCTUnwrap(f.replace(2)["previousSnapshotId"] as? String)
        let reviewed = try f.service.openSnapshot(pin)
        XCTAssertEqual(reviewed.item.manifest["protected"] as? Bool, false)
        _ = try stopped(f).manage(.protect(id: pin, protected: true))
        expect("save_busy", "host.save.error.busy") {
            _ = try f.service.deleteSnapshot(pin, reviewed: reviewed)
        }
        XCTAssertEqual(try f.service.snapshot(pin).manifest["protected"] as? Bool, true)
        XCTAssertEqual(try f.service.read(f.key, snapshotID: pin), f.value(1))
    }

    func testMetadataPublicationRejectsReplacedOrRemovedBackup() throws {
        let f = try Fixture(home, "replaced-metadata")
        let future = Data("{\"schemaVersion\":2,\"opaque\":\"keep\"}".utf8)
        for change in ["newer", "same-bytes", "in-place", "directory", "removed"] {
            let item = try f.service.backup()
            let manifest = item.directory.appendingPathComponent("manifest.json")
            let original = try Data(contentsOf: manifest)
            XCTAssertThrowsError(try f.service.updateSnapshot(item.id) { metadata in
                switch change {
                case "newer": try future.write(to: manifest, options: .atomic)
                case "same-bytes": try original.write(to: manifest, options: .atomic)
                case "in-place": try future.write(to: manifest)
                case "directory":
                    try FileManager.default.moveItem(at: item.directory, to: home.appendingPathComponent("original"))
                    try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: false)
                    try future.write(to: manifest)
                default: try FileManager.default.removeItem(at: item.directory)
                }
                metadata["displayName"] = "stale"
            }, change)
            if change == "removed" {
                XCTAssertFalse(FileManager.default.fileExists(atPath: item.directory.path))
            } else {
                XCTAssertEqual(try Data(contentsOf: manifest), change == "same-bytes" ? original : future, change)
            }
        }
    }

    func testGeneratedLookupRequiresExactDirectoryName() throws {
        let service = try Fixture(home, "snapshot-ownership").service
        let id = "snap-20261201-120000-abcdef01"
        let sibling = service.snapshots.appendingPathComponent(id.replacingOccurrences(of: "abcdef", with: "ABCDEF"))
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let marker = sibling.appendingPathComponent("recovery")
        try Data("keep".utf8).write(to: marker)
        func rejectAlias() {
            expect("save_not_found", "host.save.error.notFound") { _ = try service.snapshot(id) }
            expect("save_not_found", "host.save.error.notFound") { _ = try service.manage(.openFolder(id: id)) }
            expect("save_not_found", "host.save.error.notFound") { _ = try service.manage(.delete(id: id)) }
        }
        rejectAlias()
        XCTAssertEqual(try service.inventoryFolder(sibling.lastPathComponent).lastPathComponent, sibling.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep".utf8))
        let other = home.appendingPathComponent("unrelated")
        try FileManager.default.moveItem(at: sibling, to: other)
        let requested = service.snapshots.appendingPathComponent(id)
        try FileManager.default.createSymbolicLink(at: requested, withDestinationURL: other)
        rejectAlias()
        XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent("recovery")), Data("keep".utf8))
        try FileManager.default.removeItem(at: requested)
        try FileManager.default.createDirectory(at: requested, withIntermediateDirectories: false)
        XCTAssertEqual(try service.inventoryFolder(id).lastPathComponent, id)
        _ = try service.manage(.delete(id: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: requested.path))
    }

    func testPartialRestoreInventoryCannotAuthorizeSnapshotDeletion() throws {
        try XCTSkipIf(geteuid() == 0, "root ignores file permissions")
        let f = try Fixture(home, "partial-restore-inventory", hot: true)
        let queued = try f.service.backup()
        let applying = try f.service.backup()
        let previous = try f.service.backup()
        _ = try f.service.restore(queued.id, preserve: true)
        let service = try stopped(f)
        let claim = service.saveRoot.appendingPathComponent(".staged-restore-applying-interrupted.json")
        var intent = try BackendFiles.json(Data(contentsOf: service.staged))
        intent["snapshotId"] = applying.id
        intent["previousSnapshotId"] = previous.id
        try JSONSerialization.data(withJSONObject: intent).write(to: claim)
        for (unreadable, hidden) in [(service.staged, [queued.id]), (claim, [applying.id, previous.id])] {
            let mode = try XCTUnwrap(saveStat(unreadable)).st_mode & 0o777
            XCTAssertEqual(chmod(unreadable.path, 0), 0)
            defer { _ = chmod(unreadable.path, mode) }
            let state = try service.stagedState()
            XCTAssertEqual(state.pending?["indeterminate"] as? Bool, true)
            for id in hidden {
                XCTAssertFalse(state.ids.contains(id))
                expect("staged_indeterminate", "host.save.error.stagedIndeterminate") {
                    _ = try service.manage(.delete(id: id))
                }
            }
            expect("staged_unreadable", "host.save.error.stagedUnreadable") {
                _ = try service.manage(.cancelStaged)
            }
            XCTAssertEqual(try f.rows().count, 3)
        }
        _ = try service.manage(.cancelStaged)
        _ = try service.manage(.delete(id: queued.id))
        XCTAssertEqual(try f.rows().count, 2)
    }

    func testUnreadableBackupKeepsTheQueuedRestore() throws {
        try XCTSkipIf(geteuid() == 0, "root ignores file permissions")
        let f = try Fixture(home, "unreadable", hot: true)
        let backup = try f.service.backup()
        _ = try f.service.manage(.restore(id: backup.id, preserveCurrent: true))
        try f.value(7).write(to: f.service.live(f.key).url)
        let service = try stopped(f)
        let queued = try Data(contentsOf: service.staged)
        let member = backup.directory.appendingPathComponent("files/main/Slot1.json")

        for path in [member, backup.directory.appendingPathComponent("manifest.json"), service.snapshots] {
            let mode = try XCTUnwrap(saveStat(path)).st_mode & 0o777
            XCTAssertEqual(chmod(path.path, 0), 0)
            defer { _ = chmod(path.path, mode) }
            let observed = try service.stagedState()
            XCTAssertEqual(observed.pending?["snapshotId"] as? String, backup.id)
            XCTAssertEqual(observed.pending?["unavailable"] as? Bool, true)
            XCTAssertEqual(observed.ids, [backup.id])
            XCTAssertThrowsError(try service.applyStaged(expected: nil))
            XCTAssertThrowsError(try service.manage(.delete(id: backup.id)))
            XCTAssertEqual(try Data(contentsOf: service.staged), queued)
        }
        // Nor is it deleted once nothing waits for it: a newer version may have written it.
        let manifest = backup.directory.appendingPathComponent("manifest.json")
        XCTAssertEqual(chmod(manifest.path, 0), 0)
        expect("snapshot_unreadable", "host.save.error.unreadableSnapshot") { _ = try service.deleteSnapshot(backup.id) }
        XCTAssertEqual(chmod(manifest.path, 0o600), 0)
        XCTAssertEqual(chmod(member.path, 0), 0)
        XCTAssertEqual(try pending(service)?["unavailable"] as? Bool, true)
        expect("snapshot_unreadable", "host.save.error.unreadableSnapshot") { _ = try service.applyStaged(expected: nil) }
        XCTAssertEqual(chmod(member.path, 0o600), 0)

        // The marker itself cannot be read: nothing about it is known, so nothing may replace it.
        XCTAssertEqual(chmod(service.staged.path, 0), 0)
        XCTAssertEqual(try pending(service)?["unreadable"] as? Bool, true)
        XCTAssertEqual(try service.manage(.list).observation?.snapshots.count, 1)
        let requests: [TrainerSaveRequest] = [.cancelStaged, .delete(id: backup.id), .applyStaged(id: nil),
                                              .restore(id: backup.id, preserveCurrent: true)]
        for request in requests {
            expect("staged_unreadable", "host.save.error.stagedUnreadable") { _ = try service.manage(request) }
        }
        XCTAssertEqual(chmod(service.staged.path, 0o600), 0)
        XCTAssertEqual(try Data(contentsOf: service.staged), queued)
        XCTAssertEqual(try service.live(f.key).data(), f.value(7))
        XCTAssertEqual(try leftovers(service).count, 0)

        XCTAssertEqual(try service.applyStaged(expected: nil)["applied"] as? Bool, true)
        XCTAssertEqual(try service.live(f.key).data(), f.value(1))
    }

    func testDamagedBackupKeepsTheQueuedRestore() throws {
        let f = try Fixture(home, "damaged", hot: true)
        let backup = try f.service.backup()
        _ = try f.service.manage(.restore(id: backup.id, preserveCurrent: true))
        let queued = try Data(contentsOf: f.service.staged)
        try Data("damaged".utf8).write(to: backup.directory.appendingPathComponent("files/main/Slot1.json"))
        let service = try stopped(f)
        XCTAssertEqual(try pending(service)?["unavailable"] as? Bool, true)
        expect("snapshot_invalid", "host.save.error.invalidSnapshot") { _ = try service.applyStaged(expected: nil) }
        XCTAssertEqual(try Data(contentsOf: service.staged), queued)
        XCTAssertEqual(try service.manage(.cancelStaged).operation?["cancelled"] as? Bool, true)
    }

    func testUnusableQueuedRestoreIsSetAsideAndReported() throws {
        let missing = "{\"snapshotId\":\"snap-20260101-000000-00000000\",\"preserveCurrent\":true,\"stagedAt\":\"now\"}"
        for (index, text) in [missing, "{damaged", "{\"schemaVersion\":\"1\"}", "{\"schemaVersion\":1}"].enumerated() {
            let f = try Fixture(home, "unusable-\(index)")
            _ = try f.service.backup()
            try Data(text.utf8).write(to: f.service.staged)
            // The reply that sets it aside must already say so.
            let state = try XCTUnwrap(f.service.manage(.list).observation)
            XCTAssertNil(state.pendingRestore)
            let row = try XCTUnwrap(state.leftovers.first)
            XCTAssertEqual(row["kind"] as? String, "setAsideRestore")
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: row["path"] as! String)), Data(text.utf8))
            // It stays reported for the next worker, until the player deletes it.
            let next = try stopped(f)
            XCTAssertEqual(try leftovers(next).count, 1)
            let removed = try next.manage(.deleteLeftover(name: row["name"] as! String))
            XCTAssertEqual(removed.observation?.leftovers.count, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: row["path"] as! String))
        }
    }

    func testRestoreQueuedWhileADamagedOneIsReadIsKept() throws {
        let f = try Fixture(home, "queued-meanwhile", hot: true)
        let backup = try f.service.backup()
        _ = try f.service.manage(.restore(id: backup.id, preserveCurrent: true))
        let queued = try Data(contentsOf: f.service.staged)
        // Reading this much takes long enough for another worker to replace it.
        try (Data("{\"snapshotId\":\"".utf8) + Data(repeating: 0x61, count: 48 << 20)).write(to: f.service.staged)
        let service = try stopped(f), read = expectation(description: "read")
        DispatchQueue.global().async {
            _ = try? service.manage(.list)
            read.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.01)
        try BackendFiles.write(queued, to: service.staged)
        wait(for: [read], timeout: 30)
        XCTAssertEqual(try? Data(contentsOf: service.staged), queued)
    }

    func testLeftoverRemovalRequiresTheExactListedName() throws {
        let service = try Fixture(home, "leftover-name").service
        _ = try service.backup()
        let recovery = service.transactions.appendingPathComponent(".rollback-" + saveNonce())
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        let copy = recovery.appendingPathComponent("Slot1.json")
        try Data("recovery".utf8).write(to: copy)
        expect("save_not_found", "host.save.error.notFound") {
            _ = try service.manage(.deleteLeftover(name: recovery.lastPathComponent))
        }
        let capture = service.snapshots.appendingPathComponent(".snapshot-caf\u{e9}")
        try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: false)
        let listed = try XCTUnwrap(service.leftovers().first?.url.lastPathComponent)
        let composed = listed.precomposedStringWithCanonicalMapping
        let alternative = composed.utf8.elementsEqual(listed.utf8)
            ? listed.decomposedStringWithCanonicalMapping : composed
        XCTAssertEqual(listed, alternative)
        XCTAssertFalse(listed.utf8.elementsEqual(alternative.utf8))
        expect("save_not_found", "host.save.error.notFound") {
            _ = try service.manage(.deleteLeftover(name: alternative))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.path))
        _ = try service.manage(.deleteLeftover(name: listed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.path))
        XCTAssertEqual(try Data(contentsOf: copy), Data("recovery".utf8))
    }

    func testInterruptedCapturesAreListedAndOnlyDeletedByHand() throws {
        let hook = CaptureHook()
        let f = try Fixture(home, "interrupted", provider: hook)
        let service = f.service
        let backup = try service.backup()
        try FileManager.default.createDirectory(at: service.transactions, withIntermediateDirectories: true)
        let captures = [service.transactions.appendingPathComponent(".preparing-" + saveNonce()),
                        service.snapshots.appendingPathComponent(".snapshot-" + saveNonce())]
        for capture in captures {
            let folder = capture.appendingPathComponent("files/main")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 65, count: 1000).write(to: folder.appendingPathComponent("Slot1.json"))
        }
        let names = Set(captures.map(\.lastPathComponent))

        // Neither a running edit's capture nor its backup is listed or removable.
        var owned = [String]()
        hook.action = {
            owned = try FileManager.default.contentsOfDirectory(atPath: service.transactions.path)
                .filter { $0.hasPrefix(".preparing-") && !names.contains($0) }
            XCTAssertEqual(owned.count, 1)
            XCTAssertEqual(Set(try service.leftovers().map(\.url.lastPathComponent)), names)
            self.expect("save_not_found", "host.save.error.notFound") { _ = try service.deleteLeftover(owned[0]) }
        }
        _ = try f.replace(11)
        XCTAssertEqual(owned.count, 1)
        hook.action = nil
        var resolved = 0
        _ = try service.createSnapshot(hot: false, origin: "manual") {
            resolved += 1
            if resolved == 2 {
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: service.snapshots.path)
                    .filter { $0.hasPrefix(".snapshot-") }.count, 2)
                XCTAssertEqual(Set(try service.leftovers().map(\.url.lastPathComponent)), names)
            }
            return try service.resolve()
        }
        XCTAssertEqual(resolved, 2)

        let state = try XCTUnwrap(service.manage(.list).observation)
        let rows = state.leftovers
        XCTAssertEqual(Set(rows.map { $0["name"] as! String }), names)
        XCTAssertTrue(rows.allSatisfy { $0["kind"] as? String == "interruptedCapture" && $0["storageBytes"] as? Int == 1000 })
        let usage = state.storageUsage
        XCTAssertEqual(usage["interruptedCount"], 2)
        XCTAssertEqual(usage["interruptedBytes"], 2000)

        for name in ["", ".", "..", backup.id, "snapshots", "automatic-backup-policy.json"] {
            expect("save_not_found", "host.save.error.notFound") { _ = try service.deleteLeftover(name) }
        }
        for name in names { _ = try service.manage(.deleteLeftover(name: name)) }
        XCTAssertEqual(try leftovers(service).count, 0)
        XCTAssertEqual(try f.rows()[backup.id]?["valid"] as? Bool, true)
    }
}
