# Mounted production pack parity

[`tests/stage5_pack_parity.py`](../../../stage5_pack_parity.py) opens the built packs in the Core App's real page, each game alone and then all of them in one process. It is not a discovered test: the `packs` job in CI runs it once, on the packs that the job has just built and verified. No Worker is built again for it.

The job passes one `MGT_ARTIFACT_RESULT` line for each pack, as `Tools/prepare_release_artifact.sh` prints it:

```sh
python3 tests/stage5_pack_parity.py --receipts "$receipt_log" \
  --candidate-dir "$RUNNER_TEMP/pack-candidates" --selected "$PACKS_JSON" --verifier "$verifier"
```

Before a page opens, the receipt, source version and revision, ZIP size, checksum file, pack identity and sealed file hashes must agree.

Each game owns `Modules/<id>/tests/pack_parity/<Owner>PackParity.swift` with an `@MainActor enum <Owner>PackParity: MountedPackParityOwner`. The script finds the games by their manifests and writes the list of owners itself, so shared code names no game. Other Swift files in the same folder are compiled with it.

## What belongs where

- Core draws every page, so a behaviour of Core (drafts, stale replies, locks, shortcuts, unknown outcomes, save windows) is tested once with the reference pack: `DeclaredPackJourney.swift` and `PackLifecycleJourney.swift`, run by [`test_pack_root_resolution_macos.py`](../../../test_pack_root_resolution_macos.py), and the shared Save Editor and Save Manager fixtures.
- A game's folder tests what only that game declares or its Worker decides: its inventory of controls, names in both languages, value ranges, narrow layouts and its own save edits, checked against bytes that the test decodes itself.
- Worker, runtime and save-format tests stay with the game and need no page.

The packs run here without a game. Connecting to a real game, Rosetta, downloaded packs and notarization are not covered.
