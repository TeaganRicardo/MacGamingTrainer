# Game module standard

Use this for pack authoring and runtime behavior. [AGENTS.md](../../AGENTS.md) covers shared guarantees and merging. For fields, see the [workbench reference](game-pack-workbench.md); for presentation, see the [UI specification](hard-ui-specification.md). Start a new pack from [reference_pack](../../ContractFixtures/reference_pack). [reference_module](../../ContractFixtures/reference_module) is an offline protocol, recovery and save fixture, not a product template.

## Pack and shared runtime

A pack ships declarations, strings, a Swift Worker and game-side resources; it does not ship Swift UI. Core renders the page and owns admission, drafts, shortcuts, search and windows. [Backend](../../Sources/Backend) and [native mailbox](../../Native/CommandMailbox) mechanisms compile into each pack: rebuild affected packs to deliver a shared fix. Game rules, command payloads, native evidence and save codecs stay in the pack.

Declare commands, timeouts and admission in `commands.json`. The builder generates the Worker enum; Core uses the same declaration. The Worker still validates every payload. Both sides use [BackendWire](../../Sources/Core/Runtime/BackendWire.swift); `hello` and `core.*` are reserved. A catalog or status read is not permission to write.

<a id="3-naming-file-layout--identifier-conventions"></a>

## Layout and identifiers

