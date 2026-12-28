# Manual native checks

These checks do not run in CI. Run one when you change the code it covers. They use only disposable peers and test data and need no game. All need a Swift toolchain.

| Command | Run it after changing |
| --- | --- |
| `python3 tests/dev/check_bootstrap_pipe.py` | The bootstrap child pipes and their recovery records: cancellation, no replay (Linux and macOS). |
| `python3 Modules/hades/tests/dev/check_owned_handoff.py` | How Hades I hands Connect over between owned peers: recovery journal and child cleanup. On Apple Silicon it includes the Rosetta peer (Linux and macOS). |
| `python3 tests/dev/test_native_binding_generator.py` | `Tools/BindingGenerator`. Compares its output with the Python reference. |
| `python3 tests/dev/test_native_fixture_layout.py` | The Swift fixture layout or its build cache. Compares it with the Python reference. |
