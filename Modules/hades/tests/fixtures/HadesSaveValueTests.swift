import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func fixtureDirectory() throws -> URL {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func testWirePrecision() throws {
        let directory = try fixtureDirectory()

        let finiteRaw = try JSONDecoder().decode(HadesSaveValue.self, from:
            Data(#"{"luaType":"number","encoding":"ieee754","value":"0000000000004540"}"#.utf8))
        XCTAssertTrue(finiteRaw == .rawNumber("0000000000004540") && finiteRaw.scalarText == nil,
              "pending IEEE input must reopen as typed JSON, not an inline decimal")
        XCTAssertTrue(HadesSaveValue.number(42).scalarText == "42", "ordinary numeric input lost the scalar editor")

        let large = Double(sign: .plus, exponent: 100, significand: 1)
        let exactLarge = "1267650600228229401496703205376"
        XCTAssertTrue(HadesSaveValue.number(large).scalarText == exactLarge, "scalar prefill rounded an exact large integer")
        let scalarPrefill = TrainerJSONNumericInput.number(HadesSaveValue.number(large).scalarText!)!
        XCTAssertTrue(scalarPrefill.bitPattern == large.bitPattern, "scalar prefill could not be submitted unchanged")
        let typedLarge = HadesSaveValue.inputJSON("{\"luaType\":\"number\",\"value\":\(exactLarge)}")!
        XCTAssertTrue((typedLarge.object["value"] as! NSNumber).doubleValue.bitPattern == large.bitPattern,
              "typed input lost its validated large integer before wire output")
        let prefilledLarge = HadesSaveValue.inputJSON(HadesSaveValue.number(large).json)!
        let typedZero = HadesSaveValue.inputJSON(#"{"luaType":"number","value":-0.0}"#)!

        let table = HadesSaveValue.table(arraySize: 0, hashSize: 6, entries: [
            .init(key: .string("big"), value: .number(large)),
            .init(key: .string("zero"), value: .number(-0.0)),
            .init(key: .string("raw"), value: .rawNumber("010000000000f07f")),
            .init(key: .rawString("/wA="), value: .rawString("/gA=")),
            .init(key: .number(large), value: .string("large numeric key")),
            .init(key: .string("other"), value: .boolean(true))])
        let prefilledTable = HadesSaveValue.inputJSON(table.json)!
        let changedTable = HadesSaveValue.inputJSON(table.json.replacingOccurrences(of: "\"other\"", with: "\"changed\""))!
        for invalid in [#"{"luaType":"number","value":9007199254740993}"#,
                        #"{"luaType":"number","value":1.2676506002282294e30}"#,
                        #"{"luaType":"number","value":true}"#,
                        #"{"luaType":"boolean","value":1}"#,
                        #"{"luaType":"number","encoding":1,"value":1}"#,
                        #"{"luaType":"number","encoding":"bogus","value":1}"#,
                        #"{"luaType":"number","encoding":"base64","value":1}"#,
                        #"{"luaType":"string","encoding":"bogus","value":"abc"}"#,
                        #"{"luaType":"string","encoding":"ieee754","value":"0000000000000080"}"#,
                        #"{"luaType":"nil","encoding":"bogus"}"#,
                        #"{"luaType":"nil","encoding":true}"#,
                        #"{"luaType":"boolean","encoding":"bogus","value":true}"#,
                        #"{"luaType":"boolean","encoding":1,"value":true}"#,
                        #"{"luaType":"table","encoding":"bogus","arraySize":0,"hashSize":0,"entries":[]}"#,
                        #"{"luaType":"table","encoding":[],"arraySize":0,"hashSize":0,"entries":[]}"#,
                        #"{"luaType":"table","arraySize":false,"hashSize":0,"entries":[]}"#,
                        #"{"luaType":"table","arraySize":0.5,"hashSize":0,"entries":[]}"#,
                        #"{"luaType":"table","arraySize":0,"entries":[]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"nil"}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","value":"key"},"value":{"luaType":"number","encoding":"bogus","value":1}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","encoding":"bogus","value":"key"},"value":{"luaType":"nil"}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","value":"key"},"value":{"luaType":"nil"},"extra":true}]}"#] {
            XCTAssertTrue(HadesSaveValue.inputJSON(invalid) == nil, "typed input silently accepted an invalid shape: \(invalid)")
        }
        var samples: [[String: Any]] = [
            ["name": "direct", "value": HadesSaveValue.number(large).object],
            ["name": "scalar-prefill", "value": HadesSaveValue.number(scalarPrefill).object],
            ["name": "typed-input", "value": typedLarge.object],
            ["name": "typed-prefill", "value": prefilledLarge.object],
            ["name": "negative-zero", "value": HadesSaveValue.number(-0.0).object],
            ["name": "typed-negative-zero", "value": typedZero.object],
            ["name": "table", "value": table.object],
            ["name": "table-prefill", "value": prefilledTable.object],
            ["name": "table-edited", "value": changedTable.object]]
        for (name, text) in [
            ("null-nil", #"{"luaType":"nil","encoding":null}"#),
            ("null-boolean", #"{"luaType":"boolean","encoding":null,"value":false}"#),
            ("null-number", #"{"luaType":"number","encoding":null,"value":1}"#),
            ("null-negative-zero", #"{"luaType":"number","encoding":null,"value":-0.0}"#),
            ("null-string", #"{"luaType":"string","encoding":null,"value":"abc"}"#),
            ("null-table", #"{"luaType":"table","encoding":null,"arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","encoding":null,"value":"key"},"value":{"luaType":"nil","encoding":null}}]}"#),
            ("tag-base64", #"{"luaType":"string","encoding":"base64","value":"/wA="}"#),
            ("tag-ieee754", #"{"luaType":"number","encoding":"ieee754","value":"010000000000f07f"}"#),
            ("node-extra", #"{"luaType":"number","value":1,"extra":true}"#)] {
            let value = try XCTUnwrap(HadesSaveValue.inputJSON(text), "typed input rejected an accepted shape: \(text)")
            samples.append(["name": name, "value": value.object])
        }
        let wire = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
        try wire.write(to: directory.appendingPathComponent("wire.json"))
    }

    func testDeepDetails() throws {
        let directory = try fixtureDirectory()
        var results = [Data]()

        struct Detail: Decodable { let row: HadesSaveEditorRow }
        for depth in [169, 170, 171, 200, 249] {
            let input = try String(contentsOf: directory.appendingPathComponent("\(depth).json"), encoding: .utf8)
            guard let envelope = try TrainerJSON.object(with: Data(input.utf8)) as? [String: Any],
                  let result = envelope["result"] as? [String: Any] else { XCTFail("wire depth \(depth)"); continue }
            // The details consumer reserializes the decoded result before Decodable.
            let data = try JSONSerialization.data(withJSONObject: result)
            let detail = try JSONDecoder().decode(Detail.self, from: data)
            guard let value = detail.row.typedValue,
                  let unchanged = HadesSaveValue.inputJSON(value.json), unchanged == value,
                  let changed = HadesSaveValue.inputJSON(value.json.replacingOccurrences(of: "edit-me", with: "edited"))
            else { XCTFail("typed prefill/edit depth \(depth)"); continue }
            let request: [String: Any] = ["command": "save_editor_stage", "params": [
                "entryId": detail.row.id, "baselineGeneration": detail.row.baselineGeneration,
                "operation": "set", "value": changed.object]]
            let output: [String: Any] = ["depth": depth, "unchanged": unchanged.object, "request": request]
            results.append(try JSONSerialization.data(withJSONObject: output))
        }
        try Data(results.joined(separator: [10])).write(to: directory.appendingPathComponent("details.jsonl"))
    }
}
