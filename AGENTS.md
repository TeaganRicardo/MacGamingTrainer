# Working on MacGamingTrainer

## Start here

- Follow the [README](README.md#build) for prerequisites and build commands. The shipped Core and packs use Swift/native tooling; Python remains for independent tests and maintenance.
- Use `./build.sh` for the Core App, the [declared pack builder](docs/development/game-pack-workbench.md#try-a-pack) for game artifacts, and `./build.sh --typecheck` for a Core typecheck. Stage new source files before building from Git: the build discovers implicit inputs through the index and reads their working-tree contents.
- [Repository map](README.md#repository-guide) · [Module standard](docs/development/game-module-standard.md) · [UI specification](docs/development/hard-ui-specification.md) · [Supported-build runbook](docs/development/supported-game-build-update.md)

## What agents can do

Open issues are the work queue. Agents may develop, review and merge work on open issues. For a reproduced defect with a clear scope, open a focused PR directly; describe the reproduction and verification there. Use an issue first when the scope or desired behavior is unclear. The owner decides scope for new features, new games, refactors, and new gates, process tests or governance docs. Fix defects at their source rather than adding guards for failures that haven't happened.

Issue #1 is the long-term task index: a map that links long-running tracker issues as sub-issues, grouped by area. Post progress on the tracker itself, or a short comment on #1 when the map should change. One session curates #1's body; other agents comment rather than edit it. Link each new long-running tracker as a sub-issue of #1.

Agents use the local project environment, data and saves directly for development, troubleshooting, smoke tests and acceptance, without asking and without a separate home, bundle ID or cloned data. CI uses fixtures. Save writes go through guarantee 4; while a game build is unverified, use temporary save trees as the [supported-build runbook](docs/development/supported-game-build-update.md) says. Ordinary App and game launches and UI checks need no sign-off. Attaching to inject code into a game process needs the owner's OK and a verified-compatible build.

## Keep ownership clear

Game commands, names, rules, Save fields, tests and evidence belong to the game under `Modules/<id>/`. Shared Host code lives in `Sources/Core/`; shared Swift worker code lives in `Sources/Backend/`. Core must not import games, and games must not import one another. Move a mechanism to Core when a second game needs it. Keep game-specific evidence in the module and cross-game documentation in `docs/`.

Use the [new-module checklist](docs/development/game-module-standard.md#13-new-module-end-to-end-checklist) and the Reference fixture for a new module. Check the [Host shell and Core component map](docs/development/hard-ui-specification.md#0-host-shell-blueprint-ownership-boundaries--core-component-map) before changing game UI.

## Versions

Keep product version and build number in `Info.plist`, and change them only in release work. Never reuse or move a tag. Keep supported build identity in `module.json`. Bump a protocol or schema version only for a change to its own contract. Read versions, UUIDs and hashes from their owners rather than duplicating them. The Host JSONL protocol version and shared public module metadata contract live in [ModuleManifestContract.swift](Sources/Core/Runtime/ModuleManifestContract.swift); build tools compile that same source.

## Keep these guarantees

1. **Do not blindly replay an unconfirmed mutation.** Preserve its original action identity and evidence when a submitted write may have executed; reconcile only with authoritative evidence of that action's outcome. A read failure, a refusal before submission, or a request blocked by an earlier unknown does not create a new unknown write. Keep unaffected operations available whenever their actual owner, compatibility and transport prerequisites permit them. Worker or App replacement neither proves a new game lifetime nor erases uncertainty. Local Disconnect and Quit remain possible; Disable All clears future enable intent and attempts admissible cleanup. Report what is confirmed, unknown, or not sent. See the [outcome and availability contract](docs/development/game-module-standard.md#6-target-identity-connection-modes-stale-replies--unknown-outcomes).
2. **Migrate persisted formats.** Test migration from the previous version. Refuse newer versions without overwriting them. Write the new data before removing the old.
3. **Keep unaffected features available.** A version string mismatch alone must not prevent opening the App, viewing diagnostics or using independently supported features. Keep exact compatibility verification for operations that depend on a particular game image. If compatibility cannot be established, skip only the affected operation and explain why. Follow the supported-build runbook for changes.
4. **Save writes are recoverable.** Every Save Editor apply and restore goes through Core Save: verified pre-write copy, atomic replace, verification, and rollback on failure. Never restore a recovery copy automatically. Never delete one automatically, except that Core Save retention may remove confirmed, unprotected automatic pre-edit copies within its budget. A restore queued to run after the game exits always keeps a copy of the current save first.
5. **Show observed state.** Don't present a requested change as active until the game reports it. Let fields that round-trip be edited; warn when their meaning is unknown.

## Verify and merge

Test the changed behavior through the narrowest applicable check. Use `bash Tools/run_linux_checks.sh` for portable checks and `bash Tools/run_macos_checks.sh` for macOS checks; both support `--scope <scope>`. Put game tests under their module and shared tests under `tests/`. For manifest or supported-build changes, use `bash Tools/validate_game_module.sh --all` and `python3 Tools/supported_build.py` as applicable.

For numeric editing PRs, link the declaration and the scoped [numeric checks](docs/development/game-module-standard.md#11-test-harness--ci-tribal-knowledge), and report what §11 asks for.

The required PR checks are `backend-contracts` and `build`. Use [CI scope planning](Tools/ci_scope.sh) and the [Linux](.github/workflows/linux-contracts.yml) and [macOS](.github/workflows/build2-macos.yml) workflows as the source of truth for scopes, builds and runner setup.

Branch from current `main`. Keep one change per PR. Merge only when the exact head passes required checks. Squash-merge pinned to the checked head. Report what the real App or game did not verify; don't keep an issue open solely for owner acceptance.

## Before a release

Use the [release checklist](docs/development/release-checklist.md).
