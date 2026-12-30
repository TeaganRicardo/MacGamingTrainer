# Game module standard

The contract for building or changing a game pack, its Worker, or the shared Core and Backend code behind them. [AGENTS.md](../../AGENTS.md) owns the five guarantees, versions, permissions and merging. The [pack workbench](game-pack-workbench.md) owns `workbench.json` and the state a Worker reports. The [UI specification](hard-ui-specification.md) owns what the player sees and how Core draws it.

A new game starts from [`ContractFixtures/reference_pack`](../../ContractFixtures/reference_pack) and [§13](#13-new-module-end-to-end-checklist), not from a copy of a shipped game. [`ContractFixtures/reference_module`](../../ContractFixtures/reference_module) is only a Worker fixture for offline protocol, recovery and save tests.

---

## 1. Product Decisions (Owner)

1. **Warn instead of refusing** ([#832](https://github.com/TeaganRicardo/MacGamingTrainer/issues/832)). A player uses a trainer to get past the game's rules, so a rule is a warning, not a reason to disable an action. Refuse only what cannot be done safely or at all, such as a different game build, a missing object or an unusable route. If a game has both a normal way and an override for the current run, offer both as separate actions, and let the override leave permanent unlocks alone. The page side is in [the UI specification](hard-ui-specification.md#warn-instead-of-refusing).
2. **Saves are editable by default.** A field that the codec can write back unchanged stays editable. Apply writes the chosen draft directly, without a second question, even if the game is running or the slot has changed since. Only a codec that addresses records by position refuses a changed file ([`pinsTargetContents`](swift-save-worker.md#add-saves-to-a-worker)). Apply confirms the write to disk, not a reload in the game.
3. **Failures stay small.** One failed subsystem or partial reading must not disable unrelated controls or discard state that is still valid ([guarantee 3](../../AGENTS.md#keep-these-guarantees)).

---

## 2. Architecture, Module Boundaries & Core Purity

### 2.1 Who owns what

A pack is data (`module.json`, `commands.json`, `workbench.json`, string tables), a Swift Worker and native libraries. It has no Swift UI. Core draws the page and owns drafts, search, shortcuts, admission and windows. The Worker owns the game's rules, readings and save formats. [`Sources/Backend`](../../Sources/Backend) and [`Native/CommandMailbox`](../../Native/CommandMailbox) are compiled into every pack, so a fix there reaches a game only when its pack is rebuilt.

Core and Backend never name a game or its mechanics. The build stops Core from importing a game, and one game from importing another, but not a game term in shared code. Move a mechanism to its shared owner when a second game needs it.

### 2.2 Commands

`commands.json` lists each command with its timeout and admission flags. The build generates the Worker's command enum from it and Core admits requests from the same file, so do not repeat either by hand. The Worker still validates every payload.

### 2.3 Observation in Core

Each control reads only the state it shows ([why](hard-ui-specification.md#redraw-only-what-changed)). Mark tokens, counters and caches in an `@Observable` model `@ObservationIgnored`.

---

## 3. Naming, File Layout & Identifier Conventions

### 3.1 Module names

The `id` is lowercase `snake_case` and names the folder `Modules/<id>/`. `hostCapabilities.presentationKeyPrefix` is the same name in `lowerCamelCase` with a dot: `lies_of_p` and `liesOfP.`. Settings, shortcuts, presets and backups are stored under the `id`, so never change a released one.

### 3.2 Files

| Path in `Modules/<id>/` | Holds |
| --- | --- |
| `presentation/` | `Localization/<id>.en.json`, `Localization/<id>.zh-CN.json` and `SidebarIcon.icns` (Dead Cells keeps its tables in `data/localization/` and icon in `data/`) |
| `worker/` | The Swift Worker. Split save codec, session and command rules into files; the entry point only connects them |
| `native/` | C sources of the in-game libraries, and the generated `SupportedBuildIdentity.h` |
| `runtime/`, `data/` | In-game scripts and catalogs |
| `tests/` | The game's own tests and fixtures. Root `tests/` is for shared contracts |
| `tools/` | Catalog generators and their support scripts |
| `evidence/` | What was found out about this game. Records about one build go in that build's folder, which `supportedBuild.referenceDirectory` names |

A file ships only if `appResources` lists it, evidence included. Install each table and the icon by filename. Set `hostCapabilities.sidebarIconResource` to `SidebarIcon.icns`. Omit the old top-level `app` object.

### 3.3 Identifiers

Commands are `snake_case`; control and section IDs are `camelCase` without the game's prefix.

### 3.4 String keys

Every key starts with the prefix. How you group keys after it is up to you. Use Core's `host.*` texts for shared Worker errors and states instead of copying them. A workbench declaration may name only a few of them; see [the pack workbench](game-pack-workbench.md#declare-the-page).

### 3.5 Packaged paths

`appResources` maps a `source` in the module to a `destination` in the pack. A source that starts with `@supportedBuild/` is read from the supported build's evidence folder, so a build update cannot leave an old catalog behind. `luaScripts` and `residentResources` name destinations.

Keep the destination and library names of a released pack. A running game holds the files it loaded, so changing one of them makes the update wait until the game exits.

---

## 4. Manifest, Build Identity & Packaging

### 4.1 Versions and build identity

`packVersion` is the game's own version and does not follow the App's. The verified game build lives only in `supportedBuild`; code, workflows and docs read it from there. Exactly one field gives its version:

| Field | Use for |
| --- | --- |
| `bundleVersion` | A digits-only `CFBundleVersion`. Reference files then say `1.<bundleVersion>` as `gameVersion` |
| `contentBuildInfo` | A digits-only build number from the game's own files |
| `buildVersion` | Anything else, such as `1.14.0` |

A Steam game also needs `steamBuildID`. The [supported-build runbook](supported-game-build-update.md) says how to change these.

### 4.2 What the manifest promises

The builder refuses missing or unknown fields and says why. It cannot check whether these are true:

| Field | Declare it when |
| --- | --- |
| `hostCapabilities.recoversLostOutcomes` | `true` only if the Worker implements receipt recovery ([§6.1](#61-unknown-outcomes)) |
| `hostCapabilities.quitResetSettingsPaths` | Quitting clears these saved settings files. If one exists, Core starts the Worker at quit even for a game that was not opened |
| `hostCapabilities.residentResources` | A running game loads these files and they cannot be replaced in place |
| `saveManagement` | Prefer `hotBackup: true`, `restorePolicy: "hotPreferred"` and `stagedRestore: true` ([#1030](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1030)). `stagedRestore` is off if you leave it out |

`buildRequirements` describes the Worker, `supportedBuild` the game: a native Worker can serve a game that runs under Rosetta. [`prepare_release_artifact.sh`](../../Tools/prepare_release_artifact.sh) names the archives and the [release checklist](release-checklist.md) covers publishing.

---

## 5. Localization, Catalogs & Numbers

### 5.1 Text

Ship `<id>.en.json` and `<id>.zh-CN.json`, both as `{"schemaVersion": 1, "entries": {…}}`. The module's contract test compares their keys and placeholders, finds keys that are used but missing, and refuses Chinese text in Worker code. Take names of items, characters and stats from the game's own localization, not from a translation of yours. The [wording rules](hard-ui-specification.md#wording) are in the UI specification.

### 5.2 Controls

Moving or renaming a released shortcut needs a [`shortcuts`](game-pack-workbench.md#shortcuts) entry, or the player loses the key.

### 5.3 Catalogs and live state

- Load names and choices separately from connecting, so they can be browsed offline. Read them from the game only if no file has them.
- A catalog entry does not say that its action works now, and a refreshed catalog says nothing about the connection or about an earlier action.
- Tie a catalog read from the game to the build and the run it came from. If it can exceed the size of a mailbox receipt, read it in pages of a single snapshot ([Hades II](../../Modules/hades2/worker/Hades2SnapshotReader.swift)) and never show half of it as complete.

### 5.4 Item descriptions

Resolve the game's own description of an item with the catalog, by content ID, not on hover ([#1132](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1132)). It may be inherited from another entry than the title. Drop markup, keep paragraphs, and do not guess a value that depends on rarity or level.

### 5.5 Numbers

The builder checks that bounds, step and reset fit together. It cannot check that you chose the right meaning:

- "150%" can mean 150% of the current value, a probability, or added points. 150% of 80 is 120, a probability cannot exceed 100%, and adding 10 points to 20% gives 30%. Declare the `meaning`.
- The same 150% is stored as `1.5` in one game field and `150` in another. Take the unit from the code that reads the field, never from the size of the number. Convert once, where the unit changes.
- "The game's own value" is not `0%`, and a preset is not the neutral value.
- Round only what is displayed.

`controls` in `commands.json` is an older way to declare numbers. Only the Worker fixture still uses it.

---

## 6. Target Identity, Connection Modes, Stale Replies & Unknown Outcomes

### 6.1 Unknown outcomes

This is the full form of [guarantee 1](../../AGENTS.md#keep-these-guarantees).

A write is unknown when it was submitted to the game and its result was lost. Never send it again, not automatically and not because a later reading looks right: some writes add, spend or unlock something each time they run.

- **Not every failure is unknown.** A refusal before submission, a clean refusal by the game and a failed read are known results. A request refused because of an earlier unknown write reports that write and its ID (`WorkerFailure.aboutEarlierAction`), not a new one of its own.
- **Record before sending.** [`RuntimeTargetSession`](../../Sources/Backend/State/RuntimeTargetSession.swift) journals the write as unknown before dispatch and clears it only on a definite result. The record survives a new Worker or App. Only a new process of the game retires it, and that does not allow a replay either.
- **Only the game's own receipt settles it.** With `recoversLostOutcomes`, the native library keeps the last receipt (`MGT_MAILBOX_RETAINS_RECEIPT`) and the Worker implements [`recoverOutcome`](../../Sources/Backend/Mailbox/RetainedReceiptRecovery.swift). The receipt must match the process, the mailbox lease, the sequence and the exact bytes of the request ID. Accept only a receipt that shows the action's real effect.
- **Keep proof through Host delivery.** For a single recoverable submission, [the journal](../../Sources/Backend/State/RuntimeRecovery.swift) retains the latest keyed business receipt after ACK (`settled`) or an exact refusal before execution (`settledRefusal`). A replacement Worker must verify the original process lifetime and exact Host request ID, acquire a lease with no pending receipt and recheck the stored dispatch, ticket and proof. A settled result permits a fresh observation. A no-start refusal releases the route without claiming an effect. The next distinct keyed request replaces that history. Internal reads and startup work preserve it.
- **Finished is not the same as worked.** If the receipt shows that the command ended but not what it did, the route is free again and only the warning stays (`asCompletedUnconfirmed`). If the player then presses again, that is a new action, not a replay.
- **Block no more than necessary.** While the route is held, Core refuses commands that declare `requiresTrustedTarget`, until a receipt settles it or the game restarts. Status, diagnostics, saves, saved settings and local release go on. So set that flag only on commands that act on the game. One that can also save a setting while disconnected needs `supportsOfflineIntent` too.

### 6.2 Observed state

Show what the game reports, not what was requested. A request may show as pending, never as active. Without a fresh reading show no value: `—`, not `0` and not the last one. The Worker reports confirmed values; Core keeps queued edits apart from them ([`TrainerDesiredIntents`](../../Sources/Core/Runtime/TrainerDesiredIntents.swift)).

### 6.3 Partial replies from the game

An in-game runtime may leave a catalog out of a refresh to save space. The Worker then keeps the last complete one: missing does not mean empty ([#760](https://github.com/TeaganRicardo/MacGamingTrainer/pull/760)). What it reports to Core is always complete.

### 6.4 Clean refusals

A refusal such as a bad value or an outdated target leaves the game connected and its readings in place. It is not a crash and not an unknown outcome.

### 6.5 Replacing a change that can be undone

When choice B replaces an active choice A, confirm B before releasing A, so that Undo still restores the original if B fails.

### 6.6 What a reply describes

Give each reply the scope of what it describes: a reading of the game, or settings that hold without it ([Report state](game-pack-workbench.md#report-state)). Without a scope Core treats it as a reading and drops it once the game has changed.

### 6.7 Admission

The flags in `commands.json` decide when Core sends a command. A control, its shortcut and its search result ask the same function, so none can disagree. In shared code, call [`admissionIssue`](../../Sources/Core/Runtime/TrainerBackendSession.swift) rather than checking the connection yourself.

Set the flags by what the implementation does, not by the command's name. A "status" command that installs hooks or reapplies settings is not a `pureObservation`. [Commands that work without the game](game-pack-workbench.md#commands-that-work-without-the-game) lists the ones every live pack must have.

### 6.8 No polling

A connected, idle page sends no periodic requests. Refresh when the player asks or when the game signals a change.

Check only the owner that a control needs. A resource that belongs to the save works before a character has spawned; an action in a room follows that room and is dropped with it.

### 6.9 Disconnect, Disable All, closing the game

Owner decisions ([#2119](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2119), [#2285](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2285)):

| The player | In the game | Saved settings |
| --- | --- | --- |
| Disconnects | Every cheat goes off: switches, locks, multipliers and speed | Kept. Come back at the next Connect |
| Closes the game | – | Kept. Come back when the game runs again and is ready |
| Uses Disable All | Every cheat goes off | Cleared, even if the game cannot be reached |
| Quits the App | Effects are reset | Cleared; presets stay. A pack that keeps settings on disk lists the files in `quitResetSettingsPaths` |

- Disconnect and Quit always release the local session, even when the game cannot be cleaned up. Say so if effects may remain.
- After Disconnect, Core does not reconnect to that game process by itself.
- Settings return only after the Worker has verified that the game is ready.
- **Exception:** DAVE THE DIVER's numeric value locks, including a locked damage multiplier, come back only while the same save stays loaded in the same game process. Closing the game, the title screen or another save ends them. After a restart the trainer cannot tell which save is loaded, so a returning lock could overwrite another save's progress. Its other settings follow the table ([details](../../Modules/dave_the_diver/evidence/native-direct.md)).

---

## 7. Finding the Game & Reading Its Log

### 7.1 Finding and starting it

Find the game with [`BackendTargetProbe`](../../Sources/Backend/State/BackendTargetProbe.swift), which reads `targetApplication`, and let its `BackendTargetError` reach the router: it words two running copies the same for every game. Check the build when attaching. [`WorkerSteamLaunch`](../../Sources/Backend/WorkerSteamLaunch.swift) starts whatever build Steam has. Core holds the lock that keeps a second App away from the same game.

### 7.2 Log

Follow a game's log with [`BackendLogTail`](../../Sources/Backend/State/BackendLogTail.swift) and [`WorkerLogLifecycle`](../../Sources/Backend/State/WorkerLifecycle.swift); the game's own parser turns lines into signals. No log text or path leaves the Worker. A signal only withdraws old readings or asks for new ones; it never permits a write.

---

## 8. Transport, In-Game Libraries & Injection

### 8.1 Host and Worker

Both sides compile [`BackendWire.swift`](../../Sources/Core/Runtime/BackendWire.swift), so change a message there. Commands that start with `core.` and `hello` are Core's.

### 8.2 Scripts in the game

The identity of a resident Lua script is the SHA-256 of the shipped source. There is no revision number to bump.

### 8.3 Mailbox

[`Native/CommandMailbox`](../../Native/CommandMailbox) runs commands on the game's own thread. It is source shared at build time, not a versioned SDK: each pack ships its Worker and its libraries together, and Core never speaks this protocol. The module owns the payloads and the state in the game. A missing receipt is an unknown outcome, never a refusal.

For an unjournaled read, a module can define `MGT_MAILBOX_DISCARDS_OBSERVATIONS` and use `finishObservation` after decoding the exact read it executed. A replacement Worker may repeat it only once the game has completed that sequence and the previous producer has closed or exited. Keep any undelivered events for the next read. A command name alone cannot prove a read is safe. Use `finishRequest` for writes, unresolved cleanup and unknown outcomes.

Bump `MGT_MAILBOX_ABI` in [`MailboxProtocol.h`](../../Native/CommandMailbox/MailboxProtocol.h), or `MGT_RDV_VERSION` / `MGT_RDV_RETAINED_VERSION` in [`MailboxRendezvousProtocol.h`](../../Native/CommandMailbox/MailboxRendezvousProtocol.h), for an incompatible layout or meaning. An updated Worker may meet an older library in a running game, and must refuse it instead of misreading it.

A library's identity depends only on its source and build settings ([`NativeLibraries.swift`](../../Tools/BuildSupport/NativeLibraries.swift)), so an unchanged one is recognized after an update. A Worker refuses a running game that holds a different one; do not relax that check to make reconnecting work.

### 8.4 Injection

[`Sources/Backend/Direct`](../../Sources/Backend/Direct) has two injectors: `RosettaDirectBootstrap` for Intel games and `Arm64MachBootstrap` for native ones. They verify the image, load the library and call its entry point, and know nothing about games, Lua or VMs. A third needs an architecture decision first ([#1718](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1718)), so that games do not each grow their own attacher. Game behavior belongs in the mailbox library or the script behind it.

---

## 9. Shortcuts

1. **Disable All has a fixed key** that no other action can take ([#607](https://github.com/TeaganRicardo/MacGamingTrainer/issues/607)). It is the way out when something goes wrong, so do not add a second binding for it.
2. **Defaults follow the page.** [`HotkeyChord.swift`](../../Sources/Core/Input/HotkeyChord.swift) gives the easiest keys to the controls that come first, which is one reason the common toggles sit near the top. Keys are physical positions, so they work under a Chinese input method. Game speed keeps its own pair.
3. **An unreadable or newer stored layout is left alone.** [`TrainerShortcutStore`](../../Sources/Core/Input/TrainerShortcutStore.swift) then changes nothing and reports `storageUnavailable`; show that reason instead of pretending the edit worked.

---

## 10. Persistence & Saves

### 10.1 Versions of stored data

Every stored format carries a version. This adds to [guarantee 2](../../AGENTS.md#keep-these-guarantees):

- A version that is there but cannot be read is not version 0. Never overwrite such a file.
- Only a migration may repair or clamp values. Invalid data in the current version is refused and left on disk, because repairing it silently hides a bug and loses the player's setting.
- A file that is not valid JSON or has a malformed version may be moved aside. One from a newer version stays where it is.

[`VersionedDocumentStore`](../../Sources/Backend/State/VersionedDocumentStore.swift) handles versions, locking and atomic writes.

### 10.2 Names

Compare profile and save names by their UTF-8 bytes or by the stored ID. Swift's `==` treats a composed and a decomposed "é" as equal, and then two profiles look like one ([#952](https://github.com/TeaganRicardo/MacGamingTrainer/pull/952)).

### 10.3 Saves

Every backup, edit and restore goes through [`Sources/Backend/Save`](../../Sources/Backend/Save): a verified copy first, an atomic replacement, a check of the result, and on failure a rollback of only the files it changed. A codec must not write save files itself. A restore that waits for the game to exit always copies the current save first; the player cannot turn that off, because nobody is there to check the result. [Backup retention](../reference/core/automatic-backup-retention.md) says which copies Core may delete.

The module supplies the codec ([Save worker](swift-save-worker.md)). Everything the player did not edit must come back bit for bit, including `NaN`, `-0` and unknown fields.

---

## 11. Tests & Checks

- **Add a new test to Git before running the check scripts.** They list tests with `git ls-files` and skip an untracked one without a word.
- A test runs on Linux unless its first line, after an optional shebang, is `# mgt-test: macos` or `# mgt-test: both`. Use macOS only for AppKit, signing or real native code.
- Automated tests use fixtures and the temporary home that the check scripts set.
- Test behavior: transitions, receipts, round trips, refusals. Avoid source-text checks and copied constants. Offscreen Core views can prove native control geometry; they are not a foreground interaction or retail game acceptance.
- **Numbers.** `commandContract.portableNumericTest` names a tracked Linux test, and the checks refuse a pack with a workbench that has none. Send edits through the Worker, read them back, and cover the unit that is stored for 150%, the game's own value against `0%`, both bounds, and an unchanged value that writes nothing.
- **The page.** `Modules/<id>/tests/pack_parity/<Owner>PackParity.swift` drives the signed pack and its actual Worker through mounted production Core views on macOS ([how it runs](../../tests/fixtures/swift/pack_parity/README.md)).

[AGENTS.md](../../AGENTS.md#verify-and-merge) says which commands to run and what a merge needs.

---

## 12. Shared Code to Reuse

Look here before writing one of these in a Worker.

| Need | Use |
| --- | --- |
| Entry point, routing, repeated requests | [`WorkerAdapter`](../../Sources/Backend/WorkerAdapter.swift), [`WorkerRouter`](../../Sources/Backend/WorkerRouter.swift) |
| Session, readiness, reapplying settings | [`RuntimeTargetSession`](../../Sources/Backend/State/RuntimeTargetSession.swift) |
| Journal of unknown writes | [`RuntimeRecovery`](../../Sources/Backend/State/RuntimeRecovery.swift) |
| Commands on the game's thread | [`CommandMailbox`](../../Sources/Backend/Mailbox/CommandMailbox.swift) in the Worker, [`MailboxConsumer.h`](../../Native/CommandMailbox/MailboxConsumer.h) in the game, [`LuaMailboxExecutor.h`](../../Native/CommandMailbox/LuaMailboxExecutor.h) for Lua |
| First connection | [`Sources/Backend/Direct`](../../Sources/Backend/Direct) |
| Finding the Steam copy | [`SteamBundleInstall`](../../Sources/Backend/State/SteamBundleInstall.swift) |
| Preparing and restoring the game's signature | [`DebugSignaturePreparation`](../../Sources/Backend/State/DebugSignaturePreparation.swift) |
| Presets | [`ProfileCommands`](../../Sources/Backend/State/ProfileCommands.swift), [`ProfileStore`](../../Sources/Backend/State/ProfileStore.swift) |
| Saves and the Save Editor | [`WorkerSave`](../../Sources/Backend/WorkerSave.swift) |
| Diagnostics report | [`WorkerDiagnosticsIdentity.swift`](../../Sources/Backend/WorkerDiagnosticsIdentity.swift) |

---

## 13. New Module End-to-End Checklist

A new game starts with its full function list. The owner reviews that list before anything is built. In a shipped pack, a new function takes the same steps with only its own rows. The history behind each step is in [#2324](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2324).

### 13.1 Claim the work

Start from current `main` and the installed game build. Search with `gh pr list --state all --search "<feature>"`, and look at the issue, remote and local branches, worktrees, and any handed-over build or patch. If someone is building the same result, or replacing what you would build on, join them or stop. Otherwise say on the issue that you have it.

### 13.2 List every function

Write `Modules/<id>/evidence/functions.md`. Read three sources to the end:

1. **Trainers for this game:** FLiNG, Wand (formerly WeMod) and Fearless Revolution. Take every entry, including options inside an entry. A Cheat Engine table is text, and its scripts show which value or instruction they change. If a page or table needs a login, ask the owner for the file. Read it, and never run a trainer or table.
2. **Our other packs:** their `workbench.json` and texts. A function they share keeps its name and what the player gets, with every later fix.
3. **The game itself:** everything the player spends, loses, waits for, rolls for or chooses. This gives the additions that no trainer has.

Every entry you found gets a row, also when you merge or drop it:

| Control | From | Decision and why | Player gets; not covered | Root hook |
| --- | --- | --- | --- | --- |
| `keepStamina` | FLiNG "Infinite Stamina" | change: it refills, ours blocks the cost | Dodging costs nothing, even at 0. Not covered: scripted drains | `ConsumeStamina`; all 6 callers read, one is a cutscene |
| – | Wand "Unlimited Dodges" | merge into `keepStamina` | | |

| Decide | When | Past example |
| --- | --- | --- |
| **keep** | A player wants the effect. Cover every case they would expect | Damage counts by who caused it, not by weapon ([#1339](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1339)) |
| **change** | It refills, covers only some cases, only improves odds, or replaces something the game can do itself | Infinite Gold blocks the cost and gains still count ([#536](https://github.com/TeaganRicardo/MacGamingTrainer/issues/536)). The game's own reroll button is enabled instead of adding ours ([#377](https://github.com/TeaganRicardo/MacGamingTrainer/issues/377)) |
| **merge** | Two entries serve one intention. Different results stay apart | Battery and tool uses became one switch ([#2238](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2238)). Wearing an outfit doesn't unlock it (#1339) |
| **drop** | The game has no such mechanic, or another row already gives the result | Hades has no plants or mining ([#572](https://github.com/TeaganRicardo/MacGamingTrainer/issues/572)). A rarity multiplier gave way to a minimum rarity ([#395](https://github.com/TeaganRicardo/MacGamingTrainer/issues/395)) |
| **add** | The game has a system worth changing that no trainer covers. Mark it as an addition | Choosing the next room and its reward ([#832](https://github.com/TeaganRicardo/MacGamingTrainer/issues/832)) |
| **ask** | It skips the game, such as instant cooking or unlocking everything. Mark it "skips the game" | The owner decides each one |

Add only functions for playing the game. Do not add unrelated file-export or mod-authoring tools. [What a pack decides](hard-ui-specification.md#what-a-pack-decides) covers sections, names, locks and warnings.

**Root hook.** Find the one place where the game decides the cost or effect, so that every case passes through it. Follow the callers in REA, or in the game's scripts, until nothing goes around it. A symptom, or one of several callers, is not the root. Hades game speed was built three times before someone found the engine's own time scale ([#744](https://github.com/TeaganRicardo/MacGamingTrainer/pull/744)). Write down who else uses the place: a scripted death may share it. If there is no single place, name them all. If you can't settle a row, write `open` and what is missing, and leave it on the list.

### 13.3 Get the list reviewed

Build [the real page with nothing working](game-pack-workbench.md#show-a-page-before-it-works), with every kept, changed and added function in its place. In a shipped pack, the existing controls keep working and only the new ones are planned. Each `help` says what the player gets. Give the owner the pack, a screenshot and the table, and ask everything at once: the `ask` rows, the additions and the `open` rows.

In the existing decision column, flag permanent changes and say what the player will confirm for a bulk action. In the screenshot caption, explain which values a player needs most during a run. Keep that screenshot for the final comparison.

Until the owner approves, build nothing that acts on the game. Afterwards, come back only if what the player gets would change. Hooks, order and code are yours.

### 13.4 Verify the first working page

For a new game, connect the page to its Worker before filling in the remaining gameplay controls. Run `bash Tools/validate_game_module.sh <id>` and mount the signed pack [as in §11](#11-tests--checks). Check the sidebar, both languages, management search and a real diagnostic report. Declare both `management.diagnostics` and the `diagnostics` command. Verify that saving game speed offline reports `setting` without a live value.

Check default shortcut order and any saved bindings. Declare `shortcuts.slots` when page order should change independently of key assignments. If a restore changes what the page shows, verify that the restored values appear and use `session.refreshAfterSaveRestore` when a fresh read is needed.

### 13.5 Build and test

Work from the approved rows. Playing the real game is not a required step. Reading the game settles most questions, and these stand-in tests cover much of the rest. Each one that applies has to fail once its guard is removed:

- **Another owner.** Prepare a write, replace its save, run, character or item, then send it. It is refused and the new value is untouched.
- **Starting and loading.** Another library is loaded first. The trainer connects at the title and a run starts later. Frames are drawn while updates stop past the timeout. If the request provably never started, the connection stays and no setting is reset. A route that may be damaged still closes ([§6](#6-target-identity-connection-modes-stale-replies--unknown-outcomes)).
- **Reads.** A status read changes nothing in the game, even with effects stored.
- **"Keep" switches.** Turning it on leaves a half-full value as it is. Spending then works without the cost, a gain still counts, and after switching off the cost is back. A success reply alone proves nothing: in #2238 every request succeeded and the switch never took effect.

Take addresses, replies and saves from the game's files or a capture. A value you typed into both the code and the test repeats your mistake. The stand-in waits where the game waits and lacks what it lacks.

These cover the shared risks. Each different kind of effect also needs one test that shows it working and one that a plausible wrong version fails, such as a game speed that leaves the menus or enemies behind.

### 13.6 Review the finished pack

Compare the branch with current `main` for changes to the starter, Core, Worker protocol, build tools and shared tests. Resolve relevant differences before building the final signed candidate. In the same independent review used for merge, compare that candidate with the approved table and screenshot. For an existing pack, cover the affected paths.

- At minimum width in English and Chinese, check the first row, expanded groups, neighboring icons, search aliases and shortcut order. Explain any change to which values stay visible.
- Cancel each permanent bulk operation and verify that no command was sent. Check that the confirmation identifies the affected progress and scope.
- Review management separately. Compare profile help with the fields actually saved and Save Editor icons with every domain the codec exposes. Use representative saves, including domains absent from a fresh save.
- Link the two final views and the test results in the PR. Recheck affected paths if the candidate changes. Return to §13.3 only for changes to what the player gets.

### 13.7 Merge

Only working controls ship. A function that you can't finish, such as an `open` row, stays on the list and off the page. Leaving out an approved one is the owner's decision.

This prints every gameplay control and action, nested ones and locks included, that the list doesn't name. Management entries such as signature preparation are not part of the list. A row can name several in its first column:

```sh
m=Modules/<id>
jq -r '.sections[].groups[]|..|objects|select(.id and (.action or .edit or .icon))|.id' $m/workbench.json |
while read -r c; do grep -q "^|[^|]*\`$c\`" $m/evidence/functions.md || echo "$c"; done
```

The independent reviewer posts findings for the exact head. The PR names:

- the tested base and head commits, supported game build and Core version, and the SHA-256 of the signed pack that ran through its [mounted page test](#11-tests--checks). Two builds with the same name can differ
- for each kind of effect, what was shown working and which wrong version was caught
- what only the running game would show, such as a start from Steam or how an effect looks. This doesn't block the merge
- for a fix, whether each other command and pack with the same mechanism has the fault

### 13.8 Replacing something that works

First list what the old one does: every control, the selection after an action, a second press, refusals, what it checks and how often, help and layout. Compare both, then delete the old one in the same PR. Keep both for a while only if a migration needs it. If you delete a test, name what catches that fault now. A format that no release ever wrote needs no migration.