- The folder and immutable released `id` are `snake_case`; `hostCapabilities.presentationKeyPrefix` is its lower-camel form plus a dot. Commands use `snake_case`; control and section IDs use unprefixed `camelCase`.
- Place both `<id>.en.json` and `<id>.zh-CN.json` (`schemaVersion: 1`, `entries`) in `presentation/Localization/`, and `SidebarIcon.icns` in `presentation/`. Dead Cells keeps the tables in `data/localization/` and icon in `data/`. Install all three by filename; set `hostCapabilities.sidebarIconResource` to `SidebarIcon.icns`. Test keys, placeholders and uses in both locales; no Chinese literals in Worker code. Use the pack prefix and [allowed shared keys](game-pack-workbench.md#declare-the-page).
- Reuse the [Core shared terminology](game-pack-workbench.md#shared-terminology) for the same function, label or verb. Do not define a module-local synonym or copy of an existing shared name. Keep actual game-specific terms and effect differences local; do not rename a released control ID or command merely to match its displayed name.
- `worker/` owns session, commands and codecs; keep the entry point small. `native/` owns native sources and generated identity. `runtime/` and `data/` hold scripts/catalogs; `tools/` generators; `tests/` game fixtures. Keep build evidence in the versioned directory named by `supportedBuild.referenceDirectory`.
- Only listed `appResources` ship. Map source to destination; `@supportedBuild/` selects the current evidence directory. `luaScripts` and `residentResources` name destinations. Preserve shipped resource and library names retained by a running game. Omit the obsolete top-level `app` field.

## Manifest promises

`packVersion` belongs to the pack, independently of Core. `buildRequirements` describes the Worker; `supportedBuild` describes the game. Use exactly one version source: `bundleVersion` for numeric `CFBundleVersion` (reference `gameVersion` is `1.<bundleVersion>`), `contentBuildInfo` for a numeric content build, otherwise `buildVersion`. Steam also needs `steamBuildID`. Follow the [build update](supported-game-build-update.md) for changed identities.

| Field | What must be true |
| --- | --- |
| `hostCapabilities.recoversLostOutcomes` | The Worker recovers a matching, retained receipt. |
| `hostCapabilities.quitResetSettingsPaths` | These settings clear on quit; an existing file may start the Worker even for an unopened game. |
| `hostCapabilities.residentResources` | The running game holds these files; replacement must wait. |
| `saveManagement` | Prefer hot backup, `restorePolicy: "hotPreferred"` and staged restore when supported. Staging defaults off; hot restore does not authorize running edits. |

## Catalogs and numeric edits

Keep catalog browsing independent of connection; use files before game reads. Resolve official names and descriptions by content ID when loading, including inherited descriptions. Remove markup, retain paragraphs and do not invent level/rarity values. A refreshed catalog proves neither action availability nor connection. Bind runtime catalogs to build and run; page a single bounded snapshot and publish only the complete result. A missing catalog in a partial native refresh is not an empty one.

<a id="55-numbers"></a>

### Numbers

Declare the number's `meaning`: multiplying by 150%, setting a probability, and adding percentage points are different operations. Use the field reader's stored unit (e.g. `1.5` or `150`); convert once and round only for display. The game's own value, zero and a preset are distinct. Every number card is [editable](game-pack-workbench.md#number-cards); a number the game only derives belongs in the `detail` of the card it derives from, not in a card of its own. Verify these choices [through the Worker](#verification).

<a id="6-target-identity-connection-modes-stale-replies--unknown-outcomes"></a>

## Target identity and runtime evidence

<a id="61-unknown-outcomes"></a>

### Unknown outcomes

[RuntimeTargetSession](../../Sources/Backend/State/RuntimeTargetSession.swift) journals a write before dispatch. A submitted write with lost proof stays unknown across App/Worker restart and is never replayed. A new game process retires the record, not the prohibition on replay. Clean no-start, definite game refusal and failed observation are not unknown writes. Report an earlier blocked write under its original ID (`WorkerFailure.aboutEarlierAction`), not the new request.

For `recoversLostOutcomes`, retain the native receipt (`MGT_MAILBOX_RETAINS_RECEIPT`). [Recovery](../../Sources/Backend/Mailbox/RetainedReceiptRecovery.swift) must match original process lifetime, lease, sequence and exact request-ID bytes. Only evidence of the real effect proves success. Completed without effect evidence releases the route with `asCompletedUnconfirmed`; a later deliberate press is a new action.

Keep proof through Host delivery. For one recoverable submission the [journal](../../Sources/Backend/State/RuntimeRecovery.swift) retains its keyed business receipt after ACK (`settled`) or exact pre-execution refusal (`settledRefusal`). A replacement Worker verifies original process and Host ID, acquires a lease without a pending receipt, then checks stored dispatch, ticket and proof. A settled receipt allows a fresh observation; a no-start refusal releases the route without claiming an effect. Only the next distinct keyed request replaces that history, not internal reads or startup.

### Admission and readings

Use [admissionIssue](../../Sources/Core/Runtime/TrainerBackendSession.swift) for controls, search and shortcuts. `requiresTrustedTarget` gates game actions on a trusted route; combine with `supportsOfflineIntent` for commands that can also save disconnected intent. Never declare `pureObservation` for a read that installs or reapplies anything. Keep independent reads, settings, saves, diagnostics and [local release commands](game-pack-workbench.md#commands-that-work-without-the-game) available.

Check only the owner the operation needs. Invalidate stale owner-bound readings; show no live value until confirmed, never zero or a requested value. Keep drafts apart from readings. Send complete [state and scope](game-pack-workbench.md#report-state), not native partial replies. Clean refusals preserve the connection and valid readings. For reversible choices, confirm replacement B before releasing A. Refresh on an explicit request or meaningful game event, never an idle timer. A log signal may invalidate/request observations, not authorize a write; keep log text and paths inside the Worker.

<a id="69-disconnect-disable-all-closing-the-game"></a>

### Disconnect, Disable All and Quit

| Event | Live effects, including locks and speed | Saved settings |
| --- | --- | --- |
| Disconnect | Reset; release locally and disclose unconfirmed cleanup | Keep for the next explicit Connect; do not auto-reconnect to this process |
| Game closes | The process is gone | Keep for the next verified ready game |
| Disable All | Turn off; disclose unconfirmed cleanup | Clear even if unreachable |
| Quit App | Reset and release locally; disclose remaining uncertainty | Clear effect settings (declare persisted paths); keep presets |

Reapply only after readiness is verified. [DAVE THE DIVER numeric locks](../../Modules/dave_the_diver/evidence/native-direct.md), including a locked damage multiplier, require the same save in the same process. Title screen, save swap or game exit ends them.

## Shared mechanisms

| Responsibility | Owner |
| --- | --- |
| Routing, duplicate requests | [WorkerAdapter](../../Sources/Backend/WorkerAdapter.swift), [WorkerRouter](../../Sources/Backend/WorkerRouter.swift) |
| Locating/launching the game | [BackendTargetProbe](../../Sources/Backend/State/BackendTargetProbe.swift) reads `targetApplication`; propagate `BackendTargetError`, including multiple copies. [WorkerSteamLaunch](../../Sources/Backend/WorkerSteamLaunch.swift) launches the installed build, not proof of compatibility. Core holds the exclusive App lock. |
| Installation, signatures, logs | [SteamBundleInstall](../../Sources/Backend/State/SteamBundleInstall.swift), [DebugSignaturePreparation](../../Sources/Backend/State/DebugSignaturePreparation.swift), [BackendLogTail](../../Sources/Backend/State/BackendLogTail.swift), [WorkerLogLifecycle](../../Sources/Backend/State/WorkerLifecycle.swift); interpretation stays local |
| Target lifecycle, journals, game-thread delivery | [RuntimeTargetSession](../../Sources/Backend/State/RuntimeTargetSession.swift), [RuntimeRecovery](../../Sources/Backend/State/RuntimeRecovery.swift), [CommandMailbox](../../Sources/Backend/Mailbox/CommandMailbox.swift), [native consumer](../../Native/CommandMailbox/MailboxConsumer.h), [Lua executor](../../Native/CommandMailbox/LuaMailboxExecutor.h) |
| Profiles, saves, diagnostics | [ProfileCommands](../../Sources/Backend/State/ProfileCommands.swift), [ProfileStore](../../Sources/Backend/State/ProfileStore.swift), [WorkerSave](../../Sources/Backend/WorkerSave.swift), [WorkerDiagnosticsIdentity](../../Sources/Backend/WorkerDiagnosticsIdentity.swift) |

The mailbox is built with the pack, not a Core protocol. Module code defines the payload and real effect. For an unjournaled observation, `MGT_MAILBOX_DISCARDS_OBSERVATIONS` / `finishObservation` apply only after decoding the exact read. Repeat only after that sequence completed and the previous producer closed or exited; retain undelivered events. Writes, unresolved cleanup and unknowns use `finishRequest`.

For incompatible layout or meaning bump [`MGT_MAILBOX_ABI`](../../Native/CommandMailbox/MailboxProtocol.h) or the relevant [`MGT_RDV_VERSION` / `MGT_RDV_RETAINED_VERSION`](../../Native/CommandMailbox/MailboxRendezvousProtocol.h). Refuse incompatible resident peers. The [library identity](../../Tools/BuildSupport/NativeLibraries.swift) comes from source and build settings; a resident Lua script uses the SHA-256 of shipped source, not a manual revision. Use the existing architecture-specific [connection mechanisms](../../Sources/Backend/Direct); a new architecture belongs in shared design, not a per-game attacher.

## Persistence

Version every persisted format. Use [VersionedDocumentStore](../../Sources/Backend/State/VersionedDocumentStore.swift). Refuse invalid current-version values, never silently repair or clamp outside migration. Unreadable version is not version zero; malformed documents may be set aside, newer versions stay untouched in place. Compare names by exact UTF-8 bytes or stored ID. For save edits, use the [Worker save contract](swift-save-worker.md), not direct writes: preserve every unedited field, including unknown bytes, signed zero and non-finite values.

<a id="11-tests--checks"></a>

## Verification

Test transitions, effects, clean refusals and receipts against independent fixtures, not copied source constants. For declared numbers, `commandContract.portableNumericTest` names the tracked Linux test. Send edits through the Worker, read back 150% in stored units, native value versus 0%, each bound and unchanged/no write. For a UI change use the module's [mounted pack parity journey](../../tests/fixtures/swift/pack_parity/README.md): actual signed pack, Worker and Core views. Geometry does not prove foreground interaction or retail behavior. See [CI verification](ci-occupancy.md) for test selection.

<a id="13-new-module-end-to-end-checklist"></a>

## New module checklist

For a new game, establish the complete player-facing scope before implementation. For an existing pack, cover only changed rows and affected paths.

**Inventory.** Check current main, installed build, issues, PRs, branches, worktrees and handoffs for overlapping work. Record all FLiNG, Wand and Fearless options (read tables as text, never run them), equivalents in other packs and the game's own systems in `Modules/<id>/evidence/functions.md`. Preserve shared names and effects. Include merged/dropped items; add gameplay functions, not authoring or export tools.

For each row record **control · source · decision and reason · player outcome and exclusions · root evidence**. Use `keep`, `change`, `merge`, `drop`, `add`, or `ask` for choices that skip gameplay. Mark unresolved evidence `open`. Trace the actual decision point, all relevant callers and side effects, not just one symptom. Distinct outcomes need distinct rows.

<a id="133-get-the-list-reviewed"></a>

**Agree on the outcome.** Preview the [declared page](game-pack-workbench.md#show-a-page-before-it-works); existing controls still work. Keep a screenshot explaining first-row choices and the table showing additions, open questions, permanent effects and bulk confirmations. Resolve only unsettled player outcomes in one review; an explicit request or agreed outcome needs no second approval. Implementation choices are yours.

**First working slice.** For a new pack, run `bash Tools/validate_game_module.sh <id>` and [mount the signed pack](#verification) before filling the page. Check the sidebar, both languages, management search and an actual diagnostics report (`management.diagnostics` plus `diagnostics`). Offline speed reports `setting` without a live value. Default shortcuts follow page order; keep IDs that saved Profiles name through `shortcuts.aliases`. Check restored values refresh, with `session.refreshAfterSaveRestore` where needed.

**Gameplay evidence.** Use independent game data or captures, not values copied from the implementation. For each distinct effect, show that it works and that a plausible wrong implementation fails. Reuse shared witnesses:

- Replacing the save, run, character or item refuses the stale write and leaves the new target untouched.
- Earlier-loaded libraries, title-to-run transitions and stalled updates distinguish clean no-start (retain settings and connection) from damaged or uncertain routes.
- Reads do not apply stored effects. A keep switch leaves a half-full value unchanged, permits spending without deduction and preserves gains; switching off restores normal costs.

**Candidate review.** Resolve relevant changes on current main before signing. In the independent exact-head review, compare the signed candidate with the agreed table and preview. At minimum width in both languages check first row, expanded groups, neighboring icons, search aliases and shortcuts. Cancel each permanent bulk action without sending a command; the prompt identifies affected progress and scope. Check profile help against saved fields and Save Editor icons against every codec domain, including those absent from a fresh save.

Only working controls ship. Map every gameplay control/action (including nested actions and locks) to an inventory row. Keep open rows off the page; do not silently omit agreed features. Link both final views, tested base/head, supported build, Core version, SHA-256 of the exact mounted pack, positive/negative witnesses and retail-only limits in the PR. For a fix, check other commands/packs using the same mechanism. Recheck affected paths after a candidate change; the independent reviewer records findings for that head. Actual retail testing is not a merge prerequisite.

**Replacement.** Compare player-visible effects, selection, repeat presses, refusals, checks, help and layout. Remove superseded code in the same PR unless migration requires coexistence; retain decisive evidence, not 1:1 test coverage. Unshipped formats need no migration.
