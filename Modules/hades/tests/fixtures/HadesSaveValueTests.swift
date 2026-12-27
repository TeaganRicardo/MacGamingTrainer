import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func fixtureDirectory() throws -> URL {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The real Pack path: Core's authored JSON parser, then Hades'
    /// Worker-owned typed Lua validation and exact authored scalar representation.
    private func typedWire(_ text: String) -> [String: Any]? {
        guard let value = TrainerSaveEditorJSONValue.parseJSON(text) else { return nil }
        return try? HadesSavePack.toLua(value.anyObject)
    }
    private func editorValue(_ value: HadesLuaValue) -> TrainerSaveEditorJSONValue {
        TrainerSaveEditorJSONValue(any: HadesSavePack.toEditor(value.typed))!
    }

    func testWirePrecision() throws {
        let directory = try fixtureDirectory()
        let finiteRaw = try XCTUnwrap(TrainerSaveEditorJSONValue.parseJSON(
            #"{"luaType":"number","encoding":"ieee754","value":"0000000000004540"}"#))
        XCTAssertNil(finiteRaw.scalarText, "pending IEEE input must reopen as typed JSON, not an inline decimal")
        XCTAssertEqual((finiteRaw.anyObject as? [String: Any])?["encoding"] as? String, "ieee754")
        let authoredFinite = try HadesSavePack.toLua(finiteRaw.anyObject)
        XCTAssertEqual(authoredFinite["encoding"] as? String, "ieee754")
        XCTAssertEqual(authoredFinite["value"] as? String, "0000000000004540")
        let authoredZero = try XCTUnwrap(typedWire(#"{"luaType":"number","encoding":"ieee754","value":"0000000000000000"}"#))
        XCTAssertEqual(authoredZero["encoding"] as? String, "ieee754")
        XCTAssertEqual(authoredZero["value"] as? String, "0000000000000000")
        let ordinaryZero = try HadesSavePack.toLua(0)
        XCTAssertNil(ordinaryZero["encoding"], "ordinary zero must remain an ordinary reselection")
        XCTAssertEqual(ordinaryZero["luaType"] as? String, "number")
        XCTAssertEqual((ordinaryZero["value"] as? NSNumber)?.doubleValue, 0)
        let encodedUTF8 = try XCTUnwrap(typedWire(#"{"luaType":"string","encoding":"base64","value":"YWJj"}"#))
        XCTAssertEqual(encodedUTF8["encoding"] as? String, "base64")
        XCTAssertEqual(encodedUTF8["value"] as? String, "YWJj")
        XCTAssertTrue(editorValue(.number(bits: Double(42).bitPattern)).scalarText == "42",
                      "ordinary numeric input lost the scalar editor")

        let large = Double(sign: .plus, exponent: 100, significand: 1)
        let exactLarge = "1267650600228229401496703205376"
        let nativeLarge = HadesLuaValue.number(bits: large.bitPattern)
        let reportedLarge = editorValue(nativeLarge)
        XCTAssertTrue(reportedLarge.scalarText == exactLarge, "scalar prefill rounded an exact large integer")
        let scalarPrefill = TrainerJSONNumericInput.number(reportedLarge.scalarText!)!
        XCTAssertTrue(scalarPrefill.bitPattern == large.bitPattern, "scalar prefill could not be submitted unchanged")
        let typedLarge = try XCTUnwrap(typedWire("{\"luaType\":\"number\",\"value\":\(exactLarge)}"))
        XCTAssertTrue((typedLarge["value"] as! NSNumber).doubleValue.bitPattern == large.bitPattern,
                      "typed input lost its validated large integer before wire output")
        let prefilledLarge = try XCTUnwrap(typedWire(reportedLarge.jsonText))
        let typedZero = try XCTUnwrap(typedWire(#"{"luaType":"number","value":-0.0}"#))

        let table = HadesLuaValue.table(arrayCount: 0, entries: [
            (.string(Data("big".utf8)), nativeLarge),
            (.string(Data("zero".utf8)), .number(bits: (-0.0 as Double).bitPattern)),
            (.string(Data("raw".utf8)), .number(bits: 0x7ff0000000000001)),
            (.string(Data([0xff, 0])), .string(Data([0xfe, 0]))),
            (nativeLarge, .string(Data("large numeric key".utf8))),
            (.string(Data("other".utf8)), .boolean(true))])
        let shown = editorValue(table)
        let prefilledTable = try XCTUnwrap(typedWire(shown.jsonText))
        let changedTable = try XCTUnwrap(typedWire(shown.jsonText.replacingOccurrences(of: "\"other\"", with: "\"changed\"")))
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
                        #"{"luaType":"table","hashSize":0,"entries":[]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"nil"}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","value":"key"},"value":{"luaType":"number","encoding":"bogus","value":1}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","encoding":"bogus","value":"key"},"value":{"luaType":"nil"}}]}"#,
                        #"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","value":"key"},"value":{"luaType":"nil"},"extra":true}]}"#] {
            XCTAssertTrue(typedWire(invalid) == nil, "typed input silently accepted an invalid shape: \(invalid)")
        }
        var samples: [[String: Any]] = [
            ["name": "direct", "value": nativeLarge.typed],
            ["name": "scalar-prefill", "value": try HadesSavePack.toLua(scalarPrefill)],
            ["name": "typed-input", "value": typedLarge],
            ["name": "typed-prefill", "value": prefilledLarge],
            ["name": "negative-zero", "value": HadesLuaValue.number(bits: (-0.0 as Double).bitPattern).typed],
            ["name": "typed-negative-zero", "value": typedZero],
            ["name": "table", "value": table.typed],
            ["name": "table-prefill", "value": prefilledTable],
            ["name": "table-edited", "value": changedTable]]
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
            let value = try XCTUnwrap(typedWire(text), "typed input rejected an accepted shape: \(text)")
            samples.append(["name": name, "value": value])
        }
        let wire = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
        try wire.write(to: directory.appendingPathComponent("wire.json"))
    }

    func testDeepDetails() throws {
        let directory = try fixtureDirectory()
        var results = [Data]()

        struct Detail: Decodable { let row: TrainerSaveEditorRow }
        for depth in [169, 170, 171, 200, 249] {
            let input = try String(contentsOf: directory.appendingPathComponent("\(depth).json"), encoding: .utf8)
            guard let envelope = try TrainerJSON.object(with: Data(input.utf8)) as? [String: Any],
                  let result = envelope["result"] as? [String: Any] else { XCTFail("wire depth \(depth)"); continue }
            let projected = HadesSavePack.reply(result, domain: "advanced", language: "en")
            let data = try JSONSerialization.data(withJSONObject: projected)
            var row = try JSONDecoder().decode(Detail.self, from: data).row
            row.attachWireFields(projected["row"] as! [String: Any])
            let prefill = row.sheetText(nil)
            guard let original = try? HadesSavePack.toLua(row.value!.anyObject),
                  let unchanged = typedWire(prefill), let edited = TrainerSaveEditorJSONValue.parseJSON(
                    prefill.replacingOccurrences(of: "edit-me", with: "edited")),
                  try HadesLuaValue.tree(unchanged).same(HadesLuaValue.tree(original))
            else { XCTFail("typed prefill/edit depth \(depth)"); continue }
            let params = try HadesSavePack.request("save_editor_stage", [
                "entryId": row.id, "baselineGeneration": row.baselineGeneration, "operation": "set",
                "value": edited.anyObject])
            let request: [String: Any] = ["command": "save_editor_stage", "params": params]
            let output: [String: Any] = ["depth": depth, "unchanged": unchanged, "request": request]
            results.append(try JSONSerialization.data(withJSONObject: output))
        }
        try Data(results.joined(separator: [10])).write(to: directory.appendingPathComponent("details.jsonl"))
    }
}
