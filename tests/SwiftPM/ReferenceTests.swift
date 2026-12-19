import Foundation
import XCTest
@testable import TrainerCore
import TrainerBackendCore

final class ReferenceTests: XCTestCase {
    func testPortableWireAndStorageNumbers() throws {
        let data = Data(#"{"wide":9007199254740993,"limit":9223372036854775807,"real":1.0,"flag":true}"#.utf8)
        let host = try XCTUnwrap(TrainerCore.TrainerJSON.object(with: data) as? [String: Any])
        let worker = try BackendFiles.json(data)
        for document in [host, worker] {
            XCTAssertEqual(BackendFiles.integer(document["wide"]), 9_007_199_254_740_993)
            XCTAssertEqual(BackendFiles.integer(document["limit"]), Int.max)
            XCTAssertNil(BackendFiles.integer(document["real"]))
            XCTAssertNil(BackendFiles.integer(document["flag"]))
        }
    }
}
