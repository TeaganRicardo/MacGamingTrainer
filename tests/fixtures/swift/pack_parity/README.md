# Mounted production pack parity

[`tests/stage5_pack_parity.py`](../../../stage5_pack_parity.py) opens the built packs in the Core App's real page, each game's full owner journey alone, then the selected Pack batch in one process for a shared-window isolation check when it contains at least two Packs. The combined check edits available detached settings through real native controls and verifies a fresh independent Worker receipt for every pack, including read-only packs; it does not repeat per-game Save, layout or live-peer fixtures. It is not a discovered test: the `packs` job in CI runs it once, on the packs that the job has just built and verified. No Worker is built again for it.

## Released Pack compatibility (Core consumer)

Ordinary Core implementation changes also mount a fixed representative set of
real, previously verified published Packs; shared installer/protocol/schema
changes use the entire supported release corpus. This is independent of the
current producer candidates. The same generic co-install journey starts real
released Workers, edits available detached settings through native controls,
checks fresh scoped replies, retains distinct page/Worker identities and
retires every Worker. No current game owner assertion code is compiled.

A pin can set `fourColumnSectionEn760` to the section whose expanded dashboard
must keep four columns in English at 760 points. The same co-install run
measures its first three rows, including the two overflow rows the published
LoP pins originally checked, using the released Pack's controls and
translations. This opt-in keeps adaptive wrapping
available to other dashboards. Each selected tag gets one layout check,
even when it appears in multiple cohorts.

```sh
# CI provides a read-only GH_TOKEN to download the immutable release assets.
python3 tests/stage5_pack_parity.py --compatibility representative --verifier "$verifier"
python3 tests/stage5_pack_parity.py --compatibility all --verifier "$verifier"
```

The [release pins](../../pack_compatibility/releases.json) name the exact
published tag, source commit, versioned inner ZIP, size and independently
recorded SHA-256. The driver checks the remote source tags, release metadata,
ZIP and sidecar bytes before extraction; verifies the sealed manifest/resources
with the current production validator and actual Mach-O signatures; and mounts
those identical bytes without current-source substitution, re-signing, or a
rebuilt Worker. Missing or changed publication data fails the required job.

The initial pins are the five independent 0.7.0-era Pack releases produced at
`08a3592265e31c77092fa8a05056f74409f2fc6e`. Dead Cells, Hades II and Lies of P
form the representative set: resident overlay, Lua/shared speed and staged
save, quit reset, and a Worker without retained-outcome recovery/stopped-only
restore. A representative run does not grow with the number of new modules.
Broad runs mount every pinned release tag, in cohorts of up to ten distinct
game IDs, with shared real released peers between cohorts. Separate supported
versions of the same game remain separate immutable pins and cannot be
co-installed with each other. Current-source declarations and
new/unpublished/changed Pack producers must still pass their own checks.

Add a new pinned Pack tag only after its actual independent publication is
verified. Retain older tags whose protocol/schema remains supported, and keep
representative tags fixed unless their capability coverage changes. Core/all
publication requires every Pack's newest public stable semantic-version tag
to be among the already-tested pins; ordinary CI does not scan mutable release
listings. Do not point them to a mutable latest asset or unverified build.
The native harness is compiled from current Core source once for the selected
corpus; the separate Core App producer/verification job retains signed App
artifact proof. Compatibility does not claim real-game behavior.

The job passes one `MGT_ARTIFACT_RESULT` line for each pack, as `Tools/prepare_release_artifact.sh` prints it:

```sh
python3 tests/stage5_pack_parity.py --receipts "$receipt_log" \
  --candidate-dir "$RUNNER_TEMP/pack-candidates" --selected "$PACKS_JSON" --verifier "$verifier"
```

Before a page opens, the receipt, source version and revision, ZIP size, checksum file, pack identity and sealed file hashes must agree.

