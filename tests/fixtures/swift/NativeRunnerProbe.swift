
import XCTest

final class FixtureContracts: XCTestCase {
    func testAExpectedFailure() { XCTFail("offline native intentional failure") }
    func testZLaterSentinel() { print("offline_native_sentinel_ok", fixtureSourceVersion) }
}
