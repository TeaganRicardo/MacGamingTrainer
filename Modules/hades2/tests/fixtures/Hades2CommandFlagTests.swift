import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func testCommandFlags() throws {
        XCTAssertTrue(Hades2Command.setDesired.offlineIntent(connected: false))
        XCTAssertTrue(!Hades2Command.setDesired.offlineIntent(connected: true))
        XCTAssertTrue(!Hades2Command.setDesired.requiresTrustedTarget(connected: false))
        XCTAssertTrue(Hades2Command.setDesired.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!Hades2Command.scan.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!Hades2Command.saveEditorApply.requiresTrustedTarget(connected: true))
        XCTAssertTrue(Hades2Command.spawnReward.requiresTrustedTarget(connected: false))
        XCTAssertTrue(!Hades2Command.diagnostics.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!Hades2Command.diagnostics.requiresTrustedTarget(connected: false))
        XCTAssertTrue(Hades2Command.launch.requiresTargetOwnership && Hades2Command.reloadPreferences.requiresTargetOwnership)
        XCTAssertTrue(Hades2Command.setDesired.requiresTargetOwnership && Hades2Command.loadProfile.requiresTargetOwnership)
        XCTAssertTrue(!Hades2Command.diagnostics.requiresTargetOwnership && !Hades2Command.spawnReward.requiresTargetOwnership)

        XCTAssertTrue(Hades2Command.prepare.timeout == 560 && Hades2Command.restore.timeout == 240)
        XCTAssertTrue(Hades2Command.diagnostics.timeout == 70 && Hades2Command.loadProfile.timeout == 55)
        XCTAssertTrue(Hades2Command.saveEditorInventory.timeout == 30 && Hades2Command.saveEditorOpen.timeout == 35)

        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_COMMANDS"])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: URL(fileURLWithPath: path))
        ) as? [[String: Any]])
        for row in rows {
            let command = Hades2Command(rawValue: row["name"] as! String)!
            let trusted = row["requiresTrustedTarget"] as! Bool
            let offline = row["supportsOfflineIntent"] as! Bool
            XCTAssertTrue(command.timeout == (row["timeoutSeconds"] as! NSNumber).doubleValue)
            XCTAssertTrue(command.requiresTargetOwnership == row["requiresTargetOwnership"] as! Bool)
            XCTAssertTrue(command.requiresTrustedTarget(connected: true) == trusted)
            XCTAssertTrue(command.requiresTrustedTarget(connected: false) == (trusted && !offline))
            XCTAssertTrue(command.offlineIntent(connected: false) == offline)
        }
        let rarityReq = Hades2Request.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: false)
        XCTAssertTrue(rarityReq.params["multiplier"] == nil)
    }
}
