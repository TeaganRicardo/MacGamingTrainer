# Save support in a Worker

[Core Save](../../Sources/Backend/Save) owns recoverable file transactions. The Worker selects the game's files, decodes them and decides which edits are legal.

## Add saves to a Worker

Declare files in `module.json:saveManagement`. Start one [WorkerSave](../../Sources/Backend/WorkerSave.swift) with the data directory, codec and optional provider. Route `core.save.*` and `save_editor_*` to it; close the editor on shutdown. Backup/restore alone needs only `CoreSaveService`. See the [Reference pack](../../ContractFixtures/reference_pack/worker/ReferencePackWorker.swift).

`SaveProvider` supplies file keys, never paths. Override grouping, `restoreBusy` and `describeSnapshot` when the manifest default does not suffice. `describeSnapshot` receives the backup's own copies, with their original modification times.

`SaveEditorCodec` decodes and encodes one file, lists rows and applies edits:

- Use a value-type `Document`. Preserve unchanged bytes and unknown fields. A round-trippable field stays editable; warn if its meaning is unclear. Validate the whole draft.
- `requiresVersionedOpen` can refuse unversioned requests. Running edits need **both** `permitsRunningEdits` and the caller's `allowRunning`; hot backup/restore grants neither.
- `pinsTargetContents` is required for positional edits: refuse changed files. Otherwise Apply writes the chosen draft directly, without another question, backing up the chosen target's current contents first. Apply confirms disk, not a game reload.
- Test compressed saves by decompressed content, using independent expected fixtures.

## Save Editor contract

`TrainerSaveEditorContract` versions the [shared commands](game-pack-workbench.md#management) and replies. `WorkerSave` implements them. Bump for incompatible meaning or shape.

- `open` supplies `contract`; refuse unsupported versions before reading. `inventory` lists capabilities. `open`/`target` return workspace baseline, domains and review. `query` pages rows; `detail` returns one complete row. `stage`/`unstage`/`cancel`/`review` return edits, before/after text, values and linked changes; `apply` returns the verified receipt (`runtimeReloaded: false` means no game reload).
- Omit an optional source for its default; do not send null. Retarget names only the target. Every workspace reply includes its baseline; mutations carry the current one, `query`/`detail`/`review` need none.
- Confirm exact source/snapshot on open and selected target on retarget. A definite retarget refusal keeps the prior target; unconfirmed/malformed replies clear it until a fresh selection succeeds. Apply sends `expectedTarget`. The Worker verifies it before backup/install; older Core and direct clients can omit it.
- The Worker supplies edit legality and display/refusal text; Core displays it unchanged. Use `typedText` for exact values JSON would damage (signed zero, non-finite/large numbers, binary strings). Core returns edited text unread; omit it from `query` pages.

## After an interrupted write

Recovery evidence lives in `saves`. Never replay unfinished work on restart.

| Marker | Behavior |
| --- | --- |
| `transactions/.rollback-*` | Originals and `unresolved-targets.json`, reported as `recoveryPaths`. Refuse writes to those files until they match originals. Roll back only changed files. |
| `staged-restore.json` | Pending until game exit. Core checks before Worker startup: changing the path requires a Host protocol change. Leave unreadable and newer-version markers untouched; rename damaged/missing-backup markers `staged-restore.json.corrupt-*` and show them in Save Management. |
| `.staged-restore-applying-*` | Unknown restore outcome; blocks immediate and queued restores until the player clears it. No other Worker can clear or compete with a live claim. |

Manual Retry/Cancel pass `pendingRestore.observationId` as `params.observationId`; verify it in `operation.observationId`. It binds all queued/interrupted files, including restaging the same backup. After refusal, list again for player review; never resend without the ID. Automatic application on startup/game exit takes no parameters.

Older Hosts may send bare Cancel or snapshot-only Retry. The Worker checks an observation it already reported; a fresh legacy call has none to check. For older Workers without IDs, Core re-lists and compares visible restore details and backup IDs just before a manual decision. That cannot detect subsequent replacement or identical same-second restaging. Once a Worker supplies an ID, missing/malformed IDs disable actions until a valid observation.

Recovery fixtures: `tests/test_core_backend_swiftpm.py` (interrupted transaction), `tests/test_reference_swift_worker.py` (restore via a replacement Worker).
