"""Hades typed wire values and deep v16 details through portable Swift fixtures."""

import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
from textwrap import indent
import traceback

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(Path(__file__).parent / "fixtures"))

from games.hades.save_document import encode_lua
from games.hades.save_values import from_typed
from hades_save_deep_details import HARNESS as DEEP_DETAILS, run_deep_details
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

SWIFTC = shutil.which('swiftc')
if not SWIFTC:
    raise SystemExit('swiftc required')

HARNESS = r'''
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

let finiteRaw = try JSONDecoder().decode(HadesSaveValue.self, from:
    Data(#"{"luaType":"number","encoding":"ieee754","value":"0000000000004540"}"#.utf8))
check(finiteRaw == .rawNumber("0000000000004540") && finiteRaw.scalarText == nil,
      "pending IEEE input must reopen as typed JSON, not an inline decimal")
check(HadesSaveValue.number(42).scalarText == "42", "ordinary numeric input lost the scalar editor")

let large = Double(sign: .plus, exponent: 100, significand: 1)
let exactLarge = "1267650600228229401496703205376"
check(HadesSaveValue.number(large).scalarText == exactLarge, "scalar prefill rounded an exact large integer")
let scalarPrefill = TrainerJSONNumericInput.number(HadesSaveValue.number(large).scalarText!)!
check(scalarPrefill.bitPattern == large.bitPattern, "scalar prefill could not be submitted unchanged")
let typedLarge = HadesSaveValue.inputJSON("{\"luaType\":\"number\",\"value\":\(exactLarge)}")!
check((typedLarge.object["value"] as! NSNumber).doubleValue.bitPattern == large.bitPattern,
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
    check(HadesSaveValue.inputJSON(invalid) == nil, "typed input silently accepted an invalid shape: \(invalid)")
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
    guard let value = HadesSaveValue.inputJSON(text) else { fatalError("typed input rejected an accepted shape: \(text)") }
    samples.append(["name": name, "value": value.object])
}
let wire = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
print(String(data: wire, encoding: .utf8)!)
'''


def run_wire(binary):
    wire = subprocess.check_output([str(binary)], text=True)
    samples = {item['name']: item['value'] for item in json.loads(wire)}
    large_bytes = struct.pack('<d', float(2 ** 100))
    for name in ('direct', 'scalar-prefill', 'typed-input', 'typed-prefill'):
        assert struct.pack('<d', from_typed(samples[name])) == large_bytes, name
    for name in ('negative-zero', 'typed-negative-zero', 'null-negative-zero'):
        assert struct.pack('<d', from_typed(samples[name])) == bytes.fromhex('0000000000000080'), name
    assert from_typed(samples['null-nil']) is None
    assert from_typed(samples['null-boolean']) is False
    assert from_typed(samples['null-number']) == 1
    assert from_typed(samples['null-string']) == 'abc'
    assert from_typed(samples['null-table']).entries() == (('key', None),)
    assert from_typed(samples['tag-base64']).encode('utf-8', errors='surrogateescape') == b'\xff\x00'
    assert from_typed(samples['tag-ieee754']).raw == bytes.fromhex('010000000000f07f')
    assert from_typed(samples['node-extra']) == 1

    table = from_typed(samples['table'])
    assert table.array_size == 0 and table.hash_size == 6
    assert [key for key, _ in table.entries()] == ['big', 'zero', 'raw', '\udcff\x00', float(2 ** 100), 'other']
    assert struct.pack('<d', table['big']) == large_bytes
    assert table['zero'].raw == bytes.fromhex('0000000000000080')
    assert table['raw'].raw == bytes.fromhex('010000000000f07f')
    assert table['\udcff\x00'].encode('utf-8', errors='surrogateescape') == b'\xfe\x00'
    assert table[float(2 ** 100)] == 'large numeric key'
    assert table['other'] is True
    assert encode_lua([from_typed(samples['table-prefill'])]) == encode_lua([table])
    changed = from_typed(samples['table-edited'])
    assert [key for key, _ in changed.entries()[:-1]] == [key for key, _ in table.entries()[:-1]]
    assert encode_lua([value for _, value in changed.entries()[:-1]]) == encode_lua([value for _, value in table.entries()[:-1]])
    assert changed.entries()[-1] == ('changed', True)
    assert changed.array_size == table.array_size and changed.hash_size == table.hash_size
    print('hades_save_value_wire_precision_and_prefill_ok')


with tempfile.TemporaryDirectory(prefix='mgt-hades-save-value-wire-') as temporary:
    base = Path(temporary)
    # Compile the product's value and row types without the AppKit/Combine
    # editor model; the same executable runs the wire and depth cases.
    source = (ROOT / 'Modules/hades/frontend/HadesSaveEditorModel.swift').read_text()
    value_source = source.split('\nenum HadesSaveEditorDomain', 1)[0].replace('import Combine\n', '')
    row_source = source.split('struct HadesSaveEditorRow:', 1)[1].split('\nstruct HadesSaveEditorReview:', 1)[0]
    values_file, main, binary = base / 'HadesSaveValue.swift', base / 'main.swift', base / 'save-values'
    values_file.write_text(value_source + '\nstruct HadesSaveEditorRow:' + row_source)
    main.write_text(
        'import Foundation\nif CommandLine.arguments.count == 1 {\n'
        + indent(HARNESS.removeprefix('\nimport Foundation\n'), '    ')
        + '} else {\n'
        + indent(DEEP_DETAILS.removeprefix('\nimport Foundation\n'), '    ')
        + '}\n'
    )
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [ROOT / 'Sources/Core/Runtime/TrainerJSON.swift',
                                                 ROOT / 'Sources/Core/Input/TrainerJSONNumericInput.swift']),
                 SwiftModule('Hades', [values_file], (SWIFT_CORE_MODULE,))],
        harness_sources=[main], output=binary, flags=(), swiftc=SWIFTC, cwd=ROOT,
    )

    failures = []
    for name, run in (('wire precision', run_wire), ('deep details', run_deep_details)):
        try:
            run(binary)
        except Exception:
            traceback.print_exc()
            failures.append(name)
    if failures:
        raise SystemExit('Failed Hades portable Save cases: ' + ', '.join(failures))
