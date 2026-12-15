# Offline rollback to the published Hades II worker

[#1509](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1509) remains open. This check compares two packaged workers, not the unified UI, live game recovery, performance, or a clean-Mac installation.

**Switching the app alone does not roll back Hades II preferences or profiles.** The [published v0.5.1](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.5.1) (`808ca4a4`) reads the shared root. The [CI candidate](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934) (`bb2fbf5a`) moves Hades II data to the `hades2/` subdirectory and leaves a relocation marker as the root `desired-state.json`. The older worker lists no profiles after that move and refuses preference writes: the marker is schema 15, and it reads up to schema 11. Copying a new profile into the old search path does not help: the candidate writes profile/desired schemas 7/14, and v0.5.1 supports 6/11.

The Swift migration now preserves the legacy pair before replacing the root preference with a marker or moving profiles. The verified copy lives under `legacy-hades2-settings/v0.5.1/` in the shared root. Its manifest records absent inputs and digests for every retained file. A retry reuses the first verified copy; a backup failure leaves the originals in place and blocks this migration. A mixed set that contains old-format data alongside incompatible files is preserved separately under `legacy-hades2-settings/unverified-mixed-source/`; it is not a v0.5.1 restore pair and must not be restored as one. Migration does not reconstruct an old-format backup after an earlier upgrade has already relocated the originals.

## Verified between-session procedure

Use `~/Library/Application Support/MacGamingTrainer/` as the root below. Stop the Trainer before each switch and use verified working copies, not the only backup.

1. **Before upgrading from v0.5.1:** If the candidate does not have automatic preservation, back up the root `desired-state.json` and the whole root `profiles/` directory outside the active data tree. Record any missing item. **Without a verified pre-upgrade backup, this procedure cannot recreate the original old-format data.** Do not turn the marker into a preference file by editing it or attempt to downgrade the candidate files in place.
2. **Before launching v0.5.1 again:** Preserve the current root relocation marker and any current root profile directory intact in a separate location. Restore working copies of the old pair into the root, not over either backup, and leave previously absent items absent. Keep the candidate's `hades2/desired-state.json` and `hades2/profiles/` in place and unmodified.
3. **Before returning to the candidate:** Set aside the old worker's current root pair together. Put the candidate's original root marker and any previously present root profile directory back exactly as they were. The candidate reads its own data in `hades2/`; profiles created during rollback are not merged back automatically.

Do not swap the entire root or `hades2/` directory. Do not delete or restore game saves, Save snapshots, or `hades2/runtime-recovery.json` for an app rollback. Changing versions does not resolve an unknown receipt or authorize replay.

## Evidence

Both downloads matched GitHub's SHA-256 digests and both ad-hoc signatures passed strict deep verification after extraction. On Apple Silicon macOS 27.0.1, the packaged Python and Swift workers ran sequentially with disposable homes through the JSONL file channel. The two cases used a checkpoint and a normal slot, and started with unknown and confirmed recovery records, respectively. No game, debugger, or live connection was started.

| Step | Observed result |
| --- | --- |
| Launch the candidate after v0.5.1 | The old preset loaded with its original shortcut. After the preference was flipped, loading the preset restored the old value. |
| Relaunch v0.5.1 without restoring the root pair | The preset list was empty. Both preset loads reported `hades2.error.profileNotFound`. Preference edits failed with `unsupported_schema` and left the marker unchanged. In a separate home, putting the new preset in the old directory still failed with `unsupported_schema`. |
| Restore the old root pair, then return with the candidate's root marker | v0.5.1 loaded the old preset and created another. The candidate then loaded its own preset and different shortcut, not the preset created during rollback. |
| Open the Save Editor in each version | Both selected the same checkpoint or normal slot and returned the same source SHA-256. The save files remained byte-identical. |
| Inspect the recovery record | The record stayed byte-identical throughout. The candidate's offline preference reply reported `restart_required` with the original request ID and outcome. This does not show that v0.5.1 can enforce the newer receipt semantics. |

There were 76 requests across 12 disposable worker lifetimes, including eight expected refusals. No Save writes were exercised.
