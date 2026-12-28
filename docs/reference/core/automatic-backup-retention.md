# Automatic pre-edit backup retention

Every save edit first copies the files it replaces. This page says which of those copies Core may delete, and when. [`SaveRetention.swift`](../../../Sources/Backend/Save/SaveRetention.swift) owns the default limits and the cleanup; games have no part in it.

## Which copies can be deleted

A backup records why it was made (`origin` in its manifest):

- `automaticPreEdit`: made before an edit. The only kind Core may delete.
- `manual`: the player asked for it.
- `preRestore`: made before a restore, or before repairing a damaged save slot.
- `unclassified`: the manifest names no origin. Do not guess one from the backup's name.

An `automaticPreEdit` copy becomes deletable only after its edit was written and verified. The copy of a failed or interrupted edit stays, even after later edits succeed, because it may hold the only good bytes. Rollback folders are recovery data, not backups, and are never part of this cleanup.

Renaming a backup protects it. In Save Management the player can also choose Keep This Backup, and later Allow Automatic Cleanup.

## When cleanup runs

Cleanup runs once after each successful edit. It deletes the oldest deletable copies until both the count and the byte limit are met. It always keeps the copy that edit just made, even if that copy alone exceeds the byte limit, and any copy a queued restore needs.

Nothing else deletes backups by itself: not changing the limits, starting the App, listing, renaming, making a manual backup or restoring.

Cleanup deletes nothing while:

- the policy file is invalid or was written by a newer version (Core also refuses to overwrite a newer one);
- a queued restore has an unknown result or came from a newer version, or a rollback folder is unresolved;
- the size of a deletable copy cannot be read.

A cleanup failure is reported on its own. It must not turn a successful edit into a failed one, repeat it or roll it back.

## Sizes and leftovers

Sizes are the bytes of the files in each backup folder, including the manifest. A size that cannot be read is reported as unknown, never as zero.

A capture that was interrupted leaves a `.snapshot-*` or `.preparing-*` folder. Once no running operation holds its lock, Save Management lists it, along with queued restores that were set aside as unreadable. Only the player deletes these.
