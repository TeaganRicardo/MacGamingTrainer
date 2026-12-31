# Automatic pre-edit backup retention

[SaveRetention](../../../Sources/Backend/Save/SaveRetention.swift) owns the count and byte budgets. Only `automaticPreEdit` copies from **verified successful edits** may expire. Never infer origin from a name. Manual, pre-restore, unclassified and failed/interrupted edit copies, plus rollback evidence, are not candidates. Renaming a backup or choosing **Keep This Backup** protects it; the player can later allow cleanup.

After a successful edit, remove the oldest eligible copies until both budgets are met. Keep the latest edit's copy even if oversized, and every copy needed by a queued restore. Listing, launching, changing limits, backing up and restoring do not trigger cleanup.

Delete nothing if the retention policy is invalid or newer, restore state is unknown or newer, rollback is unresolved, or an eligible copy's size is unreadable. Report cleanup failure separately; the edit remains successful, never retried or rolled back. Leave newer policy files untouched.

Count all files including manifests; unreadable size is unknown, not zero. Once no live operation holds their lock, list abandoned `.snapshot-*` and `.preparing-*` folders in Save Management with unreadable queued restores. Only the player removes them.
