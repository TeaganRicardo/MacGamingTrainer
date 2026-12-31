# Working on MacGamingTrainer

Start on current `main`. [Build Core](README.md#build) with `./build.sh`; [build a pack](docs/development/game-pack-workbench.md#try-a-pack) separately. Stage new source and test files: discovery reads the Git index. Use the [development index](docs/development/README.md) to find the contract for the change.

## What agents can do

Develop, review and merge within the requested scope. Fix a reproduced defect at its source in a focused PR; use an issue to resolve unclear scope. An agreed feature or refactor needs no further sign-off unless the intended outcome changes. Link long-running trackers under #1, post progress on the tracker, and suggest index edits in comments to its curator.

Ordinary local development, App/game launches and UI checks can use project data; CI uses fixtures. For unverified builds use [temporary save trees](docs/development/supported-game-build-update.md). Live injection requires authorization and a verified compatible build.

## Ownership and versions

Core owns presentation and shared product policy; Backend owns shared Worker mechanisms. Modules own game declarations, rules, readings, texts, saves, tests and evidence. Choose by responsibility, not number of adopters. Shared code neither names nor imports a game; modules never import each other.

`Info.plist` versions change only for releases; tags are immutable. Read supported identity from `module.json` and shared versions from [their contract](Sources/Core/Runtime/ModuleManifestContract.swift). Bump each schema or protocol only for its own contract.

## Keep these guarantees

1. **Unconfirmed writes:** a submitted write whose result was lost stays unknown; never replay it. Only [matching evidence](docs/development/game-module-standard.md#unknown-outcomes) settles it; restarting proves nothing. Separate unknown, refused, unread and unsent outcomes. Keep unaffected work and local release available.
2. **Migration:** test the previous version. Refuse newer formats intact; commit new data before removing old.
3. **Compatibility:** check the identity an operation needs. Refuse only that operation; keep diagnostics and independent features available.
4. **Save recovery:** Core Save verifies a pre-write copy, replaces atomically, verifies and rolls back on failure. Never restore a recovery copy automatically. Only [eligible pre-edit copies](docs/reference/core/automatic-backup-retention.md) may expire. Before a deferred restore, copy the current save.
5. **Observed state:** never show intent as live confirmation. Keep round-trippable fields editable; warn about unknown meanings.

## Verify and merge

Use the [narrowest applicable checks](docs/development/ci-occupancy.md). Squash one change per PR, pinned to the exact head that passed `backend-contracts` and `build`. No AI `Co-authored-by:` trailers. Report what the App or game did not verify; owner acceptance alone is not a merge gate.
