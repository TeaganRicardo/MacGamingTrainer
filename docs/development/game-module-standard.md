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
| `presentation/` | String tables and the sidebar icon (Dead Cells keeps them in `data/`) |
| `worker/` | The Swift Worker. Split save codec, session and command rules into files; the entry point only connects them |
| `native/` | C sources of the in-game libraries, and the generated `SupportedBuildIdentity.h` |
| `runtime/`, `data/` | In-game scripts and catalogs |
| `tests/` | The game's own tests and fixtures. Root `tests/` is for shared contracts |
| `tools/` | Generators for this game's catalogs |
| `evidence/` | What was found out about this game. Records about one build go in that build's folder, which `supportedBuild.referenceDirectory` names |

A file ships only if `appResources` lists it, evidence included.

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

Applies to new standalone game packs and to adding a new capability type to an existing pack. **Prove one complete vertical player journey first, then expand by semantic difference; verify every distinct behavioral semantic with a near-neighbor counterexample that would falsify a broken implementation.** A green build, an enabled toggle, or a successful command receipt is not proof of actual in-game effect.

### 13.1 Existing Owners & Sources of Truth

| Question | Single Owner & Reference |
| --- | --- |
| What players need and whether it conflicts with existing semantics | Product owner; [AGENTS.md](../../AGENTS.md), decisions in open/closed issues, [§1](#1-product-decisions-owner) |
| Target build, effect semantics, state ownership, native settlement, save format | Pack; [§4](#4-manifest-build-identity--packaging)–[§10](#10-persistence--saves), [Supported-build runbook](supported-game-build-update.md), module `evidence/` |
| Shared components, declared workbench, drafts, search, shortcuts, feedback, admission | Core; [Hard UI](hard-ui-specification.md), [Pack Workbench](game-pack-workbench.md), [§6](#6-target-identity-connection-modes-stale-replies--unknown-outcomes), [§8](#8-transport-in-game-libraries--injection)–[§10](#10-persistence--saves) |
| Shared Worker/Save/Pack transactions, build tooling, and release | Shared mechanism owner; [Save contract](swift-save-worker.md), [§11](#11-tests--checks)–[§12](#12-shared-code-to-reuse), [README](../../README.md#build), [Release checklist](release-checklist.md) |

When a spec conflicts with a newer product decision or verified game fact, mark the conflict and update the single source of truth once. Unmerged implementations do not establish standards; an explicit owner-approved target guides new work even while its rollout is pending.

### 13.2 Four-Step Delivery Flow

| Stage | Owner / Inputs | Minimum Work & Output | Exit Criteria |
| --- | --- | --- | --- |
| 1. Define outcomes & gather evidence | Pack lead / user goal, installed game, current `main` | Track delivery in one issue. Audit merged and unmerged PRs, local branches, and handoff patches; record base SHA, game build/channel, inherited facts, and open hypotheses. Fill initial semantic feature cards (§13.3). | Player-visible outcomes and explicit non-goals are clear; escalate to the owner only on ambiguities that change product behavior. |
| 2. Prove one vertical journey | Pack author (Core owner fixes only real shared gaps) / feature cards | Scaffold an independent pack from `ContractFixtures/reference_pack/` and run the most discriminating first action plus its counterexample through real Core -> real Worker. Observe actual game effect when authorized; otherwise label fixture stand-ins. Offline editors verify real file transactions directly. | End-to-end production path distinguishes intent, receipt, and observed effect. Fix any shared Core gap exposed by the first journey before adding more controls. |
| 3. Expand by semantic difference & review | Capability owners, reviewer / working first journey | Reuse verified mechanisms; add a new case only when target object, settlement, numeric type, lifetime, or entry point differs. Verify per §13.4 through real consumers; review against the counterexamples most likely to produce false greens. | Planned capabilities are implemented with explicit evidence boundaries and in-scope defects resolved. |
| 4. Integrate, verify & stop | Single integration owner / reviewed candidate | Build, verify, and mount the real pack, run applicable scoped checks, and pass required checks on the exact head per [AGENTS.md](../../AGENTS.md#verify-and-merge). Record exact artifacts, verified actions, and remaining live-game items. Release follows the release checklist separately. | Software delivery stops cleanly with an explicit handoff of any unverified live-game or release steps. Never cite another build or candidate as evidence. |

**Parallel & Branch Discipline:** Multiple experiments may run independently, but each pack delivery has one integration owner and one final integration head. Start from current `main`; account for intervening changes when they affect a capability or its evidence. When closing a superseded PR, record what was incorporated or abandoned. Remove temporary branches and worktrees once their useful evidence is preserved and no active work needs them.

### 13.3 Semantic Feature Cards & Falsification Counterexamples

Record one compact row per distinct behavioral semantic in the tracking issue or `Modules/<id>/evidence/` (linking existing facts rather than adding parallel config schemas or meta-governance frameworks):

| Feature / Stable ID | Player Action -> Observed Result; Not Equivalent To | Actual Owner, Invalidation Boundary & Offline Semantics | Evidence / Counterexample & Unverified Scope |
| --- | --- | --- | --- |
| Example: non-consuming currency | Spending below max completes without deducting balance while natural gains still add; not freezing balance or refilling to max | Active game resource owner; drop stale observation on save switch; restore intent only per feature contract | Spend + same-action game outcome, natural gain, and spend after disabling. Record build, candidate SHA, verified and unverified scope. |

Select the applicable semantic class and verify its near-neighbor counterexample:

| Semantic Class | Decide First & Near-Neighbor Counterexample |
| --- | --- |
| Read-only / instant numeric edit | Separate live observation, saved setting, and suggested value; missing reading is unavailable (`—`), never `0`. Declare unit, encoding, bounds, precision, and unchanged-no-write. Bind edits to the observed target/save instance. |
| Durable preference / sustained toggle | Offline saved intent is not active in-game effect. Define ready, disconnect, quit, and owner-replacement rules explicitly; never fake completion. |
| Fixed-value lock | Define locked owner/value, lifetime, and whether saved intent restores across reconnect or save switch. Follow the unified metric-card lock and pre-entry/pre-arming decided in [#2279](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2279): writable metric cards get one genuine lock or linked feature lock, read-only telemetry stays read-only, and reset is secondary. Allow local pre-entry and lock pre-arming before observation unless the declared control or session trust disallows it. Consume the staged intent once for an admissible current owner; display gray for idle, orange for waiting, and purple only for confirmed effect. Editability alone is not proof that a lock works. |
| Non-consuming / penalty prevention | Prefer native hooks and debit interception when they directly preserve the intended game behavior; do not substitute pre-funding, replenishment, or refunds for a non-consuming effect. Verify that the original action still succeeds without deducting, normal gains still apply, and unrelated capacities remain untouched. Where life protection is promised, distinguish preventing loss from restoring health afterward. Native maintenance for an explicit fixed-value lock or periodic effect is a separate contract. |
| Multiplier / continuous rate | Distinguish additive delta vs. multiplicative factor; prevent self-compounding on repeated ticks; restore baseline on disable. For a held step action, verify two steps against effective readback at the appropriate precision and stop when effect confirmation is missing; independent offline clicks may still save supported intent. |
| One-shot / multi-target action | Target object, settlement, and receipt are distinct facts; selection/preview/confirm is not execution. Action for target A must never land on B; verify cancellation or partial writes where applicable. |

All entries for the same capability (Values cards, Quick Controls, shortcuts, workbench search) share one control/action semantic and one admission gate without double-executing a single user action.

### 13.4 Build & Verification: Run Checks That Separate Bugs

Create `Modules/<id>/` from [`ContractFixtures/reference_pack/`](../../ContractFixtures/reference_pack). Declare stable module/control/action IDs, unique localization prefix, `packVersion`, Worker build requirements, commands, resources, and capabilities in `module.json`, `commands.json`, and `workbench.json`, with complete bilingual tables and a sidebar icon. Apply §6.7's pure-observation and local-release declaration contract before the first mount. Real games declare verified `supportedBuild` identity and native libraries (§4); declare `residentResources`, `recoversLostOutcomes`, and `quitResetSettingsPaths` only with matching evidence (§4.2, §6.1).

Use the prerequisites and toolchain in the [README](../../README.md#build), and reuse matching Core artifacts when Core inputs are unchanged:

```sh
./build.sh  # when a matching Core artifact is absent (requires full Xcode)
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir "Modules/<id>" --output "/tmp/<id>.mgtpack"
"$tool" verify-pack "/tmp/<id>.mgtpack"
```

**Choose counterexamples by change type rather than full Cartesian matrices.** Exercise the real consumer path against an independent oracle (game script/log, on-disk file, prior artifact, or live product behavior) rather than regenerating a second copy of the same declared table:

| Change Area | Required Verification & Counterexamples |
| --- | --- |
| Connection, readiness & lifecycle events | Normal launch -> attach -> first real action; where applicable, verify menu-to-run and mid-run attach. Test loading, owner changes and recovery from a missed readiness signal according to the verified game's lifecycle. Zero periodic status requests from a connected idle Host (§6.8); prefer native hooks/events where they improve correctness or cost, without prohibiting necessary in-game maintenance or command pumping. |
| Readback, numeric values & toggles | Start from non-full / non-default values; verify readback, natural change, and post-disable behavior while confirming the underlying game action still succeeds. Test `0`, precision boundaries, and unchanged no-write where applicable. |
| Sustained features, owner switch & unknown outcomes | Verify same-owner restore vs. owner replacement from distinct initial values, and no stale-owner write. Reuse the shared §6.1/§6.9 Core/Worker regression: one unresolved mutation, repeated reads, independent work, Disable All and local release, same-lifetime Worker/App replacement, and genuine target replacement. Assert one original submission and identity, no new unknown for an interrupted pure observation or definitely not-sent operation, truthful cleanup and settlement, and availability of unaffected work. Reuse the existing pack-validator rejection cases for missing or unsafe applicable routes and the actual Core/Worker fault-injection witness for passive reads and local release. Verify both settled and genuinely unresolved outcomes, including retained evidence where supported. Add pack-specific cases only for differing owners, effects or routes. |
| Input, pickers, shortcuts & UI parity | Real Core handles default -> edit -> action and repeated triggers on the same target. Test pre-entry and pre-arming without bypassing admission or claiming an active effect before confirmation, and preserve legal independent offline clicks; automatic held speed steps require a current effective receipt. Check metric-card lock accessories and bilingual/narrow layouts for new control shapes. |
| Persisted formats, Save ownership & upgrades | Verify actual on-disk transaction results, independent readback, and migration where a persisted format changes; refuse unsupported newer or unreadable schemas without overwriting, per §10. Where readings and edits belong to a loaded save, require its confirmed identity, retire stale drafts/locks as specified, and test same-save versus different-save behavior. Separately, preserve the pack-version hold and accessible Save Management after an unknown save-write outcome according to the existing Pack/Save contract. Exercise read-after-load, quit and recovery-copy handling where the changed path uses them. |
| Shared Core / protocol / install / update | Mount one or more real packaged representatives to verify coexistence and isolation; shared protocol changes use the existing all-pack path. |

For a **new pack's first integration**, run the existing [pack manifest](../../tests/test_pack_manifest_contract.py), [pack runtime/lifecycle](../../tests/test_pack_root_resolution_macos.py), and mounted parity owner fixtures to verify hold/pin, compatible replacement, rejection/rollback, cross-pack isolation, §11 numeric checks, and the shared Save contract where applicable. Run the cheapest scoped checks first (`bash Tools/run_linux_checks.sh --scope <scope>`, `bash Tools/run_macos_checks.sh --scope <scope>`, and mounted Worker acceptance), then run required CI once on the reviewed, stable head. Do not use repeated CI retries for exploration, skip required checks, or introduce a second build/CI path.

### 13.5 Handoff, Evidence Layers & Rule Feedback

Every artifact handoff uses one complete identity line (record only applicable fields if no pack or Core artifact has been built yet): `base/head (plus replayable patch or tree digest if dirty) | game build/channel & environment | Core version | Pack SHA-256 | verified actions/evidence & remaining unverified items with owner`. A matching ZIP filename, version number, or `HEAD` alone never identifies a dirty-tree artifact.

| Evidence Layer | Proves Only |
| --- | --- |
| Source / target binary evidence | Mechanism, symbol/hook offsets, and ownership boundaries have static basis. |
| Portable / native fixture | Behavior under stated stand-in and counterexample conditions; not live commercial game behavior. |
| Real Core / Worker / signed Pack build, verify & mount | Production packaging and Core<->Worker interaction path; scripted targets are not the live game. |
| Live game | Specific player actions and observed outcomes on that exact artifact + game build (connecting, receiving a toggle receipt, or observing already-full HP does not prove all features work); verify save reload when persistence matters. |
| Release | Actual published download/install artifact per the release checklist; CI ZIPs are not releases. |

Merging does not require full commercial live-game acceptance when hardware or owner testing is deferred; finish independent software work cleanly without shrinking scope, and record exact pending live-game actions and artifacts for follow-up. Stop exploration that no longer advances player outcomes or has been falsified by evidence.

Feed lessons back only where they prevent recurrence: unfollowed existing rules -> harden the real consumer, Core type, `verify-pack` check, or `reference_pack` example; repeated cross-game misjudgments -> add one behavior contract and discriminating fixture at the shared owner; new game facts -> module `evidence/`; new product decisions -> the single owning spec. Retire redundant checks whose meaningful behavior remains covered at its owner.
