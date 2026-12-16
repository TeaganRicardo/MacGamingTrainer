"""Supported v16 depth survives details, Swift editing and native bytes."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path[:0] = [str(ROOT / 'Backend'), str(Path(__file__).resolve().parent / 'fixtures')]

from hades_save import build_save
from hades_save_comparison import environment
from games.hades.save_document import HadesSaveDocument, LuaTable, LuaNumber, encode_lua
from games.hades import save_values
from games.hades.save_workspace import HadesSaveWorkspace
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

SWIFTC = shutil.which('swiftc')
if not SWIFTC:
    raise SystemExit('swiftc required')

HARNESS = r'''
import Foundation

struct Detail: Decodable { let row: HadesSaveEditorRow }
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for depth in [169, 170, 171, 200, 249] {
    let input = try String(contentsOf: directory.appendingPathComponent("\(depth).json"), encoding: .utf8)
    guard let envelope = try TrainerJSON.object(with: Data(input.utf8)) as? [String: Any],
          let result = envelope["result"] as? [String: Any] else { fatalError("wire depth \(depth)") }
    // The details consumer reserializes the decoded result before Decodable.
    let data = try JSONSerialization.data(withJSONObject: result)
    let detail = try JSONDecoder().decode(Detail.self, from: data)
    guard let value = detail.row.typedValue,
          let unchanged = HadesSaveValue.inputJSON(value.json), unchanged == value,
          let changed = HadesSaveValue.inputJSON(value.json.replacingOccurrences(of: "edit-me", with: "edited"))
    else { fatalError("typed prefill/edit depth \(depth)") }
    let request: [String: Any] = ["command": "save_editor_stage", "params": [
        "entryId": detail.row.id, "baselineGeneration": detail.row.baselineGeneration,
        "operation": "set", "value": changed.object]]
    let output: [String: Any] = ["depth": depth, "unchanged": unchanged.object, "request": request]
    print(String(data: try JSONSerialization.data(withJSONObject: output), encoding: .utf8)!)
}
'''


def deep_value(depth):
    node = LuaTable(1, 6, [
        (1.0, 'edit-me'), ('same', True), ('same', False),
        ('zero', LuaNumber(bytes.fromhex('0000000000000080'))),
        ('nan', LuaNumber(bytes.fromhex('010000000000f87f'))),
        ('bytes', b'\xff\x00'.decode('utf-8', 'surrogateescape')),
        (True, 2.0 ** 100),
    ])
    for index in range(depth):
        node = LuaTable(0, 1, [('child-' + str(index), node)])
    return node


with tempfile.TemporaryDirectory(prefix='mgt-hades-deep-details-') as temporary:
    base = Path(temporary)
    fixtures = {}
    for depth in (169, 170, 171, 200, 249):
        saves, service = environment(base / str(depth))
        document = HadesSaveDocument.from_bytes(build_save())
        node = deep_value(depth)
        document.lua_values.append(node)
        original = document.to_bytes()
        assert HadesSaveDocument.from_bytes(original).to_bytes() == original
        (saves / 'Profile1.sav').write_bytes(original)
        workspace = HadesSaveWorkspace.open(service,
            source={'rootId': 'main', 'relativePath': 'Profile1.sav'},
            target={'rootId': 'main', 'relativePath': 'Profile2.sav'})
        identifier = save_values.identifier((1,), workspace.baseline_generation)
        detail = workspace.detail(identifier)
        (base / (str(depth) + '.json')).write_text(json.dumps({'ok': True, 'result': detail}))
        fixtures[depth] = (saves, workspace, original, node)

    source = (ROOT / 'Modules/hades/frontend/HadesSaveEditorModel.swift').read_text()
    value_source = source.split('\nenum HadesSaveEditorDomain', 1)[0].replace('import Combine\n', '')
    row_source = source.split('struct HadesSaveEditorRow:', 1)[1].split('\nstruct HadesSaveEditorReview:', 1)[0]
    values_file, main, binary = base / 'HadesSaveValue.swift', base / 'main.swift', base / 'details'
    values_file.write_text(value_source + '\nstruct HadesSaveEditorRow:' + row_source)
    main.write_text(HARNESS)
    # Foundation-only production value and row types also compile in Linux CI.
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [ROOT / 'Sources/Core/Runtime/TrainerJSON.swift',
                                                 ROOT / 'Sources/Core/Input/TrainerJSONNumericInput.swift']),
                 SwiftModule('Hades', [values_file], (SWIFT_CORE_MODULE,))],
        harness_sources=[main], output=binary, flags=(), swiftc=SWIFTC, cwd=ROOT,
    )
    output = subprocess.check_output([str(binary), str(base)], text=True)
    for line in output.splitlines():
        result = json.loads(line)
        saves, workspace, original, node = fixtures[result['depth']]
        unchanged = save_values.from_typed(result['unchanged'])
        assert encode_lua([unchanged]) == encode_lua([node])
        document = HadesSaveDocument.from_bytes(original)
        document.lua_values[1] = unchanged
        assert document.to_bytes() == original
        params = result['request']['params']
        workspace.stage(params['entryId'], params['operation'], params['value'],
                        baseline_generation=params['baselineGeneration'])
        workspace.apply(baseline_generation=workspace.baseline_generation)
        written = HadesSaveDocument.load(saves / 'Profile2.sav')
        cursor = written.lua_values[1]
        for _ in range(result['depth']):
            cursor = cursor.entries()[0][1]
        expected = deep_value(0)
        expected.replace(0, 'edited')
        assert encode_lua([cursor]) == encode_lua([expected])
        assert (saves / 'Profile1.sav').read_bytes() == original
    assert len(output.splitlines()) == len(fixtures)

print('hades_deep_details_swift_edit_native_roundtrip_ok')
