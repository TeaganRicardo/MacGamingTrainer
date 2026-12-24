# Manual native checks

These opt-in recovery probes preserve independent fixture boundaries retired from routine CI in #1802. They use only disposable peers and test data. They do not add discovered test entrypoints or require a game.

```sh
python3 tests/dev/check_bootstrap_pipe.py
python3 Modules/hades/tests/dev/check_owned_handoff.py
```

- `check_bootstrap_pipe.py`: real child pipes, exact recovery records, cancellation and no replay (Linux/macOS).
- `check_owned_handoff.py`: Hades I Connect across a cooperating owned peer, including the Rosetta peer on Apple Silicon macOS; verifies journal continuity and child cleanup across a changed lifetime (Linux/macOS).

Other manual packaging and CI-report checks are documented in their respective development runbooks.

See [the #2121 fixture disposition](../../docs/reference/core/retired-fixture-disposition-2121.md) for preserved historical cases and coverage gaps.
