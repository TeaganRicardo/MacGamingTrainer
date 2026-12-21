import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func testCommandFlags() throws {
        XCTAssertTrue(HadesCommand.setFeature.offlineIntent(connected: false))
        XCTAssertTrue(!HadesCommand.setFeature.offlineIntent(connected: true))
        XCTAssertTrue(!HadesCommand.setFeature.requiresTrustedTarget(connected: false))
        XCTAssertTrue(HadesCommand.setFeature.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!HadesCommand.catalog.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!HadesCommand.saveEditorOpen.requiresTrustedTarget(connected: true))
        XCTAssertTrue(HadesCommand.addTrait.requiresTrustedTarget(connected: false))
        XCTAssertTrue(HadesCommand.connect.timeout == 190.0)
        XCTAssertTrue(HadesCommand.loadProfile.timeout == 120.0)
        XCTAssertTrue(HadesCommand.setFeature.timeout == 55.0)
        XCTAssertTrue(HadesCommand.launch.timeout > 32.0)
        XCTAssertTrue(HadesCommand.launch.requiresTargetOwnership && HadesCommand.reloadPreferences.requiresTargetOwnership)
        XCTAssertTrue(HadesCommand.setFeature.requiresTargetOwnership && HadesCommand.loadProfile.requiresTargetOwnership)
        XCTAssertTrue(!HadesCommand.diagnostics.requiresTargetOwnership && !HadesCommand.addTrait.requiresTargetOwnership)
    }
}
