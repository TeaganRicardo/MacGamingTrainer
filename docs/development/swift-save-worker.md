# Save support in a Worker

[Core Save](../../Sources/Backend/Save) backs up, writes, verifies, rolls back and restores files for every game. A game's Worker supplies what only the game knows: which files belong together, how to read them and which edits are legal.

## Add saves to a Worker

Declare the save folders and files under `saveManagement` in `module.json`. Create one [`WorkerSave`](../../Sources/Backend/WorkerSave.swift) when the Worker starts, with the game's data directory, a codec and, if needed, a provider. Send it every `core.save.*` and `save_editor_*` command from the Worker's command loop, and call `editor.close()` on shutdown. If the game only needs backups and restores, use `CoreSaveService` without a codec, as [DAVE THE DIVER](../../Modules/dave_the_diver/worker/DaveTheDiverWorker.swift) does. Start from the [Reference pack's Worker](../../ContractFixtures/reference_pack/worker/ReferencePackWorker.swift).

**`SaveProvider`** is optional. The default takes the files declared in the manifest. Implement it to choose which of them form a save, to report that the game is using them (`restoreBusy`) or to name backups (`describeSnapshot`). It returns file keys, never paths.

**`SaveEditorCodec`** decodes and encodes one file, lists its rows and applies edits:

- Make `Document` a struct, so that a draft cannot change the version it started from.
- Encoding an unchanged document must return the same bytes. Keep fields you don't understand exactly as they were, since a later game version may add some.
- Leave a value editable if it survives a round trip, and add a warning if its meaning is unclear.
- Check the whole draft in `validate`, because single edits can be fine and still conflict.
- Set `requiresVersionedOpen` if the codec does not accept unversioned direct editor requests.
- Set `permitsRunningEdits` to false for a stopped-only editor. Apply combines this with the caller’s `allowRunning` flag. Neither the caller nor a hot backup/restore policy can grant a running edit.
- Set `pinsTargetContents` if edits address records by their position in the file. Core then refuses to apply them to a file that changed after it was opened. Without it, Core backs up the changed file and replaces it.

In tests, compare decompressed content: LZ4 and zlib can encode the same data in several ways. Take the expected result from an independent fixture, not from the codec under test.

## Save Editor contract

Core draws one Save Editor for all games. Its commands, `save_editor_open` and the like, and their replies are a versioned contract between Core and the Worker (`TrainerSaveEditorContract`). `WorkerSave` implements it, so this matters if you answer a command yourself or change the contract. Raise the version only if one side would misread the other.

- Core sends the version as `contract` with `open`. The Worker refuses one it doesn't know before it reads a file.
- `inventory` lists what can be opened, written and recovered. `open` and `target` return the workspace: its baseline, its `domains` and the current review. `query` returns pages of rows, `detail` one complete row.
- `stage`, `unstage`, `cancel` and `review` return the review: each edit with its name, the text before and after, its value and any linked changes. `apply` returns the verified receipt. Its `runtimeReloaded: false` means that a running game has not loaded the file.
- Omit an optional source to request its default; do not send null. Retargeting names only the new target, not a new source or snapshot.
- Every workspace reply names its baseline. A change must name the current one, so an edit based on an old view is refused. `query`, `detail` and `review` need none.
- An open receipt must identify the requested source and snapshot. A retargeted workspace is writable only after its exact target is confirmed. A definite refusal retains the previous target; an unconfirmed or malformed retarget reply clears it until a fresh selection succeeds.
- Core names the confirmed target as `expectedTarget` on Apply. A Worker checks that identity against the workspace’s selected target before any backup or installation. The field may be omitted by older Core versions and direct editor clients.
- The Worker decides which edits are legal and writes all display text, including the reason for a refusal. Core shows it unchanged.
- Use the type `typedText` for values that JSON would damage, such as signed zero, non-finite or very large numbers and binary strings. Core lets the player edit the text and returns it unread. `query` leaves this text out, because it can be large.

The [workbench document](game-pack-workbench.md) lists the commands that a pack must declare.

## After an interrupted write

An unfinished write or restore leaves evidence in the data directory's `saves` folder. A new Worker never repeats it.

- `transactions/.rollback-*` holds the original files of a write that was interrupted or could not be undone. Its `unresolved-targets.json` names them, and Core reports the folder in `recoveryPaths`. Core refuses to write those files again until they match the originals.
- `staged-restore.json` is a restore that waits for the game to exit. Core looks for it before it starts a Worker, so moving or renaming it needs a new Host protocol version. A marker that a newer App wrote or that can't be read stays where it is. One that is damaged or has lost its backup is renamed to `staged-restore.json.corrupt-*` and shown in Save Management.
- `.staged-restore-applying-*` means that a restore started and its outcome is unknown. It blocks both immediate and queued restores until the player clears it in Save Management. While a Worker is still applying a restore, another Worker cannot clear its claim or start a competing restore.

A Worker can return an opaque `pendingRestore.observationId` with its list of backups. For a manual Retry or Cancel, pass that value back as `params.observationId` and verify the same value in `operation.observationId`. It covers all queued and interrupted restore files, including a second request for the same backup. If the Worker refuses the request, list the backups again and let the player review the current restore. Never resend the request without the ID. Automatic application on startup or game exit has no user review and takes no parameters.

Older Hosts can still send a bare Cancel or a Retry with only `snapshotId`. A Worker that has already shown a pending restore checks that observation before acting. A direct legacy call on a fresh Worker has no observation to check.

When an older Worker provides no observation ID, the Host lists again just before a manual Retry or Cancel and checks the visible restore details and backup IDs. An older Worker cannot detect a replacement after this last list or distinguish an identical re-stage in the same second. Once a Worker has supplied an observation ID, missing or malformed IDs disable these actions until a fresh valid observation arrives.

Two tests cover this with throwaway files: `tests/test_core_backend_swiftpm.py` stops processes in the middle of a write, and `tests/test_reference_swift_worker.py` restores a backup in a new Worker.
