# Hades II: Recover a damaged slot

The Swift save worker exposes slot recovery separately from Apply and
whole-snapshot Restore. It does not require an editor workspace or make a
damaged slot readable as a source. It never writes through on Open.

Inventory adds `sourceIssues` with file identity and localized presentation
for unreadable files (or a missing active profile named by the marker).
`recoveryTargets` contains only present, eligible live slots, even in backup
mode. The ordinary `sources`, `targets`, and `defaultSource` behavior is
unchanged; listing or selecting a slot does not write it.

1. `save_editor_preview_recovery` requires explicit `source` and `target`
   selections, each a `{rootId, relativePath}` pair. Omit `snapshotId` for
   a live source; pass a managed `snapshotId` to select one verified member.
   A source must decode. The live target must be a present, recognized,
   damaged slot; a readable or unsupported-version slot is not eligible.
   The reply includes both selections, `sourceSHA256`, `targetSHA256`, and
   a `confirmationId`. Preview creates neither storage nor backup.
2. Show the selected source and target and ask the player to confirm.
   `save_editor_confirm_recovery` accepts only the current `confirmationId`
   (and optional `language`), not replacement selections or a hot-write
   override. Discard the ID if the player dismisses the review or changes
   their selection. A new preview invalidates the old ID, and worker
   shutdown or any matching confirmation consumes it. Do not retry a
   lost reply. Inspect the current slot and snapshots before continuing.

On confirmation, the worker rereads the source and verifies both previewed
digests, including a second target check against the bytes Core actually
captured. The game must be stopped. Core creates a verified, protected
`preRestore` snapshot before replacing only the chosen slot. This is a
regular whole-set backup that contains the original damaged bytes, sibling
slots, and active marker. The recovery itself replaces only the confirmed
slot. A later explicit Restore of the backup uses the normal whole-set
rules: it restores sibling progress and the marker to their saved state
and removes files not in the backup. Do not present it as a one-slot Undo. Installation is atomic and
the replacement has to read back byte-for-byte and decode. Failure follows
the existing Core rollback path, preserving later independent saves and
reporting an unresolved claim if rollback cannot complete.

On success the receipt includes `recovered`, `verified`, `installedSHA256`
and `previousSnapshotId`. Open the repaired slot afresh to edit it. An
existing workspace is not repurposed and recovery does not reload the
game, touch a sibling slot or change active-checkpoint selection rules.
The worker contract is available independently of the AppKit experience.

The offline fixture `test_hades2_worker_save_selection.py` exercises the
Hades II save-facing Swift adapter with independent v17 and v18 bytes,
managed snapshot tampering, stale/removed target, source change, simulated
game start after the atomic replacement, and live/snapshot source success.
It also checks complete backup membership and explicitly restores the
protected backups produced by both successful and rolled-back recoveries.
