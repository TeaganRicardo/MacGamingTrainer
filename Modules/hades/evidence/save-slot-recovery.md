# Hades: Recover a damaged slot

The Swift Save Editor lists readable Hades v16 sources separately from
damaged live targets. It reports a missing active slot, format/checksum
failure, unsupported version and unreadable file without opening or
rewriting the slot. The active profile and validation marker still choose
the ordinary editor's default. A damaged default is not replaced by a
different source automatically.

Recovery is separate from Apply and requires a stopped game. Choose a
readable live save or open a verified backup as the source; then choose a
damaged live slot. A healthy, missing, or unsupported-version destination
cannot be recovered. Preview does not write a file or create a backup.
It returns the exact source/target identities, their SHA-256 digests and
a single-use confirmation ID. Core rechecks the previewed bytes before
committing and verifies that the installed bytes decode as Hades v16.

The receipt names the complete pre-recovery backup. Replacement is
limited to the selected slot; the backup retains the original damaged
bytes, other slots and the active marker. Its Restore action is a full
save-set restore, not single-slot Undo. Open the restored slot again to
edit it. An unconfirmed result is not retried; check the live slot and
backups before opening a new preview.

The offline Host/Worker fixture exercises the active checkpoint,
unsupported-version refusal, stopped requirement, live and managed
sources, invalidated confirmation IDs and byte-for-byte recovery.
The AppKit fixture uses the recovery sheet and checks the persistent
uncertain-result lock across editor windows. Neither runs Hades.
