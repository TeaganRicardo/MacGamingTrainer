import Foundation

import XCTest

final class FixtureContracts: XCTestCase {
    private func report(_ name: String) throws -> ([String: Any], [String: Any]) {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        let home = URL(fileURLWithPath: path, isDirectory: true)
        func read(_ suffix: String) throws -> [String: Any] {
            let bytes = try Data(contentsOf: home.appendingPathComponent(name + suffix + ".json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        }

        let input = try read("")
        let raw = try XCTUnwrap(input["catalog"] as? [String: Any])
        let rows = try XCTUnwrap(raw["rows"] as? DeadCellsLiveCatalog.Rows)
        let names = try XCTUnwrap(raw["names"] as? DeadCellsLiveCatalog.Languages)
        let actual = projectObservation(input, catalog: DeadCellsLiveCatalog(rows: rows, names: names))
        try encoded(actual).write(to: home.appendingPathComponent(name + ".result.json"))
        return (actual, try read(".expected"))
    }

    private func encoded(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    func testInMemoryObservationProjection() throws {
        let (actual, expected) = try report("tables")
        for key in ["fields", "areaKills", "editable"] {
            XCTAssertEqual(try encoded(XCTUnwrap(actual[key])), try encoded(XCTUnwrap(expected[key])), key)
        }
        let steps = try XCTUnwrap(actual["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, try XCTUnwrap(expected["stepCount"] as? Int))
        let rejected = ["observation": NSNull(), "payload": NSNull()]
        for (offset, step) in steps.enumerated().dropFirst(try XCTUnwrap(expected["firstRejected"] as? Int)) {
            XCTAssertEqual(try encoded(step), try encoded(rejected), "rejected input \(offset)")
        }
    }

    func testDeduplicatedAffixProjection() throws {
        let (actual, expected) = try report("dedup-affixes")
        let steps = try XCTUnwrap(actual["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, 1)
        let payload = try XCTUnwrap(steps.first?["payload"] as? [String: Any])
        let table = try XCTUnwrap(payload["compatibleAffixChoices"] as? [String: [String: Any]])
        let equipment = try XCTUnwrap(payload["equipment"] as? [[String: Any]])
        let expectedOrders = try XCTUnwrap(expected["orders"] as? [[String]])
        let expectedChoices = try XCTUnwrap(expected["choices"] as? [String: [String: Any]])
        XCTAssertEqual(Set(table.keys), Set(expectedOrders.flatMap { $0 }))
        XCTAssertEqual(try equipment.map { try XCTUnwrap($0["slot"] as? String) },
                       try XCTUnwrap(expected["slots"] as? [String]))
        XCTAssertEqual(equipment.count, expectedOrders.count)
        for (item, order) in zip(equipment, expectedOrders) {
            let keys = try XCTUnwrap(item["compatibleAffixes"] as? [String])
            XCTAssertEqual(try encoded(keys.map { try XCTUnwrap(table[$0]) }),
                           try encoded(order.map { try XCTUnwrap(expectedChoices[$0]) }))
        }
    }
}
