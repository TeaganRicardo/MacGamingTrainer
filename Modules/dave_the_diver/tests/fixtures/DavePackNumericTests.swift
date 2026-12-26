import Foundation
import TrainerCore
import XCTest

/// The actual checked-in pack's percent fields, not a frontend's parallel list.
final class FixtureContracts: XCTestCase {
    private struct Descriptor {
        let percent: GamePackWorkbench.Percent
        let field: TrainerPercentField
        let action: GamePackWorkbench.Action
    }

    func testNumericMatrix() throws {
        let env = ProcessInfo.processInfo.environment
        let directory = try XCTUnwrap(env["MGT_XCTEST_WORKBENCH"])
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf: URL(fileURLWithPath: directory)))
        var fields: [String: Descriptor] = [:]
        var integers = Set<String>(), amounts = Set<String>()
        func add(_ id: String, _ percent: GamePackWorkbench.Percent, _ action: GamePackWorkbench.Action) throws {
            let editor = try XCTUnwrap(percent.editor, id)
            XCTAssertNil(fields.updateValue(.init(percent: percent, field: editor, action: action), forKey: id))
        }
        for section in workbench.sections {
            for group in section.groups {
                guard case .metrics(let metrics, _, _) = group else { continue }
                for metric in metrics {
                    let edit = try XCTUnwrap(metric.edit)
                    switch edit.bounds {
                    case .percent(let percent):
                        try add(metric.id, percent, edit.action)
                        XCTAssertEqual(edit.action.live.params["field"], .string(metric.id))
                    case .count(let count):
                        if count.whole { integers.insert(metric.id) } else { amounts.insert(metric.id) }
                    }
                    if let maximum = metric.maximumEdit {
                        XCTAssertTrue(maximum.count.whole)
                        XCTAssertEqual(maximum.action.live.params["field"], .string(maximum.id))
                        integers.insert(maximum.id)
                    }
                }
            }
        }
        for row in workbench.rows {
            if case .speed = row.kind {
                let percent = try XCTUnwrap(row.speedPercent)
                try add(row.id, percent, row.action)
                XCTAssertEqual(row.action.live.command, "set_game_speed")
            }
            if let gain = row.multiplier {
                try add(row.id, gain.percent, gain.action)
                XCTAssertEqual(gain.id, row.id + "Rate")
                XCTAssertEqual(gain.action.live.command, "set_multiplier")
                XCTAssertEqual(gain.action.live.params["feature"], .string(row.id))
                XCTAssertEqual(gain.preset, 2)
            }
        }
        XCTAssertEqual(integers, ["oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
                                  "itemCount", "gold", "bei", "chefFlame", "followers", "wasabi", "research", "trust",
                                  "likes", "charm", "tips", "otherSales"])
        XCTAssertEqual(amounts, ["depthBonus", "hitGrace", "carryCapacity", "serving"])

        enum Mismatch: Error, Equatable { case inventory([String]), encoding(String) }
        func matrix(_ name: String) throws {
            let path = try XCTUnwrap(env["MGT_XCTEST_" + name])
            let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").dropFirst()
                .map { $0.components(separatedBy: "\t") }.filter { $0[0] == "dave_the_diver" && $0[1] == "workbench" }
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0[2], $0) })
            let differences = Set(fields.keys).symmetricDifference(byID.keys).sorted()
            guard differences.isEmpty else { throw Mismatch.inventory(differences) }
            for (id, desc) in fields {
                let row = byID[id]!, field = desc.field
                XCTAssertEqual(String(describing: field.meaning), row[3], id)
                guard String(describing: field.unit) == row[4] else { throw Mismatch.encoding(id) }
                let lo = Int(row[6])!, hi = Int(row[7])!
                XCTAssertEqual(field.bounds, Decimal(lo)...Decimal(hi))
                XCTAssertNil(field.step)
                for display in [lo, hi, 100, hi == 100 ? 50 : 150] {
                    let encoded = try field.parse("\(display)%")
                    XCTAssertEqual(encoded, row[4] == "factor" ? Double(display) / 100 : Double(display))
                    XCTAssertEqual(try field.parse(field.editable(encoded)), encoded)
                }
                for invalid in [lo - 1, hi + 1] { XCTAssertThrowsError(try field.parse("\(invalid)%")) }
                XCTAssertThrowsError(try field.parse("1.5×"))
            }
        }
        try matrix("MATRIX")
        XCTAssertThrowsError(try matrix("MISSING")) { XCTAssertEqual($0 as? Mismatch, .inventory(["battery"])) }
        XCTAssertThrowsError(try matrix("WRONG")) { XCTAssertEqual($0 as? Mismatch, .encoding("battery")) }

        let speed = try XCTUnwrap(fields["gameSpeed"])
        XCTAssertEqual(speed.percent.reset, 1)
        XCTAssertEqual(speed.field.offset(1.125, by: 10), 1.225)
        XCTAssertEqual(speed.field.offset(0.11, by: -10), 0.1)
        XCTAssertEqual(speed.field.offset(4.99, by: 10), 5)
        for raw: Float in [0.1, 1.1, 1.125, 1.6000001, 0.12345679, 2.675] {
            XCTAssertEqual(Float(try speed.field.parse(speed.field.editable(Double(String(raw))!))), raw)
        }
        for (id, half) in [("battery", 50.0), ("stamina", 0.5)] {
            let field = try XCTUnwrap(fields[id]?.field)
            XCTAssertEqual(try field.parse("0%"), 0)
            XCTAssertEqual(try field.parse("50%"), half)
            XCTAssertThrowsError(try field.parse("150%"))
        }
        for id in ["moneyMultiplier", "itemMultiplier"] {
            let field = try XCTUnwrap(fields[id]?.field)
            XCTAssertEqual(try field.parse("250%"), 2.5)
            XCTAssertThrowsError(try field.parse("99.99%"))
            XCTAssertThrowsError(try field.parse(""))
        }
    }
}
