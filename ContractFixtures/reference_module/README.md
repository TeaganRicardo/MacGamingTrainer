# Offline Reference worker

From a clean checkout, run `python3 tests/test_reference_swift_worker.py`. It builds and launches the actual Swift worker with the Reference template installed in a disposable project. Only the temporary copy receives fault probes. The product still uses its existing backend.

Use the repository Python and a Swift 6 toolchain on PATH. Linux also needs OpenSSL development headers and glibc with `renameat2` (on Ubuntu/Debian install `libssl-dev`), plus a filesystem that supports atomic exchange and no-replace. No AppKit, Xcode, game, or profile setup is needed on Linux.

To keep a clean, uninstrumented executable for another offline fixture:

```sh
work=$(mktemp -d)
PYTHONPATH=tests python3 -c 'import sys; from pathlib import Path; from reference_module_project import create_project; create_project(Path(sys.argv[1]))' "$work"
python3 "$work/Tools/build_swift_worker.py" reference_fixture --output "$work/Worker"
```

Use `$work/Modules/reference_fixture/module.json` and a new private home and session for the worker. Never pass a real profile or save directory.

| Run with `python3 tests/` | Both Linux and macOS | macOS only |
| --- | --- | --- |
| `test_reference_swift_worker.py` | Hello, observation, mutation, duplicate and conflicting IDs, malformed and framed controls, explicit null, profile persistence, killed worker and unknown receipt after restart | Python/Swift Host pipe and session parity, real Host cleanup, cross-worker Save editing |
| `test_swift_backend_state.py` | Synthetic identity changes, lost receipt, durable settings, real file locking, quarantine races, opaque profiles | Kernel start time and executable path |
| `test_swift_backend_save.py` | Staging, snapshots, metadata, atomic exchange, rollback, interrupted transactions, recovery evidence | Finder tags and Darwin file flags |

`bash Tools/run_linux_checks.sh --scope core` includes all three; so does the macOS core lane. Both use the standard scoped test discovery. Shared backend sources select all scopes; a module worker edit selects only that module. The clean worker and direct probes rebuild from source rather than restoring executables from the Host test-module cache.

Only the Reference template supplies a stopped synthetic target on Linux. Real process discovery fails closed there. macOS retains the kernel probes, native mailbox, LLDB, signing and App lifecycle tests; offline results do not establish live-game behavior.
