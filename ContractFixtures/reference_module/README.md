# Swift Reference module

Start here for a new game module: `module.json` declares a Swift worker, `commands.json`
owns the command contract, `frontend/` owns the Host UI and `worker/` owns the
offline synthetic target and Save implementation. `native/CommandMailbox.c` is a
separate synthetic mailbox fixture; the Reference worker does not attach to a
game. No Python adapter, LLDB, or Xcode runtime is part of this template.

Use a Swift 6 toolchain on PATH. Repository Python is needed for the sample project setup and offline scenario drivers, not for either Worker build. On Linux, also
install OpenSSL development headers (Ubuntu/Debian: `libssl-dev`) and use a
filesystem that supports atomic exchange and no-replace. No game or profile
setup is needed for the portable cases.

```sh
work=$(mktemp -d)
PYTHONPATH=tests python3 -c 'import sys; from pathlib import Path; from reference_module_project import create_swift_project; create_swift_project(Path(sys.argv[1]))' "$work"
bash "$work/Tools/build_swift_worker.sh" reference_fixture --output "$work/Worker"
python3 Tools/run_backend.py --implementation swift --worker "$work/Worker" --scenario reference-smoke
python3 Tools/run_backend.py --implementation swift --worker "$work/Worker" --scenario reference-save
```

Both scenarios run a real Swift worker in a private temporary home. For CI, use
`bash Tools/run_linux_checks.sh --scope core` or
`bash Tools/run_macos_checks.sh --scope core`. The Reference Host and Save
fixtures launch independent Swift workers to check restart and recovery.

## Rebuild one development worker

After creating `$work` above, edit its copy of the adapter and repeat:

```sh
bash "$work/Tools/build_swift_worker.sh" reference_fixture --development --output "$work/DevWorker"
```

Pass that stable output path to an offline runner. For an installed source module, use the checkout's builder and its module ID instead. In Git, stage new and removed sources so both builds see the same inputs. Omit `--development` for the optimized build. A module-only export builds directly; a full checkout reuses its SwiftPM Worker build directory unless you pass `--direct`. Neither mode builds the Host or switches a running session.

The development path keeps Swift's dependency graph and per-file objects under `.build/swift-worker/<id>/` in this checkout. The JSON report names the executed compile jobs, whether the builder linked, and the published path. An unchanged build skips both compilation and linking. A module body edit can rebuild one file; shared interfaces invalidate their callers. Manifest and command changes feed the same generated binding as the optimized build. Source-list, toolchain, SDK, native-header or build-configuration changes start cold. Use `--development --clean` to force this. A failed compile or link leaves the previous executable in place.

Run `python3 tests/swift_worker_development_fixture.py --benchmark` for 20 warm edits with real Reference readbacks. Native timing fields start at builder entry, include input generation, and end at compile completion or atomic executable publication; the separately reported CLI wall time includes the cached tool bootstrap. Neither includes worker execution. The clean optimized CLI run is timed separately. Compare on the same machine, not against a CI timeout.

### Replace the selected worker in a development Host

On macOS, build the disposable checkout with `bash build.sh --development-worker reference_fixture`.
Only this opt-in build gets a **Development** menu; the App goes under `.build/development-host`,
not `dist`. Follow [the App smoke guidance](../../AGENTS.md) when verifying this development build. Start its
executable from a shell with Swift on `PATH` and `MGT_DEVELOPMENT_CHECKOUT` set to the absolute path of the trusted
checkout. The initial backend is unchanged. Edit that checkout's worker, then choose
**Rebuild Selected Worker**. This is a development tool, not a product backend switch.

Building and the private compatibility check leave the selected session usable. If a
request or tool window is active, finish it and try again. After handoff the module
refreshes normally; **Return to Last Working Worker** restores the previous executable
even when the candidate cannot start. Each build keeps its own manifest and
declared runtime resources, so editing the checkout cannot change a retained
worker's launch inputs. Neither action retries an unknown write or
clears the target restart requirement.

## Standard controls

Edit the existing control rows in `commands.json`.

