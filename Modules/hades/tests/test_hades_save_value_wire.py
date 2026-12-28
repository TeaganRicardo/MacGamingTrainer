# mgt-test: both
"""Hades typed wire values and deep v16 details through portable Swift fixtures."""


import json
from pathlib import Path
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
from swift_fixture_layout import portable_linux_flags, portable_save_support_module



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
    # Real Core structured values and actual Worker Lua codec, in the
    # existing Linux/macOS test entry. A static package supplies the native
    # digest dependency and compiles these same production source files.
    write_deep_details(base)
    module = ROOT / "Modules/hades"
    run_offline_xctest(
        "hades_save_value_wire",
        methods=["testWirePrecision", "testDeepDetails"],
        modules=[portable_save_support_module(ROOT)],
        test_sources=[
            module / "worker/HadesSavePack.swift",
            module / "worker/HadesSaveValue.swift",
            module / "worker/HadesSaveValueWire.swift",
            Path(__file__).with_name("fixtures") / "HadesSaveValueTests.swift",
        ],
        inputs={"DIRECTORY": base},
        support_flags=portable_linux_flags(ROOT),
        cwd=ROOT,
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
