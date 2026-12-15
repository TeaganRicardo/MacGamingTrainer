"""Stdout errors, file payloads and termination retain their arrival order."""
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from swift_test_compiler import compile_swift_test, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]
WORKER = r'''
import argparse, json, os
from pathlib import Path
p = argparse.ArgumentParser()
p.add_argument('--game')
mode = p.parse_args().game
payload = json.dumps({'id': 'valid', 'payload': 'PRIVATE-内容', 'bytes': 999}, ensure_ascii=False).encode()
valid = payload
if mode == 'file-invalid':
    payload = json.dumps({'id': 'valid', 'payload': 'PRIVATE-' + 'x' * 16_000_000}).encode()
    name = 'payload-' + 'a' * 32 + '.json'
    (Path(os.environ['MGT_JSONL_SESSION_V1']) / name).write_bytes(payload)
    valid = json.dumps({'id': 'valid', 'type': 'mgt.file', 'file': name, 'bytes': len(payload)}).encode()
lines = ([b'invalid', valid] if mode == 'invalid-valid' else
         [valid, valid] if mode == 'valid-valid' else [valid, b'invalid'])
with Path(__file__).with_suffix('.counts').open('a') as counts:
    for line in lines:
        if line == valid:
            print(len(payload), len(line) + 1, file=counts)
if mode == 'file-invalid':
    # A consumed descriptor still declares a length but no longer has a payload.
    lines.append(valid)
os.write(1, b'\n'.join(lines) + b'\n')
'''
HARNESS = r'''
import Foundation

func fail(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }
for seconds in [0, 0.000125, 1.25] {
    BackendOperationProfile.emit("host.units", id: "units", seconds: seconds, log: { print($0) })
}
let process = BackendProcess(executableURL: URL(fileURLWithPath: CommandLine.arguments[1]))
for mode in ["valid-invalid", "invalid-valid", "valid-valid", "file-invalid"] {
    var events: [String] = []
    try process.start(scriptURL: URL(fileURLWithPath: CommandLine.arguments[2]), gameID: mode,
        onMessage: { _ in events.append("valid") },
        onProtocolError: { _ in events.append("error") },
        onStderr: { _ in }, onTermination: { _ in events.append("exit") },
        onProfile: { print($0) })
    let deadline = Date().addingTimeInterval(5)
    while !events.contains("exit") && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    let expected = mode == "invalid-valid" ? ["error", "valid", "exit"] :
        mode == "file-invalid" ? ["valid", "error", "error", "exit"] :
        mode == "valid-valid" ? ["valid", "valid", "exit"] : ["valid", "error", "exit"]
    if events != expected { fail("\(mode) reordered stdout: \(events)") }
}
print("backend_stdout_ordering_ok")
'''
with tempfile.TemporaryDirectory(prefix='mgt-stdout-ordering-') as directory:
    directory = Path(directory)
    worker = directory / 'worker.py'
    main = directory / 'main.swift'
    binary = directory / 'ordering'
    worker.write_text(WORKER)
    main.write_text(HARNESS)
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files.
    compile_swift_test(
        modules=[portable_runtime_core_module(ROOT)],
        harness_sources=[main], output=binary, flags=(), swiftc=shutil.which('swiftc'), cwd=ROOT,
    )
    for enabled in ('0', '1'):
        counts = worker.with_suffix('.counts')
        counts.write_text('')
        output = subprocess.check_output(
            [str(binary), shutil.which('python3'), str(worker)], timeout=25, text=True,
            env=dict(os.environ, MGT_PROFILE_OPERATIONS=enabled),
        )
        assert 'PRIVATE-' not in output and 'payload-' not in output
        rows = [json.loads(line.removeprefix('OperationProfile ')) for line in output.splitlines()
                if line.startswith('OperationProfile ')]
        if enabled == '0':
            assert not rows
            continue
        assert [r.get('elapsed_ms') for r in rows if r['phase'] == 'host.units'] == [0, 0.125, 1250]
        assert all(r['schema'] == 2 and 'seconds' not in r for r in rows)
        expected = [tuple(map(int, line.split())) for line in counts.read_text().splitlines()]
        assert len(expected) == 5 and expected[-1][0] > 16_000_000 > expected[-1][1]
        decoded = [row for row in rows if row['phase'] == 'host.payload_decode']
        assert [(r['payload_bytes'], r['reply_bytes']) for r in decoded] == expected
    print('backend_stdout_ordering_ok')