Each fresh producer cohort also opens in the actual already-published Core App
from the [Core release pin](../../core_compatibility/release.json), not just a
current-source fixture. Its independently recorded ZIP checksum, source tag,
embedded App identity and native signature must agree. The signed executable
runs in a fresh isolated HOME and admits each unmodified current candidate.
For a candidate requiring only published capabilities, the shipped Core must
write the matching active copy record with `onTrial=false` (only after a
compatible Worker greeting), have its own matching live Worker process, and
receive a successful declared startup refresh. For a candidate explicitly
requiring a newer Core capability, the shipped binary must refuse the exact
first missing required capability from the independently pinned released
Core's source vocabulary, with no trial/active record or live Worker.
Unexpected errors, timeouts or other rejection causes fail. An intentionally
new capability can proceed through current-tree owner tests but must not be
published as a compatible Pack before the compatible Core is shipped.

After every current producer owner journey, the existing driver writes
`reverse-core-admission.json` in the candidate directory. It records exact
current source revision, pinned Core tag/revision/digest, each original inner
ZIP name/digest and either `admitted` or `requires-new-core` with the exact
missing capabilities. No accepted publication ZIP or sidecar is changed.
Publication consumes only the appropriate exact current-Core admission
receipt; refresh the verified Core pin (including its source capability
vocabulary) only after a newer Core is actually released. The fixture retires
only its own process and children.

Each game owns `Modules/<id>/tests/pack_parity/<Owner>PackParity.swift` with an `@MainActor enum <Owner>PackParity: MountedPackParityOwner`. The script finds the games by their manifests and writes the list of owners itself, so shared code names no game. Other Swift files in the same folder are compiled with it.

Whenever a pack opens, current or released, the shared driver checks that its shortcuts follow the declared page and start on Core's own keys in that order. A current pack may not declare an order, so no game's folder repeats one.

Before each current pack’s owner runs, the shared driver also checks its sidebar icon and title, management search in both languages, a fresh diagnostic report and a speed edit through the offline Worker. It restores the original speed and diagnostic report. The released-archive and data-upgrade journeys keep their own contracts.

## What belongs where

- Core draws every page, so a behaviour of Core (drafts, stale replies, locks, shortcuts, unknown outcomes, save windows) is tested once with the reference pack: `DeclaredPackJourney.swift` and `PackLifecycleJourney.swift`, run by [`test_pack_root_resolution_macos.py`](../../../test_pack_root_resolution_macos.py), and the shared Save Editor and Save Manager fixtures.
- A game's folder tests what only that game declares or its Worker decides: its inventory of controls, names in both languages, value ranges, narrow layouts, the controls that share a line of its compound editors (`checkEditorLayouts`) and its own save edits, checked against bytes that the test decodes itself.
- Worker, runtime and save-format tests stay with the game and need no page.

The packs run here without a game. Connecting to a real game, Rosetta gameplay, Finder quarantine/Gatekeeper acceptance and notarization are not covered.

### Last released built-in data upgrade

The producer's additional `upgrade` scope reuses the same compiled Core
harness and exact signed current Pack candidates. Broad released compatibility
also applies these byte-exact historical captures to the pinned prior signed
Pack Workers, using the current Core as consumer. This preserves Core migration
evidence on a Core-only storage/lifecycle change without requiring fresh game
producers. Neither mode rebuilds Workers. Each uses a fresh HOME and checks
old data **before** deliberate preset loads and restores.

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
that copied plist into its in-memory UserDefaults adapter and into the standard
defaults' registration domain, which lives only in the harness process, rather
than contacting macOS's real preferences service.

The test verifies durable Hades/Hades II settings, Dead Cells' intentionally
session-local detached state, Dave's existing new-trainer reset (the old
settings file remains untouched by startup), page defaults instead of each
old local shortcut, whose preference stays as it was, three actual preset loads
including their saved shortcut, and a validated,
byte-exact restore of each old backup while preserving the displaced current
save. Old profile and backup bytes must remain unchanged even after the new
Workers have retired. A selected-Pack job checks only its applicable released
data; a full job checks all four. The generic harness discovers captures in
the selected owners’ existing fixture directories and does not name any game. This is an isolated upgrade-data acceptance,
not a real-game, downloaded/quarantined-App, or Gatekeeper acceptance.
