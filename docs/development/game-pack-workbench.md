# Declared workbench of a game pack

A pack declares its UI; its Worker reports state; Core renders and admits requests. Start with [`ContractFixtures/reference_pack`](../../ContractFixtures/reference_pack).

| Contract | Source |
| --- | --- |
| `workbench.json`: layout, controls and requests | [`GamePackWorkbench`](../../Sources/Core/Runtime/GamePackWorkbench.swift) |
| Worker `workbench` report | [`WorkbenchState`](../../Sources/Core/Runtime/WorkbenchState.swift) (shared with Worker) |
| Rendering, drafts, focus and search | [`Core/Pack`](../../Sources/Core/Pack) |
| `commands.json`: deadlines, trust and ownership | [`TrainerCommandAdmission`](../../Sources/Core/Runtime/TrainerCommandAdmission.swift) |

Core redraws only the controls whose reported values, limits, issues or bindings changed, so always report the complete state and add no refresh or redraw hints ([rule](hard-ui-specification.md#redraw-only-what-changed)). Declarations contain no expressions; the Worker decides game-dependent behavior. Builder and Core reject invalid declarations, including unknown fields, undeclared commands and missing texts. Reports ignore unknown fields. `workbenchVersion` is 1. The builder derives `requiredCoreCapabilities` from features used by the workbench; Core refuses unsupported capabilities. Use a capability for additive features older Core cannot interpret; version the schema for incompatible changes.

## Declare the page

Set `module.json:hostCapabilities.workbench` to the workbench destination. Ship it and both `<id>.en.json` and `<id>.zh-CN.json` as `appResources`. Top-level fields: `workbenchVersion`, [`session`](#session), `sections`, optional [`management`](#management), [`shortcuts`](#shortcuts). A section has `id`, `title`, `icon`, `groups`, optional `separated` (sidebar divider). Use pack text keys (except `GamePackWorkbench.hostTexts`) and [`TrainerSemanticIcon`](../../Sources/Core/UI/TrainerSemanticIcon.swift) names.

| Group `kind` | Fields |
| --- | --- |
| `metrics` | `metrics`; a `collapsed: true` group continues the preceding metrics grid; each collapsible grid shows one row until expanded |
| `rows` | `rows` |
| `acquisition` | One action `row`: last input is searched choice; up to two preceding settings; retains inputs |
| `editor` | Choice editor `editor` |
| `resourceEditor` | Resource `editor` |
| `management` | Core management, exactly once |

Core alone decides the columns, the same in every game. Released packs may contain `columns`; Core ignores it and the builder refuses it in current sources.

For Values, keep the four primary metrics in a noncollapsed group followed immediately by the extra metrics in a `collapsed: true` group. This two-group wire form remains compatible with released Core 0.7.2 and earlier, where collapse hides the entire extra group. New Core joins consecutive collapsed groups with the grid before them, then chooses the visible first row by width. A standalone collapsed group shows a first row only on the new Core; do not replace the compatible Values pair with it. Separate noncollapsed grids or other group kinds remain separate.

### Shared terminology

Common control names and short verbs belong to the Core [Host tables](../../Resources/Localization/en.lproj/Host.strings). Reuse an exact allowed key in `GamePackWorkbench.sharedControlTexts` for the same meaning; a Pack must not redefine or duplicate it. Retain genuine game terminology and specific effect explanations in the Pack. A shared name describes the player-facing outcome, not the native implementation; keep actual units, scope and limitations in Pack-specific declarations and help.

`shared_control_titles_v1` owns a fixed, published allowlist and meanings. Do not remove, rename or repurpose its keys; wording corrections must preserve their meaning. Before adding a token, reuse an existing equivalent if possible. A genuinely new token requires a new negotiated capability, derived from the declaration that actually uses it, rather than expanding v1 in place. Publish the supporting Core before Packs that require it. Previously published Packs with local text keys stay compatible. The current-source declaration gate requires the common game-speed title and, wherever an actual numeric reset is offered, the common reset label. A Worker may emit a token from the new vocabulary dynamically only when its workbench already requires that vocabulary capability; otherwise use its own localized key. Existing dynamic Host tokens retain their existing contract.

### Actions

`action: {command, params?, valueParam?, offline?}`. `params` constants: integers, strings, Booleans. `valueParam` names the value parameter; omit for valueless actions. `offline` overrides selected fields while not connected. Worker validates everything regardless of declared bounds. Keep control IDs unique and stable; rename via [shortcut aliases](#shortcuts).

### Number cards

Every number card is editable. Metrics require `id`, `title`, `icon`, `edit`, and a `vital` also `maximumEdit` with `title` so every vital maximum is searchable. Current sources must also keep displayed metric titles (including vital maximum titles) unique within a module in both languages, and declare a `reset` and localized `resetTitle` (or `relative.resetTitle`) on every `relativeScale` percent card and every `percent`-style `cappedScale` card. Released packs may omit either edit or `maximumEdit.title`; Core shows that reading alone and the builder refuses it in current sources. A number the game only derives goes in the [`detail`](#control-state) of the card it derives from.

| `style` | Editor |
| --- | --- |
| `count` (default) | `edit.count` |
| `vital` | Current `edit.count` and `maximumEdit` |
| `percent` | Required `edit.percent` |
| `stat` | `edit.percent` or `edit.count`; `unit` count (default), seconds or perSecond |
| `clock` | Whole seconds displayed minutes:seconds; `edit.count.maximum` ≤999999 |

| Optional | Meaning |
| --- | --- |
| `tint`, `help`, `searchTerms` | [`TrainerMetricTint`](../../Sources/Core/UI/TrainerMetricTint.swift), hover text, hidden search keys |
| `feature` / `lock: {id, action}` | Repeat toggle / distinct Boolean lock |
| `maximumEdit: {id,count,action}` | Required for `vital`: the maximum, with its own reporting ID; optional `title`, `help`, `searchTerms` give separate search |
| `resetTitle` | Percent context menu sends typable `reset` |
| `relative: {measurement,resetTitle,clearTitle,clear:{id,action}}` | Percent stat with reset: measured (`configured` readback), reset and clear menu |
| `edit.receiptFeedback: {waiting,saved,applied}` | Percent feedback for pending, offline saved, live applied; title and percent arguments |

`count: {minimum,maximum,whole?}` (`whole` defaults true). `percent`:

| Field | Meaning |
| --- | --- |
| `minimum`, `maximum` | Display units (150 = 150%) |
| `step` | Display percentage points; default 1; `null` unrestricted |
| `factor` | True transports 1.5 for 150%; default false |
| `reset` | Empty-field value in command units; required for rows |
| `meaning` | `relativeScale` (default), `cappedScale`, `coefficientOverride`, `absoluteProbability`, `addedPoints` (cards only, no factor) |

### Rows

Required `kind`, `id`, `title`, `icon`, `action`; optional `help`, `searchTerms`. Search already finds `button` and `title` typed together, also without a space (打开净化之池).

| `kind` | Fields |
| --- | --- |
| `toggle` | `shortcut`; `multiplier` or `options` |
| `action` | Required `button`; `inputs`, `shortcut`, `destructive`, `confirmation`, `retainsSelection`, `repeatable`, `repeatableChoice` |
| `select` | Immediate choice; `sorted` |
| `percent` | Override rate; `percent` with `reset`, optional `pairedAction` |
| `speed` | Factor; at most one, alone in group; optional `percent` |

- `multiplier: {id,percent,preset,action,resetTitle?}` reports independently; preset uses command units; optional search like `maximumEdit`. `options`: one or two plain toggles and one select.
- Percent `reset:null` returns to native rate (`value:null` while native rate applies; omitted value means no reading). `pairedAction:{id,button,action,help?,shortcut?,shortcutTitle?}` waits for confirmed edited percentage before acting.
- Speed defaults 25–300%; custom percent requires factor and reset; slider intersects 10–500%.
- `destructive` marks removal. `confirmation:{title,message}` requires no inputs or shortcut.
- Unchanged inputs refuse the action; inputs clear afterward. `retainsSelection` keeps inputs and permits repetition. `repeatable` (or a choice input named by `repeatableChoice` whose option reports repeatable) permits queue repetition only when connected, bound and trusted-target command.

### Inputs

Action rows accept one input, two choices, or a choice then number; send only with action. Fields: `kind` (`choice`/`number`), `id`, `title`, `param`, `count` for numbers. `sorted` sorts choices/selects by localized name, otherwise Worker order. A leading choice may use `retainChoice` like a top-level editor choice; both require `owner_retained_choice_v1`.

### Choice editors

`{kind:"editor",editor:{id,title,icon,searchTerms?,inputs,actions,searchInput?,layout}}`; up to five inputs per subject, 1–6 actions. `searchInput` identifies the filtered choice.

| Action fields | Meaning |
| --- | --- |
| `id`, `button`, `action`; optional `help`,`searchTerms`,`destructive`,`repeatable` | Row semantics |
| `inputIDs` | Sent inputs |
| `subject` | Choice acted on, must be in `allowedSubjects` |
| `changes` | Edited inputs; refuse if all unchanged |
| `confirmAdjustment` | Button for second press after retained-choice adjustment |
| `confirmation` | `{title,message}` asked before sending, for an edit the player cannot undo; not with `confirmAdjustment`. Requires `editor_confirmation_v1` |

| Input extras | Meaning |
| --- | --- |
| `dependsOn` | Earlier choice owns options/value |
| `optional` | May be omitted for some choices |
| `retainChoice` | Dependent: keep pick on owner change, else next lower in `choiceOrder`, else lowest. Top-level: retain exact available pick within observed `selectionOwner`, without shared preference/fallback |
| `preference` | Shared retained pick among editors |

`layout:{header:[inputID,…],rows:[[inputOrActionID,…],…]}` places each ID exactly once; header beside title, each row one line. Single-input `changes` action follows its input. Before subject selection, show first line and subject/search/owner lines; omitted inputs and hidden actions occupy no space. Global search uses the same declared editor/field/operation identity and context: a visible control is revealed directly, otherwise its editor is the destination. Search does not choose the subject or send an action. Editor and section names are search aliases, and a resource editor name by itself locates the editor rather than enumerating its entire catalogue.

For one card with multiple acquisition routes, `layout.settingsSubject` identifies initial subject. Header inputs sharing a param share a slot; switching route changes only its settings, not neighbors' selections. Unsupported settings disable (never send), inactive-only rows hide, numeric drafts retire. With `layout.confirmSettingsChange` a button switching settings uses `confirmAdjustment` before dispatch; otherwise normal adjustment rules apply. Requires `editor_subject_settings_v1` (not ordinary layouts).

### Resource editors

`{kind:"resourceEditor",editor:{id,title,icon,count,action,…}}` groups a choice of counted items; action requires `valueParam`.

| Optional | Meaning |
| --- | --- |
| `catalog` | Shipped JSON path (omit for Worker catalog) |
| `refresh` | Dedicated read of catalog and amounts; required without catalog |
| `lock`, `lockedText` | Boolean action and locked note |
| `initialItem`, `preferReported` | Initial selection; prefer items with readings |

Catalog display order: `groups` (`id`,`names`) and `items` (`id`,`group`,`names`,`params`, optional `descriptions`,`icon`). Names in `en` and `zh-CN`; params accompany edits.

### Management

| Entry | Fields | Commands |
| --- | --- | --- |
| `profiles` | `help` states saved scope | `list_profiles`, `save_profile`, `load_profile`, `delete_profile`, `manage_newer_profile` |
| `diagnostics` | `help`, optional `passive` | `diagnostics` |
| `saveEditor` | Optional domain `icons`; requires `saveManagement` | `save_editor_` + `inventory`, `open`, `target`, `query`, `detail`, `stage`, `unstage`, `review`, `cancel`, `apply`, `close` |
| `maintenance` | List `{id,title,icon,action,confirm?}` | Each action command |

Use shared `ProfileStore`, `WorkerDiagnosticsReport`, `WorkerSave`. Core requests `profileRevisionProtection: true` from `list_profiles`; a matching response reports a byte revision for every profile, including opaque newer formats. Legacy requests keep their prior shape. Save and delete from Core require the freshly observed revision (or `absent` for a new name) in `expectedProfileRevision`; the shared store checks it under the writer lock. New Core never sends an unguarded save of current settings (new name or replacement) or deletion to a Worker without that advertisement. Loading, and opaque newer-format Export Original and exclusive Save a Copy, remain available where declared. An older Core keeps its existing wire and behavior with a newer Worker; the on-disk Profile format is unchanged. `load_profile` returns full workbench, profiles and saved shortcuts; a committed profile with failed live application returns shortcuts even on failure; ordinary refusal returns none. Declare both `save_editor_preview_recovery` and `save_editor_confirm_recovery` to replace damaged saves. Maintenance is stopped-game file work: Core checks state and prompts if `confirm`, Worker rechecks before changing anything; report `issue` when nothing to do.

### Shortcuts

`shortcut:true` on toggles, actions and paired actions is all a pack declares. Core assigns default keys in page order, from the complete declared page: `⌃⌥1`–`⌃⌥0`, then letters, then further modifiers. Speed keeps its own pair and `session.disableAll` its fixed key. Adding, removing or moving a control moves the defaults after it, so a pack never lists keys or an order.

The player assigns other keys in Shortcut Settings. Keys already in use swap with the other control; the Disable All key is refused. Changes and loaded Profiles last until the App closes, per game and control ID, also across reconnects and an accepted pack update. Only a saved Profile keeps them longer.

Declare top-level `shortcuts` only for what saved Profiles still contain, or for speed precision. It requires `page_order_shortcuts_v1`.

| Field | Meaning |
| --- | --- |
| `aliases` | `{<old ID>: <current ID>}`; a key saved under the current ID wins |
| `retired` | Old IDs that a Profile may still name; never reuse them |
| `legacyProfileDefaults` | Historic default keys `[{<ID>:{keyCode,modifiers,keyLabel}}]`, not imported as user picks |
| `speedPrecision` | `float32` for single precision; else exact comparison |

Released packs may also contain `slots`, `storageVersion` and `actionPrefix`. Core checks and then ignores them; the builder refuses them in current sources. If a loaded key displaces another default, unaffected defaults stay and the displaced control gets the first free key.

## Report state

Observation and successful control/session/`load_profile` replies carry the complete `workbench`, never a patch; Core drops readings if missing. Refusals may report state too. Use target scope `process`/`observation` for game readings, `independent` for settings; Core discards outdated process replies and refreshes once. A text is `{key,arguments?}` from pack or Host tables. A disconnected report containing `host.status.restartRequired`, `host.backend.error.sessionRestartRequired` or `host.backend.error.targetRestartRequired` in `status`, `detail`, `currentIssues` (or `sessionIssues.connect` with observed readiness) selects the local/offline route.

| Field | Meaning |
| --- | --- |
| `connected`, `controls` | Required |
| `status`, `detail` | Connection card text/reason |
| `waiting`, `scene`, `settings` | Lifecycle below |
| `lists` | Shared choices by name |
| `currentIssues` | Persistent issues `[{id,text,title?}]`. Id `unsupportedGame` (`CurrentIssue.unsupportedGame`): the installed or running game is not the supported build, also while it is closed. Its first argument is that build; Core shows its own text with both builds and a link to the modules |
| `notice` | `{text,tone}` for this action; `success`, `information`, `warning` (only warning shown on failure) |
| `shortcutFeedback` | Shortcut outcome |
| `connectionMode`, `sessionIssues` | With `session.observedReadiness` only |
| `gameVersion`, `runtimeRevision` | Short diagnostic identifiers |

### Control state

Absent control is unavailable. Use actual owner/effect evidence, not requested intent (see [module standard](game-module-standard.md)).

| Field | Meaning |
| --- | --- |
| `value` | Confirmed reading/setting; omit without a reading, shows `—`. Never invent a default |
| `issue` | Unavailable reason shared by control, lock, shortcut, search |
| `binding` | Exact owner/session/selection evidence, echoed unread on next action. Worker refuses stale binding; changes clear drafts and choices. No parameter overlap |
| `active` | Observed switch effect; connected ON without it is unconfirmed. Ownerless OFF cannot invent live false |
| `dormant` | ON, works but nothing to act on |
| `minimum`, `ceiling` | Dynamic bounds in command units for cards, maximumEdit and numbers. Percent cards use only minimum; no bounds override for percent rows/multipliers/speed |
| `capacity` | Whole count limit and displayed suffix. High declared maximum is fine for capacity-only counts |
| `maximum` | Vital maximum of released packs without maximumEdit |
| `detail` | Count-card note |
| `lockVisible:false` | Hide lock, e.g. linked card shows it |
| `readback` | Speed/relative `{kind,value?}` |
| `button`,`latched` | Action button override, e.g. installed plan now cancels |
| `subject` | Row without inputs: choice being acted on; requires binding unless issue |

Report the exact number. Unfocused cards and lists show every whole digit but at most six significant digits. Focused editors retain the exact reported text and compare against the exact initial draft; refuse edits to a value the editor cannot round-trip exactly. A numeric card without value or issue but with binding holds edits until the same owner’s first reading. Detached, without binding, send only if the command accepts offline intent. Exact locks behave likewise; `issue` blocks these paths.

For verified bounded first acquisition, card edits, maximumEdit and exact locks may report `preEntry:{token:UUID,phase:"awaitingOwner"|"eligibleOwner"}`. Only ordinary default-player/fixed domains qualify, with one verified compatible installation or verified current process, not an unproven profile or selected object. Awaiting: no value/binding. Same token becomes eligible only with actual connected native owner and nonempty binding. Submit at most one action per fresh accepted process receipt: confirm maximum before current, current before lock. Owner/lease/process replacement, lost authority, unknown outcome or cancellation retires intent. Genuine eligible unset settings may report `value:null,readback:{kind:"setting"}` to accept typed targets; confirm target before a lock.

Speed `value` is configured selection, with `readback.kind`: `coefficient` (game runs at value, connected default), `setting` (saved only, detached default), `previous`, `unavailable`, `configured` (separately observed speed in `readback.value`).

### Choices

Choice inputs/select rows report `choices` or `list` (shared list name). Each choice: `id`, `names` by language (native text) or localized `title`.

| Optional | Meaning |
| --- | --- |
| `detail`,`detailNames` | Muted notes; localized texts or `{language:[note]}` |
| `help`,`searchTerms` | Localized description, extra literal search names |
| `enabled:false` | Visible, refused |
| `count` | Quantity, displayed from two |
| `warnings` | Violated rules; marked but sent |
| `section`,`sectionNames` | Localized heading |
| `menu` | Localized submenu; one refused choice can refuse whole submenu |
| `button`,`destructive` | Override action button; only one choice input per row may do so |
| `latched` | Active plan; from row action's last choice input |
| `group` | Visible only for matching preceding input |
| `selected`,`inputEnabled` | Group default, or false for frozen installed choice; at most one of each per group |
| `repeatable` | For repeatableChoice |
| `browsable` | Name stays visible, action unavailable during scene load |

Report inputs by their own ID; an input issue blocks the action. Only the row may carry `binding`; Core refuses it on an input. `value` is the reading to change; unchanged inputs disable action. Report `selected` instead for default when there is no value to change. `inputEnabled:false` freezes `value` but permits e.g. cancel. A click is valid only while picks, button text, destructive and latched still match the shown button.

### Editor state

Report each input/action by ID.

- Opted-in top-level choice: `selectionOwner` is a nonempty object containing exact observed owner identity, never an action binding. Loss/change, vanished choice, freeze or latch ends retention; no numeric drafts/installed plans retain. On confirmed native rebuild, `selectionReplacement:{previous,successor}` may move only the exact former pick to its uniquely proven successor under that same owner/receipt, never a default `selected`.
- Dependent input `variants` keyed by owner choice: `{value,selected,choices or list,minimum,ceiling,inputEnabled,issue}`; `{omitted:true}` for nonapplicable optional input. `choiceOrder` lists the option IDs from lowest option to highest, not by ID spelling.
- Action `allowedSubjects` and `binding`: disable unless chosen subject is allowed. `subjectActions` overrides per subject: `button` or `buttonNames`, `latched`,`destructive`,`hidden`,`issue`.

### Resource state

Report `resource`:

| Field | Meaning |
| --- | --- |
| `items` | `{<item ID>:{value?,locked?,issue?,binding?}}`; missing value not zero |
| `missingIssue` | Reason for missing readings |
| `refreshNeeded` | One refresh, no timer retry; a `requiresTrustedTarget` read waits for Connect |
| `catalogVersion`,`catalog` | Worker catalog: both initially, then version alone until change. Version uniquely identifies whole catalog; refresh must return it for new connection |

An edit sends item params, constants, both bindings and value; parameter names must be distinct.

### Shortcut outcomes

Live toggle feedback is positive only if value and observed active match the request in the same accepted receipt, not merely a positive `shortcutFeedback` (`completed`,`enabled`,`disabled`,`deferred`,`unconfirmed`). Core gives a confirmed live toggle `enabled` or `disabled` from the value it requested; a pack reports a live Disable All as `disabled` (Core also recognizes an older Pack’s explicit `completed` tag on an accepted live receipt). Detached toggle is deferred except explicitly acknowledged saved OFF (`disabled`); connected ownerless saved intent remains deferred, not proof of live OFF. One-shot/Disable All supply their own effect evidence. Held speed key advances only on confirmed requested coefficient or configured readback.

## Connect and stay current

### Session

Only `refresh` is required. Command roles:

| Role | When sent |
| --- | --- |
| `refresh` | Worker startup, lifecycle signal or player request; never idle polling |
| `connect`,`disconnect` | Declare together; otherwise offline only |
| `launch` | Once per requested start, then await process; requires connect |
| `disableAll` | Player disables all |
| `quit` | App exit or pack replacement; required with `quitResetSettingsPaths` |
| `restore` | Replacement Worker gets prior settings; command only |
| `reacquire` | App gains ownership: reload saved settings and close old lease; command only; otherwise refresh |
| `runtimeReset` | Before read on connected runtimeReset signal, retire Worker runtime state; command only |
| `passiveRefresh`,`localDisconnect`,`localDisableAll`,`localQuit` | Below |

| Option | Effect |
| --- | --- |
| `observedReadiness:true` | Worker chooses connect/launch readiness. Report `connectionMode` (`attachable`,`launchOwned`,`offlineOnly`) and optional `sessionIssues` per refresh/connect/disconnect/launch/disableAll |
| `deferAutomaticConnectUntilReady:{ready,reset}` | Log lifecycle below |
| `refreshAfterSaveRestore:true` | Refresh once after restore |

### Commands that work without the game

Live packs must retain reads and local release when ownership/route is unavailable. Set `pureObservation:true` for every command that changes neither the game nor requested settings; never for hook installation or reapplication. A lost pure observation is a failed read.

| Role | Required | Command flags |
| --- | --- | --- |
| `session.passiveRefresh` | Unless every refresh qualifies | pure observation; no trusted target/ownership |
| `management.diagnostics.passive` | Unless diagnostics qualifies | same |
| `session.localDisconnect` | Always | Not pure; no trusted target/offline intent/ownership |
| `session.localDisableAll` | With disableAll | same, requires ownership |
| `session.localQuit` | With quit | same, requires ownership if quitResetSettingsPaths nonempty |

No offline alternatives. Local commands differ from normal session commands (may share one another); send nothing to game. Release local resources, clear settings for Disable All/Quit; preserve unresolved-action evidence, never claim game effects gone. Lost disableAll reply falls back to localDisableAll, not replay.

### Lifecycle

Connect on game appearance or request; after explicit Disconnect only the player reconnects to that process. Worker stop/process change drops state and refreshes. Respond to `connect` without waiting: `waiting:true` when no run or settings not yet applied. Core sends connect instead of refresh until connected; first connected waiting report retries once, not subsequent refreshes. With deferred readiness, never retry connected waiting.

[Lifecycle signals](../../Sources/Backend/State/WorkerLifecycle.swift) are not readings. `mainMenu`, `runtimeReset`, `roomTransitionStarted` retire scene controls, drafts, queued actions, late replies while retaining connection; coalesce to one subsequent read.

Log-driven `deferAutomaticConnectUntilReady`: disjoint `ready` (`bootReady`,`mainMenu`,`runtimeReady`,`roomLoaded`) and `reset` (`mainMenu`,`runtimeReset`,`roomTransitionStarted`). Automatic new-launch connection waits for ready, but manual connection may precede it; if log unavailable Core does not wait. Connected scene reset retains saved settings, reads on listed roomLoaded/runtimeReady. For missed signals report `scene:{phase:"ready",owners:{hero:…,room:…}}`, `{phase:"loading"}` or `{phase:"menu"}`: a manual refresh restores when identity changed or a previous refresh saw loading. Omit uncertain scene.

`settings` holds confirmed in-memory settings only, including pre-game choices; Core returns them unread via restore to replacement Worker of the same pack version.

## Show a page before it works

For previewing a proposed page ([new-module workflow](game-module-standard.md)), build a real disabled page:

- `module.json`: reference pack shape with game ID/name/targetApplication; omit supportedBuild/nativeLibraries/saveManagement.
- `commands.json`: `status` (pureObservation) and `planned`, neither trusted target/offline intent/ownership.
- `workbench.json`: complete proposed page, session refresh sends status, proposed controls send planned; resource editor has sample catalog, no refresh needed.
- Status reports disconnected with issue text on each proposed control/action. Refuse planned. Sample choices/selected, numeric selected, dependent variants (no input issue) allow browsing; resource.items empty. Label examples as such.

Build and drop the pack locally. Replace planned with working commands before merge; existing shipped controls remain working.

## Install, update and remove

Drop pack directory on Core or copy to `~/Library/Application Support/MacGamingTrainer/Modules`; unzip via Finder (Core refuses ZIP; Finder retains download mark). Core runs a verified `.active` copy; higher packVersion wins duplicates. [`TrainerPackStore`](../../Sources/Core/Pack/TrainerPackStore.swift) and [`TrainerPackLibrary`](../../Sources/Core/Pack/TrainerPackLibrary.swift) manage changes. Update/removal waits only for its own game: connected/starting/restart-required, in-flight request/save, open tool window or draft, uncleared unknown save outcome, or changed resident file while game runs. Declare all loaded nonreplaceable files in `hostCapabilities.residentResources`; builder adds native libraries.

New version on trial until Worker greeting. Startup failure rolls back; no retry of same content until App restart. If resident code differs rollback waits for game exit. First install has no fallback, stays visible with error; incomplete/incompatible pack cannot replace a working one. Game-ID settings/presets/backups stay outside pack and survive removal. Never open pack whose installation record is from a newer App.

## Try a pack

```sh
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir ContractFixtures/reference_pack --output /tmp/reference_pack
"$tool" verify-pack /tmp/reference_pack
```

Stage new inputs, build and drop directory on Core. Changed local content can retain packVersion; never replace released tag/archive.
