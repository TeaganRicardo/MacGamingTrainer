import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func testNumericMatrix() throws {
        let env = ProcessInfo.processInfo.environment
        try DaveNumericFixture.verify(matrixPath: XCTUnwrap(env["MGT_XCTEST_MATRIX"]))
        do {
            try DaveNumericFixture.verify(matrixPath: XCTUnwrap(env["MGT_XCTEST_MISSING"]))
            XCTFail("missing battery row went unnoticed")
        } catch PercentMatrixMismatch.inventory("dave_the_diver", let ids) where ids == ["battery"] {}
        do {
            try DaveNumericFixture.verify(matrixPath: XCTUnwrap(env["MGT_XCTEST_WRONG"]))
            XCTFail("wrong battery unit went unnoticed")
        } catch PercentMatrixMismatch.encoding("dave_the_diver.battery") {}
    }
}
