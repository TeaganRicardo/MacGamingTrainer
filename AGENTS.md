# Working on MacGamingTrainer

## Start here

- Follow the [README](README.md#build) for prerequisites and build commands. Runtime dependencies are module-specific; don't assume every game uses Python or LLDB.
- Use `./build.sh` for the unified App, `./build.sh <game-id>` for a diagnostic App, and `./build.sh --typecheck --all` for a quick Swift typecheck. Stage new source files before building from Git: the build discovers implicit inputs through the index and reads their working-tree contents.
- [Repository map](README.md#repository-guide) · [Module standard](docs/development/game-module-standard.md) · [UI specification](docs/development/hard-ui-specification.md) · [Supported-build runbook](docs/development/supported-game-build-update.md)

## What agents can do

Open issues are the work queue. Agents may develop, review and merge work on open issues, and may open an issue for a demonstrated defect. The owner decides scope for new features, new games, refactors, or new gates, process tests and governance docs. Fix the demonstrated defect at its source. Don't add checks for hypothetical failures.

Build, run tests and launch the App without a separate approval. For owner-authorized local troubleshooting and acceptance, use the normal App data and backed-up saves when needed. Temporary directories, separate bundle IDs and isolated copies are optional. CI continues to use fixtures. Save writes must still follow the recovery rules below.

Launch or attach to a real game only when the owner asks for that run. Agents can collect verification evidence from authorized runs; the owner makes the final call on real-game behavior and rendered UI. Don't bump the version or publish a release without the owner's request.

## Keep ownership clear

Game commands, names, rules, Save fields, tests and evidence belong to the game under `Modules/<id>/`. Shared Host code lives in `Sources/Core/`; shared backend code lives in `Backend/core/`. Core must not import games, and games must not import one another. Move a mechanism to Core when a second game needs it. Keep game-specific evidence in the module and cross-game documentation in `docs/`.

Use the [new-module checklist](docs/development/game-module-standard.md#13-new-module-end-to-end-checklist) and the Reference fixture for a new module. Check the [Host shell and Core component map](docs/development/hard-ui-specification.md#0-host-shell-blueprint-ownership-boundaries--core-component-map) before changing game UI.

Keep product version and build number in `Info.plist`, and change them only in release work. Never reuse or move a tag. Keep supported build identity in `module.json`. Bump a protocol or schema version only for a change to its own contract. Read versions, UUIDs and hashes from their owners rather than duplicating them.

## Keep these guarantees

1. **Do not replay an unknown outcome.** Report a timed-out or lost reply as unknown. Do not retry automatically or allow more writes to that game process until it restarts. Restarting the backend is not enough. Reapply only durable settings, and only after the runtime is verified ready.
2. **Migrate persisted formats.** Test migration from the previous version. Refuse newer versions without overwriting them. Write the new data before removing the old.
3. **Fail closed on an unsupported build.** Use the exact supported identity declared in `module.json`. Follow the supported-build runbook for changes.
4. **Save writes are recoverable.** Every Save Editor apply and restore goes through Core Save: verified pre-write copy, atomic replace, verification, and rollback on failure. Never delete or restore recovery copies automatically. Apply writes the chosen draft even if the slot has changed or the game is running. A hot Apply confirms only the write to disk.
5. **Show observed state.** Don't present a requested change as active until the game reports it. Let fields that round-trip be edited; warn when their meaning is unknown.

## Verify and merge

Test the changed behavior through the narrowest applicable check. Use `bash Tools/run_linux_checks.sh` for portable checks and `bash Tools/run_macos_checks.sh` for macOS checks; both support `--scope <scope>`. Put game tests under their module and shared tests under `tests/`. For manifest or supported-build changes, use `python3 Tools/validate_game_module.py --all` and `python3 Tools/supported_build.py` as applicable.

The required PR checks are `backend-contracts` and `build`. Use [CI scope planning](Tools/ci_scope.py) and the [Linux](.github/workflows/linux-contracts.yml) and [macOS](.github/workflows/build2-macos.yml) workflows as the source of truth for scopes, builds and runner setup. Don't rerun unrelated scopes by hand just because they exist.

Branch from current `main`. Keep one change per PR. Merge only when the exact head passes required checks. Code changes need approval on that head from someone who didn't write the change. Squash-merge pinned to the reviewed head. Report what the real App or game did not verify; don't keep an issue open solely for owner acceptance.

## Before a release

Run these checks for a release, not for every fix:

- Build and launch the release head. At minimum width, check Chinese and English layouts, game switching with pending input, secondary views, and clean quit.
- Upgrade from the previous release with backed-up data. Check profiles, shortcuts and backups.
- For each game, check launch, connect, one setting, IME composition and cancel, profile switching with a draft, one action, and reconnect after restart.
- Apply an edit to a backed-up save and load the result. Check a global hotkey in the background and quit while connected.
