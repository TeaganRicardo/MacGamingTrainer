# Mounted production pack parity

[`tests/stage5_pack_parity.py`](../../../stage5_pack_parity.py) opens the built packs in the Core App's real page, each game's full owner journey alone, then all packs in one process for a shared-window isolation check. The combined check edits available detached settings through real native controls and verifies a fresh independent Worker receipt for every pack, including read-only packs; it does not repeat per-game Save, layout or live-peer fixtures. It is not a discovered test: the `packs` job in CI runs it once, on the packs that the job has just built and verified. No Worker is built again for it.

The job passes one `MGT_ARTIFACT_RESULT` line for each pack, as `Tools/prepare_release_artifact.sh` prints it:

```sh
python3 tests/stage5_pack_parity.py --receipts "$receipt_log" \
  --candidate-dir "$RUNNER_TEMP/pack-candidates" --selected "$PACKS_JSON" --verifier "$verifier"
```

Before a page opens, the receipt, source version and revision, ZIP size, checksum file, pack identity and sealed file hashes must agree.

Each game owns `Modules/<id>/tests/pack_parity/<Owner>PackParity.swift` with an `@MainActor enum <Owner>PackParity: MountedPackParityOwner`. The script finds the games by their manifests and writes the list of owners itself, so shared code names no game. Other Swift files in the same folder are compiled with it.

## What belongs where

- Core draws every page, so a behaviour of Core (drafts, stale replies, locks, shortcuts, unknown outcomes, save windows) is tested once with the reference pack: `DeclaredPackJourney.swift` and `PackLifecycleJourney.swift`, run by [`test_pack_root_resolution_macos.py`](../../../test_pack_root_resolution_macos.py), and the shared Save Editor and Save Manager fixtures.
- A game's folder tests what only that game declares or its Worker decides: its inventory of controls, names in both languages, value ranges, narrow layouts, the controls that share a line of its compound editors (`checkEditorLayouts`) and its own save edits, checked against bytes that the test decodes itself.
- Worker, runtime and save-format tests stay with the game and need no page.

The packs run here without a game. Connecting to a real game, Rosetta, downloaded packs and notarization are not covered.

### Last released built-in data upgrade

The additional `upgrade` scope reuses the same compiled Core harness and exact
signed Pack candidates from this job. It does not build Workers again or fetch
an earlier release during CI. It uses its own fresh HOME and checks the old
release's data **before** deliberate preset loads and restores.

Each released module owns its `Modules/<id>/tests/pack_parity/released_v0.6.1.json`
with its exact historical data and expected upgrade behavior. These capture
files together contain byte-exact synthetic data from the four
actual Workers extracted from the official `v0.6.1` build 12 ZIP
(`b3b66c4a63ebda92693b17345a877ed612568bd1`, ZIP SHA-256
`22a11c8009bc5edaea58e5b195f49bac7dbfcefc6efc46179a26d0cc474c46f0`).
All four old Worker signatures were verified with `codesign --verify --strict
--all-architectures` before sending offline requests through the old
`Tools/headless_worker.py` protocol (Host v6 and matching game manifest), in a
private temporary HOME without launching the App or a game. The captured files
are not user saves: each game was given one synthetic save. The old Workers
acknowledged:

- Hades: `set_feature(gameSpeed, 1.75)`, `set_feature(infiniteHealth, true)`,
  `save_profile("Released preset")`, then `set_feature(gameSpeed, 1.25)`.
- Hades II: `set_desired(gameSpeed, 1.75)`, `set_desired(invincibility, true)`,
  `save_profile("Released preset")`, then `set_desired(gameSpeed, 1.25)`.
- Dead Cells: `set_desired(gameSpeed, 2)`, `set_desired(infiniteHealth, true)`,
  `save_profile("Released preset")`.
- Dave: `set_feature(oxygen, true)`, `set_game_speed(1.5)` (no persisted presets
  in that release).
- Each Worker: `core.save.backup(name: "Released backup")`.

All three presets were submitted with the old UI's profile shortcut schema
marker `_layoutVersion: 1` and a non-default Command-F3 chord. The local
`com.gao.macgamingtrainer` preference domain is a separate synthetic plist in
the fixture HOME using the released UI's actual scoped layout versions/key
names and a different non-default chord, Command-X. The mounted harness reads
that copied plist into its normal in-memory UserDefaults adapter rather than
contacting macOS's real preferences service.

The test verifies durable Hades/Hades II settings, Dead Cells' intentionally
session-local detached state, Dave's existing new-trainer reset (the old
settings file remains untouched by startup), each pack's local shortcut,
three actual preset loads including their saved shortcut, and a validated,
byte-exact restore of each old backup while preserving the displaced current
save. Old profile and backup bytes must remain unchanged even after the new
Workers have retired. A selected-Pack job checks only its applicable released
data; a full job checks all four. The generic harness discovers captures in
the selected owners’ existing fixture directories and does not name any game. This is an isolated upgrade-data acceptance,
not a real-game, downloaded/quarantined-App, or Gatekeeper acceptance.
