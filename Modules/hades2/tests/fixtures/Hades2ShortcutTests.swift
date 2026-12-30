import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func testShortcuts() { shortcutSemantics() }
    func testInstalledAliases() { installedShortcutAliases() }
    func testInvincibilityMigration() { invincibilityShortcutMigration() }
    func testNavigation() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_LABELS"])
        try workbenchNavigation(labelsURL: URL(fileURLWithPath: path))
    }
}
