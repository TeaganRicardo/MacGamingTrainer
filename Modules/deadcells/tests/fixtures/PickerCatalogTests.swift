import Foundation

import XCTest

final class FixtureContracts: XCTestCase {
    private func checkCatalog(_ name: String, choiceList: String) throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent(name + ".json")
        let before = try Data(contentsOf: source)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        let rows = try XCTUnwrap(raw["rows"] as? DeadCellsLiveCatalog.Rows)
        let names = try XCTUnwrap(raw["names"] as? DeadCellsLiveCatalog.Languages)
        let result = try projection(DeadCellsLiveCatalog(rows: rows, names: names))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let choices = try XCTUnwrap(envelope[choiceList] as? [[String: Any]])
        let ids = try choices.map { try XCTUnwrap($0["id"] as? String) }
        let gold = try JSONDecoder().decode([String: [String]].self,
            from: Data(contentsOf: directory.appendingPathComponent("expected.json")))
        XCTAssertEqual(ids, try XCTUnwrap(gold[name]), name)
        XCTAssertEqual(try Data(contentsOf: source), before, name)
        try result.write(to: directory.appendingPathComponent(name + ".result.json"))
    }

    func testDecodedPickerCatalog() throws { try checkCatalog("tables", choiceList: "exits") }

    func testBlueprintEligibility() throws {
        try checkCatalog("pinned", choiceList: "blueprintChoices")
        try checkCatalog("restricted", choiceList: "blueprintChoices")
    }
}
