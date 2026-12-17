# Offline Reference worker

From a clean checkout, run `python3 tests/reference_worker_contract.py`. It builds and launches the actual Swift worker with the Reference template installed in a disposable project. Only the temporary copy receives fault probes. The product still uses its existing backend.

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
| `reference_worker_contract.py` | Hello, observation, mutation, duplicate and conflicting IDs, malformed and framed controls, explicit null, profile persistence, killed worker and unknown receipt after restart | Python/Swift Host pipe and session parity, real Host cleanup, cross-worker Save editing |
| `test_swift_backend_state.py` | Synthetic identity changes, lost receipt, durable settings, real file locking, quarantine races, opaque profiles | Kernel start time and executable path |
| `test_swift_backend_save.py` | Staging, snapshots, metadata, atomic exchange, rollback, interrupted transactions, recovery evidence | Finder tags and Darwin file flags |

`bash Tools/run_linux_checks.sh --scope core` runs the Reference probe through the developer worker test, with one shared optimized build; so does the macOS Core lane. The standalone probe is for explicit use, including the macOS pilot, and is not separately discovered. Both Core lanes still discover the regular Save and state entries. Shared backend sources select all scopes; a module worker edit selects only that module. The clean worker and direct probes rebuild from source rather than restoring executables from the Host test-module cache.

Only the Reference template supplies a stopped synthetic target on Linux. Real process discovery fails closed there. macOS retains the kernel probes, native mailbox, LLDB, signing and App lifecycle tests; offline results do not establish live-game behavior.

## Rebuild one development worker

After creating `$work` above, edit its copy of the adapter and repeat:

```sh
python3 "$work/Tools/build_swift_worker.py" reference_fixture --development --output "$work/DevWorker"
```

Pass that stable output path to an offline runner. For an installed source module, use the checkout's builder and its module ID instead. In Git, stage new and removed sources so both builds see the same inputs. Omit `--development` for the usual clean optimized build. Neither mode builds the Host or switches a running session.

The development path keeps Swift's dependency graph and per-file objects under `.build/swift-worker/<id>/` in this checkout. The JSON report names the executed compile jobs, whether the builder linked, and the published path. An unchanged build skips both compilation and linking. A module body edit can rebuild one file; shared interfaces invalidate their callers. Manifest and command changes feed the same generated binding as the optimized build. Source-list, toolchain, SDK, native-header or build-configuration changes start cold. Use `--development --clean` to force this. A failed compile or link leaves the previous executable in place.

Run `python3 tests/test_swift_worker_development.py --benchmark` for 20 warm edits with real Reference readbacks. Timings start at builder entry, include input generation, and end at compile completion or atomic executable publication; they exclude Python startup and worker execution. The clean optimized CLI run is timed separately. Compare on the same machine, not against a CI timeout.

### Replace the selected worker in a development Host

On macOS, build the disposable checkout with `bash build.sh --development-worker reference_fixture`.
Only this opt-in build gets a **Development** menu; the App goes under `.build/development-host`,
not `dist`. Follow the isolated App smoke procedure in `AGENTS.md` (including a throwaway
bundle identity). Start that copy's executable from a shell with the repository Python
and Swift on `PATH` and `MGT_DEVELOPMENT_CHECKOUT` set to the absolute path of the trusted
checkout. The initial backend is unchanged. Edit that checkout's worker, then choose
**Rebuild Selected Worker**. This is a development tool, not a product backend switch.

Building and the private compatibility check leave the selected session usable. If a
request or tool window is active, finish it and try again. After handoff the module
refreshes normally; **Return to Last Working Worker** restores the previous executable
even when the candidate cannot start. Each build keeps its own manifest, backend
JSON and declared JSON resources, so editing the checkout cannot change a retained
worker's launch inputs. Neither action retries an unknown write or
clears the target restart requirement.

For a repeatable, windowless run: `python3 tests/test_development_worker_restart.py`.
`worker_restart` reports seconds for four idle replacements (one adapter edit, then
three unchanged builds with fresh output paths). Build includes the Python driver
and link; preflight includes the disposable hello and exit. Handoff ends when the old
worker exits, hello ends at the new worker's validated receipt, and ready measures
the subsequent synthetic connect and observation. None measures a rendered frame.

## Standard controls

Start with the existing cheat catalog, not another list of controls.

| Owner | What to change |
| --- | --- |
| `backend/cheats.py` | Stable control and shortcut IDs, label key, action and its parameter, initial value and closed integer bounds. Keep aliases here. Label text comes from both manifest-declared module translation tables. |
| `backend/command_contract.py` | Own the command and its budget, trust and offline policy. Pass only ordinary integer values and Boolean toggles to `command_metadata(..., standard_controls=...)`. The existing manifest selects this projection for both builds. |
| `frontend/ReferenceFixtureCheats.swift` and Views | Choose icons, grouping and the shared metric or toggle renderer. Use the generated label, ID, payload and bounds for the row, search, shortcut and send path. Preset choices remain explicit module policy. |
| Model and adapters | Keep admission, pending intent, observed state and persistence explicit. Gold is not a profile setting and has no visible value before connection. The toggle keeps profile key `enabled` and shortcut `toggleFeature`; Disable All always turns it off, regardless of its initial value. |

Edit `GOLD_BOUNDS` or a catalog default once. With the disposable module installed as above, regenerate the Host file and rebuild the worker:

```sh
python3 "$work/Tools/generate_module_commands.py" reference_fixture "$work/Modules/reference_fixture/frontend/Generated/ReferenceFixtureCommand.generated.swift"
python3 "$work/Tools/build_swift_worker.py" reference_fixture --development --output "$work/DevWorker"
```

Copy the generated Host file back with the template change. The worker compiles its own binding and never runs Python to get it. Custom pickers, special validation and one-shot commands stay outside this projection. Run `python3 tests/test_standard_controls.py` for a changed-range/default comparison and `python3 tests/test_reference_fixture_session_integration.py` on macOS for pending and observed controls. The Dead Cells module's `test_deadcells_standard_controls.py` feeds generated requests into its actual preference adapter without changing the product worker.