| Owner | What to change |
| --- | --- |
| `commands.json` | Own the command, timeout, and admission declarations. The Reference manifest names this passive input. Both Swift builders read it. |
| `frontend/ReferenceFixtureCheats.swift` and Views | Choose icons, grouping and the shared metric or toggle renderer. Use the generated label, ID, payload and bounds for the row, search, shortcut and send path. Preset choices remain explicit module policy. |
| Model and adapters | Keep admission, pending intent, observed state and persistence explicit. Gold is not a profile setting and has no visible value before connection. The toggle keeps profile key `enabled` and shortcut `toggleFeature`; Disable All always turns it off, regardless of its initial value. |

Record authored multiplier cards and rows under `commandContract.sharedNumericEditorInventory` in `module.json`, even when they reuse a generated field. The [module standard](../../docs/development/game-module-standard.md#11-test-harness--ci-tribal-knowledge) explains the independent portable and native fixtures. Run `bash Tools/generate_module_commands.sh --check --scope core --require-portable-numeric --portable-plan <(bash Tools/test_platform.sh linux --scope core)` to check Reference from the full repository.

After editing a control in `commands.json`, regenerate the Host file and rebuild the worker:

```sh
bash "$work/Tools/generate_module_commands.sh" reference_fixture "$work/Modules/reference_fixture/frontend/Generated/ReferenceFixtureCommand.generated.swift"
bash "$work/Tools/build_swift_worker.sh" reference_fixture --development --output "$work/DevWorker"
```

Copy the generated Host file back with the template change. The worker compiles its own binding and never runs Python to get it. Custom pickers, special validation and one-shot commands stay outside this projection. Run `python3 tests/test_reference_fixture_session_integration.py` on macOS for pending and observed controls.


### Editable numeric values

`commands.json` declares Gold (`Int` count), Sample Scale (`Double` factor)
and Sample Chance (`Double` absolute percent). Gold has no percent conversion.
The generated Host `percentField` formats and parses the two ratio editors.
Typing 150% in Sample Scale produces 1.5 at the typed boundary and reads back
150%. Sample Chance accepts 0% as an explicit chance and rejects 150%. The
offline Save speed example uses structured row metadata, so an untouched raw
value remains a factor even when the editable row displays a percent.

The generated setter uses the same unit for the typed command and the Profile.
Declare both in `unit` and `storageUnit`. A module with a different storage unit
owns that conversion. Use `integer` or `roundTrip` precision, reject off-step
values before conversion and keep lock commands separate from these setters.
The `clear` policy either resets a blank edit to its declared neutral value or
rejects it. A missing Profile value loads the module default. An explicit 0%
probability survives a Profile round trip. For paired controls, the value's
`toggleId` and the toggle's `valueId` must refer to one another.

Run `python3 tests/test_core_percent_fields.py` for conversion examples,
`python3 tests/test_reference_swift_worker.py` for Profile persistence and
`python3 tests/test_reference_save_percent.py` for a disposable Save round trip.

For a new standard field, start from the matching `numeric` control declaration,
choose the real basis and encoded unit, and leave the existing encoding unchanged.
A new module runs the same scope check even before it is listed in `app.json`.

- `bash Tools/generate_module_commands.sh --check --scope core` for the template.
- `bash Tools/generate_module_commands.sh --check --scope <id>` for the new
  standalone module, after regenerating its Host binding.
- Add a portable expected-value fixture and a macOS model/UI journey to the
  selected scope. For custom editors, enumerate editable IDs independently
  from the presentation and command or Save provider. Compare both sides,
  then verify exact stored values, rejected inputs and no-op reads. New
  fields do not inherit a legacy exception. See
  [module standard §§5 and 11](../../docs/development/game-module-standard.md).

## Application-owned mailbox receipt observation

Run `python3 tests/test_owned_mailbox_receipts.py` on Linux or macOS to compile the
portable C owner and query it through the Swift recovery journal. Keep the C
owner alive across client instances; an evicted or missing receipt is unknown,
not proof of non-execution. Native completion, a classified refusal, and an
atomic pre-claim cancellation are distinct results, keyed by lease generation,
sequence and exact request ID bytes, and by the owner’s verified PID and start
token. The query neither acknowledges nor submits
commands, and the journal observation neither changes disk state nor clears its
existing fence. This opt-in test does not add a rendezvous opcode, connect to a
game, or enable recovery for a shipped adapter.
