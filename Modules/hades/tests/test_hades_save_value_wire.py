# mgt-test: both
"""Hades typed wire values and deep v16 details through portable Swift fixtures."""


import json
from pathlib import Path
import shutil
import struct
import sys
import tempfile
import traceback

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(Path(__file__).parent / "fixtures"))

from hades_save import Entries, RawNumber
from hades_save_deep_details import verify_deep_details, wire, write_deep_details
from offline_xctest import run_offline_xctest
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule

SWIFTC = shutil.which('swiftc')
if not SWIFTC:
    raise SystemExit('swiftc required')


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
    values_file = base / 'HadesSaveValue.swift'
    main = Path(__file__).parent / 'fixtures/HadesSaveValueTests.swift'
    values_file.write_text(value_source + '\nstruct HadesSaveEditorRow:' + row_source)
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
