# Working on MacGamingTrainer

## Start here

- Follow the [README](README.md#build) for prerequisites and build commands. The shipped Apps use Swift workers and Direct; Python is used by build and test tooling, not the App runtime.
- Use `./build.sh` for the unified App, `./build.sh <game-id>` for a diagnostic App, and `./build.sh --typecheck --all` for a quick Swift typecheck. Stage new source files before building from Git: the build discovers implicit inputs through the index and reads their working-tree contents.
- [Repository map](README.md#repository-guide) · [Module standard](docs/development/game-module-standard.md) · [UI specification](docs/development/hard-ui-specification.md) · [Supported-build runbook](docs/development/supported-game-build-update.md)

## What agents can do

Open issues are the work queue. Agents may develop, review and merge work on open issues. For a reproduced defect with a clear scope, open a focused PR directly; describe the reproduction and verification there. Use an issue first when the scope or desired behavior is unclear. The owner decides scope for new features, new games, refactors, and new gates, process tests or governance docs. Fix defects at their source; don't add checks for hypothetical failures.

Issue #1 is the long-term task index: a map that links long-running tracker issues as sub-issues, grouped by area; open issues remain the work queue. Post progress on the tracker itself, or a short comment on #1 when the map should change. One session curates #1's body; other agents comment rather than edit it. Link each new long-running tracker as a sub-issue of #1.

Use the local project environment directly for development, troubleshooting, smoke tests and acceptance. Treat local MacGamingTrainer data and saves as backed-up test data: agents may read and modify them without separate permission for ordinary project work. Smoke tests do not require a temporary home, separate bundle ID or cloned data. CI continues to use fixtures. Save writes still follow the recovery rules below.

Ordinary App and game launches and UI checks do not need separate sign-off. Attaching to inject code into a game process is not part of unattended smoke testing and requires explicit authorization and verified compatibility.

## Keep ownership clear

Game commands, names, rules, Save fields, tests and evidence belong to the game under `Modules/<id>/`. Shared Host code lives in `Sources/Core/`; shared Swift worker code lives in `Sources/Backend/`. Core must not import games, and games must not import one another. Move a mechanism to Core when a second game needs it. Keep game-specific evidence in the module and cross-game documentation in `docs/`.

Use the [new-module checklist](docs/development/game-module-standard.md#13-new-module-end-to-end-checklist) and the Reference fixture for a new module. Check the [Host shell and Core component map](docs/development/hard-ui-specification.md#0-host-shell-blueprint-ownership-boundaries--core-component-map) before changing game UI.

Keep product version and build number in `Info.plist`, and change them only in release work. Never reuse or move a tag. Keep supported build identity in `module.json`. Bump a protocol or schema version only for a change to its own contract. Read versions, UUIDs and hashes from their owners rather than duplicating them.

## Keep these guarantees

1. **Do not replay an unknown outcome.** Report a timed-out or lost reply as unknown. Do not retry automatically or allow more writes to that game process until it restarts. Restarting the backend is not enough. Reapply only durable settings, and only after the runtime is verified ready.
2. **Migrate persisted formats.** Test migration from the previous version. Refuse newer versions without overwriting them. Write the new data before removing the old.
3. **Keep unaffected features available.** A version string mismatch alone must not prevent opening the App, viewing diagnostics or using independently supported features. Keep exact compatibility verification for operations that depend on a particular game image. If compatibility cannot be established, skip only the affected operation and explain why. Follow the supported-build runbook for changes.
4. **Save writes are recoverable.** Every Save Editor apply and restore goes through Core Save: verified pre-write copy, atomic replace, verification, and rollback on failure. Never delete or restore recovery copies automatically. Apply writes the chosen draft even if the slot has changed or the game is running. A hot Apply confirms only the write to disk.
5. **Show observed state.** Don't present a requested change as active until the game reports it. Let fields that round-trip be edited; warn when their meaning is unknown.

## Verify and merge

Test the changed behavior through the narrowest applicable check. Use `bash Tools/run_linux_checks.sh` for portable checks and `bash Tools/run_macos_checks.sh` for macOS checks; both support `--scope <scope>`. Put game tests under their module and shared tests under `tests/`. For manifest or supported-build changes, use `python3 Tools/validate_game_module.py --all` and `python3 Tools/supported_build.py` as applicable.

For numeric editing PRs, link the declaration and the scoped [numeric checks](docs/development/game-module-standard.md#11-test-harness--ci-tribal-knowledge). Report exact encoded values, native versus zero, and any macOS or effective-property checks not run. Custom editors need independent inventory and boundary evidence.

The required PR checks are `backend-contracts` and `build`. Use [CI scope planning](Tools/ci_scope.py) and the [Linux](.github/workflows/linux-contracts.yml) and [macOS](.github/workflows/build2-macos.yml) workflows as the source of truth for scopes, builds and runner setup. Don't rerun unrelated scopes by hand just because they exist.

Branch from current `main`. Keep one change per PR. Merge only when the exact head passes required checks. Independent code review is recommended for changes with substantial behavioral or architectural risk, not required for every PR. Squash-merge pinned to the checked head. Report what the real App or game did not verify; don't keep an issue open solely for owner acceptance.

## Before a release

Use the [release checklist](docs/development/release-checklist.md). It is not a prerequisite for routine fixes.
