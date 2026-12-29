import Foundation
import XCTest

extension FixtureContracts {
    func testCommandFlags() throws {
        XCTAssertTrue(Hades2Command.setDesired.offlineIntent(connected: false))
        XCTAssertTrue(!Hades2Command.setDesired.offlineIntent(connected: true))
        XCTAssertTrue(!Hades2Command.setDesired.requiresTrustedTarget(connected: false))
        XCTAssertTrue(Hades2Command.setDesired.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!Hades2Command.scan.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.catalog.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.observeStatus.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.localDisconnect.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.localDisconnect.requiresTargetOwnership)
        XCTAssertFalse(Hades2Command.localDisableAll.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.localQuit.requiresTrustedTarget(connected: true))
        XCTAssertTrue(Hades2Command.localDisableAll.requiresTargetOwnership)
        XCTAssertTrue(Hades2Command.localQuit.requiresTargetOwnership)
        XCTAssertTrue(!Hades2Command.saveEditorApply.requiresTrustedTarget(connected: true))
        XCTAssertTrue(Hades2Command.spawnReward.requiresTrustedTarget(connected: false))
        XCTAssertTrue(Hades2Command.diagnostics.requiresTrustedTarget(connected: true))
        XCTAssertTrue(Hades2Command.diagnostics.requiresTrustedTarget(connected: false))
        XCTAssertFalse(Hades2Command.diagnostics.pureObservation)
        XCTAssertFalse(Hades2Command.diagnosticsPassive.requiresTrustedTarget(connected: true))
        XCTAssertFalse(Hades2Command.diagnosticsPassive.requiresTargetOwnership)
        XCTAssertTrue(Hades2Command.diagnosticsPassive.pureObservation)
        XCTAssertTrue(Hades2Command.launch.requiresTargetOwnership && Hades2Command.reloadPreferences.requiresTargetOwnership)
        XCTAssertTrue(Hades2Command.setDesired.requiresTargetOwnership && Hades2Command.loadProfile.requiresTargetOwnership)
        XCTAssertTrue(!Hades2Command.diagnostics.requiresTargetOwnership && !Hades2Command.spawnReward.requiresTargetOwnership)

        // Maintenance is allowed only after the game stops. The Host
        // must still own the target while a prior process remains fenced.
        for command in [Hades2Command.prepare, .restore] {
            XCTAssertFalse(command.requiresTrustedTarget(connected: false))
            XCTAssertTrue(command.requiresTargetOwnership)
            XCTAssertFalse(command.offlineIntent(connected: false))
        }
        XCTAssertTrue(Hades2Command.prepare.timeout == 560 && Hades2Command.restore.timeout == 240)
        XCTAssertTrue(Hades2Command.diagnostics.timeout == 70 && Hades2Command.loadProfile.timeout == 55)
        XCTAssertTrue(Hades2Command.saveEditorInventory.timeout == 30 && Hades2Command.saveEditorOpen.timeout == 35)

        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_COMMANDS"])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: URL(fileURLWithPath: path))
        ) as? [[String: Any]])
        for row in rows {
            let name = try XCTUnwrap(row["name"] as? String, "missing command name")
            let command = try XCTUnwrap(Hades2Command(rawValue: name), "unknown command: \(name)")
            let trusted = try XCTUnwrap(row["requiresTrustedTarget"] as? Bool, "\(name): requiresTrustedTarget")
            let offline = try XCTUnwrap(row["supportsOfflineIntent"] as? Bool, "\(name): supportsOfflineIntent")
            let timeout = try XCTUnwrap(row["timeoutSeconds"] as? NSNumber, "\(name): timeoutSeconds")
            let ownership = try XCTUnwrap(row["requiresTargetOwnership"] as? Bool, "\(name): requiresTargetOwnership")
            XCTAssertTrue(command.timeout == timeout.doubleValue)
            XCTAssertTrue(command.requiresTargetOwnership == ownership)
            XCTAssertEqual(command.pureObservation, row["pureObservation"] as? Bool ?? false)
            XCTAssertTrue(command.requiresTrustedTarget(connected: true) == trusted)
            XCTAssertTrue(command.requiresTrustedTarget(connected: false) == (trusted && !offline))
            XCTAssertTrue(command.offlineIntent(connected: false) == offline)
        }
    }
}
