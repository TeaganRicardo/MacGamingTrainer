"""Hades typed wire values and deep v16 details through portable Swift fixtures."""

MGT_PLATFORM = "both"

import json
from pathlib import Path
import shutil
import struct
import sys
import tempfile
from textwrap import indent
import traceback

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(Path(__file__).parent / "fixtures"))

from hades_save import Entries, RawNumber
from hades_save_deep_details import HARNESS as DEEP_DETAILS, verify_deep_details, wire, write_deep_details
from offline_xctest import run_offline_xctest
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule

SWIFTC = shutil.which('swiftc')
if not SWIFTC:
    raise SystemExit('swiftc required')

HARNESS = r'''
import Foundation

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
'''


def verify_wire(output):
    samples = {item["name"]: item["value"] for item in json.loads(output)}
    large = 2 ** 100
    negative_zero = RawNumber("0000000000000080")
    raw = RawNumber("010000000000f07f")
    for name in ("direct", "scalar-prefill", "typed-input", "typed-prefill"):
        number = samples[name]
        assert number == wire(large), name
        assert struct.pack("<d", number["value"]) == struct.pack("<d", large), name
    for name in ("negative-zero", "typed-negative-zero", "null-negative-zero"):
        assert samples[name] == wire(negative_zero), name

    assert samples["null-nil"] == wire(None)
    assert samples["null-boolean"] == wire(False) and samples["null-boolean"]["value"] is False
    assert samples["null-number"] == samples["node-extra"] == wire(1)
    assert samples["null-string"] == wire("abc")
    assert samples["null-table"] == wire(Entries([("key", None)]))
    assert samples["tag-base64"] == wire(b"\xff\x00")
    assert samples["tag-ieee754"] == wire(raw)

    table = [("big", large), ("zero", negative_zero), ("raw", raw), (b"\xff\x00", b"\xfe\x00"),
             (large, "large numeric key"), ("other", True)]
    assert samples["table"] == samples["table-prefill"] == wire(Entries(table))
    assert samples["table-edited"] == wire(Entries([*table[:-1], ("changed", True)]))
    print('hades_save_value_wire_precision_and_prefill_ok')


with tempfile.TemporaryDirectory(prefix='mgt-hades-save-value-wire-') as temporary:
    base = Path(temporary)
    # Compile the product's value and row types without the AppKit/Combine
    # editor model; the same XCTest target runs the wire and depth cases.
    source = (ROOT / 'Modules/hades/frontend/HadesSaveEditorModel.swift').read_text()
    value_source = source.split('\nenum HadesSaveEditorDomain', 1)[0].replace('import Combine\n', '')
    row_source = source.split('struct HadesSaveEditorRow:', 1)[1].split('\nstruct HadesSaveEditorReview:', 1)[0]
    values_file, main = base / 'HadesSaveValue.swift', base / 'SaveValueTests.swift'
    values_file.write_text(value_source + '\nstruct HadesSaveEditorRow:' + row_source)
    main.write_text(
        'import Foundation\nimport XCTest\n\nfinal class FixtureContracts: XCTestCase {\n'
        '    func fixtureDirectory() throws -> URL {\n'
        '        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])\n'
        '        return URL(fileURLWithPath: path, isDirectory: true)\n'
        '    }\n\n'
        '    func testWirePrecision() throws {\n'
        '        let directory = try fixtureDirectory()\n' +
        indent(HARNESS.removeprefix('\nimport Foundation\n'), '        ') +
        '    }\n\n'
        '    func testDeepDetails() throws {\n'
        '        let directory = try fixtureDirectory()\n'
        '        var results = [Data]()\n' +
        indent(DEEP_DETAILS.removeprefix('\nimport Foundation\n'), '        ') +
        '        try Data(results.joined(separator: [10])).write(to: directory.appendingPathComponent("details.jsonl"))\n'
        '    }\n}\n'
    )
    write_deep_details(base)
    run_offline_xctest("hades_save_value_wire",
        modules=[SwiftModule(SWIFT_CORE_MODULE, [ROOT / 'Sources/Core/Runtime/TrainerJSON.swift',
                                                 ROOT / 'Sources/Core/Input/TrainerJSONNumericInput.swift']),
                 SwiftModule('Hades', [values_file], (SWIFT_CORE_MODULE,))],
        test_sources=[main], methods=["testWirePrecision", "testDeepDetails"], inputs={"DIRECTORY": base},
        swiftc=SWIFTC, cwd=ROOT,
    )

    failures = []
    for name, file, verify in (
            ('wire precision', 'wire.json', verify_wire), ('deep details', 'details.jsonl', verify_deep_details)):
        try:
            verify((base / file).read_text(encoding='utf-8'))
        except Exception:
            traceback.print_exc()
            failures.append(name)
    if failures:
        raise SystemExit('Failed Hades portable Save cases: ' + ', '.join(failures))
