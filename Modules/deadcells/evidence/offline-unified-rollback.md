# Dead Cells offline isolation in a unified Swift package

This extends the [single-module rollback proof](offline-worker-rollback.md)
for [#1517](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1517).
One Host fixture used all three real Swift helpers from a fresh extraction
of the same signed unified ZIP. Only Dead Cells was restarted and then
returned to its prior Python worker. Hades and Hades II stayed active in the
Host fixture. This is offline evidence, not a shipping cutover.

## Exact artifacts

- **Candidate:** `e29a95556b2b164e86c7930cbb5444313c794369`
  ([#1714](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1714)), with
  only `buildRequirements.swiftWorker: true` added to the Dead Cells manifest
  in a disposable checkout. Built with `./build.sh --swift-worker deadcells --all`
  on arm64 macOS 27.0.1, Xcode 27.2. No product manifest change is proposed.
- The candidate ZIP was 10,148,019 bytes; SHA-256
  `082f9e92518bbba16ec0ba5b4cdf2a115e2aa375ad07885b685af3744320ab2f`.
  The ad-hoc Host CDHash was `faa16139c88043f1cb69b0e52f726ccb0b8f086d`.
  The standard archive verifier passed and each extracted helper answered
  `hello` and shut down. A second fresh extraction into a path with spaces
  and Chinese characters passed `codesign --verify --deep --strict` and
  supplied all helpers for the Host journey.
- There was no bundled Python runtime, `.py` or `.pyc`. The only files under
  `Resources/Backend` were the shared Time Warp dylib and its license.
- **Rollback:** the prior [unified CI artifact 16908807934](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934)
  at `bb2fbf5ad66ffd6b430f9e183e3a840b8bea1af0`. Its outer SHA-256 was
  `86f96afd192fcd0bcce67398842fe09e05c2776ab5628885092869f762252f66`.
  The inner App ZIP SHA-256 was
  `2f6dadd185d4a69510d92fb157c104683bdb2d0841c9af40971192f8e07d1502`.
  A fresh extraction passed the same strict signature check. This is a
  prior CI package with Dead Cells, not the public v0.5.1 release.

## Observed journey

The fixture compiled the production `TrainerBackendSession` with the
manifest-generated descriptors. Only the offline commands below were
sent. Worker processes ran with a disposable home, network denied and
execution limited to the fixture and named helpers. The App UI and
installed games were not launched.

| Step | Outcome |
| --- | --- |
| Seed and co-load | The prior Dead Cells worker saved `Same Profile` at speed 1.75 and shut down. One Swift Host then overlapped three handshakes and checked each reply's game ID. Hades I and II opened different physical saves both called `Profile1.sav`, matched their source hashes, and saved their own `Same Profile`. |
| Edit in Swift | Dead Cells loaded the prior profile, saved speed 2.25 with a shortcut, wrote Gold 875 → 321 to both copies in the chosen Steam checkpoint, and preserved the same-basename local slot. Workshop doubled `2^63 + 1` and produced the exact expected PAK without changing the source. |
| Restart only Dead Cells | The new Dead Cells Swift worker reported the fresh default speed before reopening its profile and checkpoint. The two sibling Host lifecycle IDs did not change. Both sibling save files and both profile files matched the bytes captured before Dead Cells made any changes. |
| Roll back between sessions | After stopping the restarted Swift worker, the prior package's Python worker reopened the updated profile and shortcut, read Gold 321, and opened the Swift-created pre-edit snapshot with the original SHA-256 and no default write target. Dead Cells had one writer at a time. Hades I and II still listed their profiles in the original Host sessions; their lifecycle IDs, save bytes, and profile bytes stayed the same. |

**25 Swift receipts and 9 Python receipts** passed. To repeat, use the
[existing signed-package rollback inputs](offline-worker-rollback.md),
seed the siblings with `hades_save.build_save(43)` and
`hades2_save.document(71, "hades2-only")` in their separate save roots, and
start three `TrainerBackendSession` instances with the extracted candidate's
`Contents` and generated descriptors. Do not start the prior Dead Cells
worker until the candidate's Dead Cells session has stopped. Keep both
sibling sessions open for the final lifecycle and byte comparisons.

This does not demonstrate recovery from a pending live receipt, Direct
parity, operation on a Mac without full Xcode, gameplay timing or rendered
App behavior. It does not satisfy all of #1517 or authorize switching the
default worker.
