# Declared workbench of a game pack

A game pack carries no Swift UI. It declares its workbench as data, its Worker reports the state of that workbench, and Core renders both with the components every game page uses ([#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077)). The smallest working example is [`ContractFixtures/reference_pack`](../../ContractFixtures/reference_pack).

| Part | Owner | Source |
| --- | --- | --- |
| Which controls exist, their titles, icons, order and commands | Pack: `workbench.json` | [`GamePackWorkbench`](../../Sources/Core/Runtime/GamePackWorkbench.swift) |
| Values, availability and reasons | Pack Worker: the `workbench` field of a reply | [`WorkbenchState`](../../Sources/Core/Runtime/WorkbenchState.swift) |
| Rendering, focus, unsubmitted text, search, requests in flight | Core | [`Sources/Core/Pack`](../../Sources/Core/Pack) |
| Timeout, target trust, ownership and observation semantics of each command | Pack: `commands.json`, enforced by Core | [`TrainerCommandAdmission`](../../Sources/Core/Runtime/TrainerCommandAdmission.swift) |

Version 1 covers all four games but has not shipped in a released pack. It is frozen when the first pack is released; from then on, a change that an older Core cannot show needs a new `workbenchVersion`.

## Declare a workbench

Name the file in `module.json` and ship it, with both string tables, as `appResources`:

```json
"hostCapabilities": { "workbench": "workbench.json", "presentationKeyPrefix": "referencePack.", ... }
```

`workbench.json` has a `session`, `sections` and an optional `management`:

- `session.refresh` is required. `connect` and `disconnect` come together; without them the pack is offline only. `launch` starts the game and needs both. Core offers it while the game is not running, sends it once and then waits for the game's process. `disableAll` is optional. Core sends `quit` before the App quits, so the Worker can release what must not outlive it; a pack that declares `quitResetSettingsPaths` needs it. `restore` gives a new Worker the settings that only the last one knew and declares only a `command`; see [Connect and stay current](#connect-and-stay-current).
- A section has an `id`, a `title` key, an `icon` and `groups`. A group is `metrics` (number cards; `collapsed` ones appear when the player expands the section), `rows`, `acquisition` or `management`, which appears exactly once.
- An `action` names a command from `commands.json`, optional fixed `params`, and a `valueParam` when the control has a value to send. Its optional `offline` is sent instead while the state is not `connected`; a `command`, `params` or `valueParam` that `offline` leaves out is the same as when connected.
- Titles and help are keys of the pack's own tables. The only Host texts a pack may name are the three standard section titles (`GamePackWorkbench.hostTexts`). Icons are `TrainerSemanticIcon` names and tints are `TrainerMetricTint` names.
- Search finds a control by its title, its help and its section in every language. `searchTerms` on a metric or a row names further texts of the pack to search, such as "currency" for gold. They are never shown.

| Metric `style` | Shows |
| --- | --- |
| `count` (default) | A number, with an optional capacity from the state. `edit.count` sets its bounds. |
| `vital` | The current value and its maximum. `edit.count` changes the current value. |
| `percent` | A multiplier. It needs `edit.percent` and may have `help`. |

| Row `kind` | Does |
| --- | --- |
| `toggle` | Switches a feature. |
| `action` | Sends one request with a `button`. It may take one input, two choices, or a choice followed by a number. `"destructive": true` marks one that takes something away. |
| `select` | Sends a choice as soon as it is picked. |
| `percent` | Replaces the game's own percentage. Clearing it sends `reset`. |
| `speed` | Sets the game speed from 25% to 300%, as a factor. It is alone in its group and appears once. |

- `percent` declares `minimum`, `maximum` and `step` (default 1) as the player reads them. With `"factor": true` the command and the state carry 1.5 for 150%. `reset` is what an emptied field sends, in the unit of the command. The bounds and the step are checked with the editor itself: it has to hold them exactly and accept both bounds.
- An input is a `choice` or a `number` (with a `count`), each with its own `id` and the `param` that carries it. Nothing is sent until the action is. On an action row, `"retainsSelection": true` keeps its valid inputs for another invocation with the same owner. An option that disappears and a changed owner still retire the affected drafts. A repeatable action can send the same selection again; the Worker's admission still applies.
- `"sorted": true` on a `select` row or a `choice` input lists the choices by their names in the player's language. Without it they keep the Worker's order.
- An `acquisition` group holds one `action` as its `row` and shows a panel with a search field. The last input is the searched item; up to two before it are settings, which stay set after the action.
- `"shortcut": true` gives a toggle or an action a global shortcut. Core assigns the defaults in page order, stores changes under the game ID and the control ID, and shows them in Shortcut Settings. Game speed and `session.disableAll` always have their dedicated keys. Keep control IDs stable, or the player loses changed shortcuts.

### Management

The sheets and windows of the management group are Core's own. `management` says which of them the pack offers beside refreshing, disabling everything and shortcuts:

| Entry | Declares | Commands in `commands.json` |
| --- | --- | --- |
| `profiles` | `help`: what this game keeps in a profile | `list_profiles`, `save_profile`, `load_profile`, `delete_profile`, `manage_newer_profile` |
| `diagnostics` | `help`: what the checks look at | `diagnostics` |
| `maintenance` | Actions on the files of a stopped game | The command of each `action` |
| `saveEditor` | Optional `icons` by domain ID | `save_editor_` + `inventory`, `open`, `target`, `query`, `detail`, `stage`, `unstage`, `review`, `cancel`, `apply`, `close` |

Except for `maintenance`, these commands have the same names, parameters and replies in every pack. The Worker answers them with the shared `ProfileStore`, `WorkerDiagnosticsReport` and `WorkerSave`. Only `load_profile` changes what the page shows, so its reply also carries the complete `workbench`, next to the `profiles` and the `shortcuts` that were saved with the profile. If the Worker committed the durable profile but native replay failed, it returns that committed shortcut object beside its error-state workbench. Core applies this independent part even when the old target is no longer current; an ordinary refused load carries no committed shortcut object and leaves edits and keys alone. Core ignores a `shortcuts` object in the reply to any other command. Core keeps the player's shortcuts, hands them over when a profile is saved and applies them when it is loaded.

An entry can be used when the session would accept its first command: `list_profiles`, `diagnostics` or `save_editor_inventory`. The buttons of the profile sheet follow their own commands. After an unresolved mutation, an operation remains available whenever its own prerequisites are met; only affected writes or unavailable routes are refused with their actual reason. An independently committed preference or file operation is not a verified game-side effect. A loaded profile ends the edits, captured actions and held shortcuts that started before it.

A `maintenance` entry declares an `id`, a `title`, an `icon` and an `action` without `offline`. Use one for an operation that requires a stopped game, such as preparing or restoring its signature. Add a localized `confirm` message when the player must approve the operation. Each approval applies once to the current question. Canceling, replacing the question, hiding the page, quitting, switching owners or changing game processes invalidates it.

Core refuses the action during launch and while the game runs. It checks again before submitting the command. A request may wait in a queue, so the Worker must verify that the game is still stopped immediately before making changes. The Worker reports the control by ID with an `issue` when there is nothing to do and returns a complete `workbench` after the operation.

`saveEditor` can also offer to replace a damaged save. Declare `save_editor_preview_recovery` and `save_editor_confirm_recovery` together for that. Without them Core still shows which saves are damaged, but offers no recovery, even if the inventory names `recoveryTargets`.

Save Management follows from `saveManagement` in `module.json`, which `saveEditor` needs. A pack that manages saves without a `saveEditor` offers no editor for its backups either.

There are no conditions or expressions. If what a control may do depends on the game, the Worker decides and reports it.

The pack builder and Core run the same validation. An unknown field, icon, tint or command, a missing translation, a duplicate ID, or a newer `workbenchVersion` or string table refuses the whole pack.

## Report state

A reply that observes the game carries the complete state, never a patch:

```json
"workbench": {
  "connected": false,
  "status": {"key": "referencePack.status.offline"},
  "controls": {
    "enabled": {"value": true, "active": false},
    "gold": {"value": 125},
    "addGold": {"issue": {"key": "referencePack.issue.full", "arguments": ["9999"]}, "binding": {"expectedGold": 125}},
    "arrows": {"value": 5, "capacity": 20},
    "setQuality": {"binding": {"slot": "main"}},
    "quality": {"value": "plain", "list": "qualities"}
  },
  "lists": {
    "qualities": [{"id": "plain", "title": {"key": "referencePack.quality.plain"}}, ...]
  }
}
```

- `value` is what the game or the Worker last confirmed. Leave it out when there is no reading; Core shows `—` and never assumes a default. A requested value is not a reading. Core shows every digit of a number. One that its count or percentage editor could not read back unchanged stays visible but cannot be edited or sent.
- `active` says whether the game reports a switch's effect. `value` alone is only the player's choice: while the game is connected, a switch that is on without `active` shows that the game has not confirmed it. Add `dormant` if it works but has nothing to act on now, such as rapid fire without a ranged weapon. It then shows as waiting.
- `issue` is why the control cannot be used now. The control, its lock button, its shortcut and its search result all give this reason. A control the Worker leaves out is unavailable.
- `binding` returns unread with the control's next action. Put the run, item or profile the control describes in it, and refuse an action whose binding no longer matches. A binding cannot use a name already supplied by the declaration, an input or its value parameter. A changed binding retires what the player had typed or picked for that control; it cannot be sent to the new identity.
- `maximum` belongs to a vital and is shown with every digit, like a value. `capacity`, a whole number, is shown behind a count and limits what Core accepts for it, so a count that only its capacity limits can declare a high maximum. Core never rounds a capacity up. Below the declared minimum there is nothing to set, so the count is unavailable.
- `subject` is a choice that an `action` in `rows` without inputs is about to change, such as the next item to unlock. Core shows it before the button and refuses a report that has one anywhere else. Unless the control has an `issue`, it needs a `binding` that names the subject to the Worker. Another subject `id` counts as a changed binding.
- `choices` are the options of a `select` row or a choice input, in the order to show them. Send options that several controls share once, under `lists`, and name them with `list`. A choice has an `id` and either `names` by language, for text from the game, or a `title`. Optional are `detail` (short muted notes), `help` by language, `enabled: false` (shown but refused) and `group`: the choice shows only while the choice input before it has that option. Choices with the same `section` stand together under that heading, and `count` shows how many there are, from two on. `menu`, a name in both languages, puts a choice into the submenu of that name, with its sections; the closed picker then shows the submenu's name first. To refuse a whole submenu, list one refused choice in its place. `warnings` name rules of the game that an enabled choice breaks: Core marks them and still sends the choice. If one picker does different things, a choice can also carry the action's `button` title and `destructive`. Only one choice input of an action in `rows` can: Core refuses a report that puts them in both inputs or on any other control, such as a `select` row, an `acquisition` panel or a number, also through a shared list. A button does only what it showed: if another choice was picked since, an earlier click does nothing.

An input reports its own state under its own ID, and its `issue` also blocks the action. Only the `binding` of the row is sent, so a report with one on an input is refused. An input that disappears or appears retires what the player had set for the whole row, like a changed binding. Its `value` is the reading that the action would change, so the action stays off until the player changes one. If there is nothing to change, report what to start with as `selected`, such as the nearest exit or a level of 1. Core keeps a pick until its action is sent or its option disappears. A suggested or current choice counts as picked only while its option is shown and enabled, and a suggested number has to pass the declared bounds; otherwise the player chooses first.

Give the reply the target scope of what it describes: `process` or `observation` for a reading of the game, `independent` for settings that hold without it. Core drops a reply about an earlier game process and asks once more through `session.refresh`.

The Worker still validates every command. Declared bounds only let Core refuse a typo without a round trip.

Every successful workbench command returns the complete report. A missing or unreadable report invalidates the old readings. Greetings and unrelated management replies do not report the workbench.

Core drops the whole state when the Worker stops or the connected game process changes, then asks the next Worker through `session.refresh`.

### Connect and stay current

Core connects when the game appears or the player asks. `session.deferAutomaticConnectUntilReady` is an opt-in for a module whose existing Worker lifecycle reports a native boot barrier: automatic attachment of a newly launched process waits for readiness on that subscription, with the existing gate. Declare the typed `ready` and `reset` signal sets; a signal cannot be in both sets, and initial history or availability notifications cannot establish game readiness. Core consumes the pending attach only after queued lifecycle messages and the current reply settle. A connected module that needs to retire its Worker's runtime generation on a native reset declares `session.runtimeReset`; the command is sent before following reads and only on the actual reset signal. For an attached log-driven module, a native menu/reset/room-transition withdraws the old readings immediately. A declared room/runtime completion can authorize one new read; a queued reset remains admitted ahead of it, and neither pre-readiness acknowledgements nor app activation restore the retired controls. Manual attachment and a genuinely unavailable observation source preserve the ordinary route; an old subscription's readiness cannot authorize a replacement process. After the player disconnects, only the player connects to that process again, whatever the Worker answers. Until then Core sends `session.refresh` where it would connect, and the Connect button works also while the game is `waiting`. When Core quits or replaces the pack, it asks and connects no more; requests already sent still settle, and `session.quit` comes last.

- Report `waiting: true` while connecting is not finished: the game has no run to read yet, or settings still wait to be applied. It may stand beside `connected`. Meanwhile Core sends `session.connect` instead of a refresh, but not on a timer: when the game's process is found, when the Worker sends a [lifecycle signal](../../Sources/Backend/State/WorkerLifecycle.swift), when the App becomes active and when the player refreshes. A page that is already `connected` differs, because a repeated connect would write a refused setting again: Core sends `session.connect` once when a report newly says `waiting`, and a refresh only reads. The connection button shows `status` and gives `detail` as its reason. The Worker can therefore answer `connect` at once and never has to wait for the game.
- A lifecycle signal says that the game moved on. It carries no reading. After `mainMenu`, `runtimeReset` and `roomTransitionStarted` the last report describes a scene that has ended: Core drops its controls, what the player had typed or picked, actions still queued for the game and any reply to an earlier request about the game. The connection stays. The other signals say only that there is something new to read. Core then asks once for all signals that arrive during a request.
- A log can miss the line that a load is complete. A log-driven module may therefore add `scene` to a connected report: `{"phase": "ready", "owners": {"hero": "…", "room": "…"}}` with identities of what owns a playable scene, `{"phase": "loading"}` while the game loads and nothing owns it, or `{"phase": "menu"}`. While Core waits for the completion signal, the player's own refresh restores the page only if an identity differs from the scene that ended, or if an earlier refresh saw the load. A menu forgets that load. Leave `scene` out whenever it is not certain; such a report changes nothing. Core never asks for this by itself.
- An accepted connected report may include `gameVersion` and `runtimeRevision`, short version identifiers for the current session's existing diagnostic record. The Host does not record arbitrary payload text as identity. A module needing a readback after Core's Save restoration opts into `session.refreshAfterSaveRestore`: one existing refresh follows a confirmed successful restore, not a refused request or an idle timer.
- **Pure observations:** declare `pureObservation: true` in `commands.json` for every genuinely read-only command that cannot submit a game mutation or user-requested durable edit. Local observation/cache retirement and a read-only preview can still be observations. Leave it false (the default) for actions that change user intent or submit effects, including a status command that installs hooks or reapplies settings. The flag changes lost-response classification, not target ownership or trust admission; pure observations cannot support offline edits. An observation failure withdraws or marks its readings unavailable without creating a new unknown mutation or settling an earlier one.
- **Passive observation route:** every live-capable workbench (`session.connect`) must provide a refresh that remains available without a trusted live target or target ownership. If both the live and offline requests of the ordinary `session.refresh` are pure observations and require neither trust nor ownership, reuse it; otherwise declare `session.passiveRefresh`. Apply the same rule to `management.diagnostics` when offered: either its ordinary `diagnostics` command qualifies or declare `management.diagnostics.passive`, with the same shared diagnostics response envelope. Explicit passive actions have no offline alternative and name commands with `pureObservation: true`, `requiresTrustedTarget: false`, `requiresTargetOwnership: false` and `supportsOfflineIntent: false`. Core selects the passive route when ownership or transport makes the ordinary route unavailable, even if the last live report said connected. No additional periodic observation is introduced.
- **Local release:** a live-capable workbench must declare `session.localDisconnect`, and `session.localDisableAll` and `session.localQuit` whenever their matching normal roles are offered. Each names a local-only command distinct from every normal session command (including offline alternatives); it has no offline alternative, requires neither a trusted target nor offline-intent admission, and is not a pure observation. Local Disconnect requires no target ownership. Local Disable All requires ownership of the desired settings. Local Quit requires ownership when `quitResetSettingsPaths` is declared nonempty; otherwise its ownership rule follows the actual intent it clears. Local roles may share a command when their local behavior is the same. Release local following/lease ownership and preserve original unresolved action evidence. Clear future/durable enable intent for Disable All or Quit according to the game's contract without replaying the native reset; report game-side effect removal only when verified. When normal Disable All loses its receipt, Core must not restore previous enabled settings; it may finish the idempotent local intent clear without resubmitting the native operation.
- These are current v1 pack-validation requirements, not optional capabilities or new transport versions. The existing validator checks the declared routes at build/verify/install; an earlier live pack missing an applicable route or required admission metadata must be rebuilt and updated with the matching Core contract. Offline-only workbenches do not need live-session fallback roles; packs without a workbench remain valid. Explicitly declared passive or local actions must still satisfy their command rules.
- Optional `session.reacquire` (only a command) runs when the Host actually gains target ownership after losing access to another Host. Core first retires its old readings and edits; the Worker can reload durable settings and close an obsolete lease. This is not a startup request, ordinary refresh or polling mechanism. Packs without it use their existing refresh behavior.
- `settings` are what the Worker keeps only in memory and would lose, such as the switches chosen before the game runs. Core does not read them. If a new Worker replaces one that stopped, Core sends the last reported `settings` back through `session.restore`, before anything else. They are settings a Worker had confirmed and the player has not since cleared. An unresolved request is not repeated or promoted to a confirmed setting, and settings scoped to a retired owner are not restored. Another version of the pack starts without them.

## Install, update and remove

The player drops a pack on the window or copies it into `~/Library/Application Support/MacGamingTrainer/Modules`. That folder is what is installed. Core never runs a pack from there: [`TrainerPackStore`](../../Sources/Core/Pack/TrainerPackStore.swift) verifies an item, copies it to `Modules/.active` and verifies the copy, so replacing or deleting an item cannot change a version in use. A ZIP is refused with a note to open it in Finder: Core does not unpack anything, because files that Finder unpacks stay marked as downloaded.

[`TrainerPackLibrary`](../../Sources/Core/Pack/TrainerPackLibrary.swift) follows the folder. A change waits for its own game only, and the Modules sheet says for what:

- the game is connected, a request or save operation is running, a launched game has not appeared yet, or unresolved native action evidence or transport state requires the current pack to stay for safe reconciliation;
- one of the game's tool windows is open, or the player is editing a field on its page;
- the outcome of a save write is unknown and the player has not cleared that warning in Save Management. Only the version in use keeps it, in memory;
- the update changes a file in `residentResources` while the game runs. The builder lists every native library there. A module adds other files that a running game loads and that cannot be replaced in place, such as a script, in `hostCapabilities.residentResources`. This also holds after the App restarts.

Page, texts and Worker change together. Core records a new version before it opens, so a restarted App opens the version that a running game may already hold. If the record or the copy cannot be written, the version in use stays; Core tries again when the folder changes or the App becomes active. The same goes for a Modules folder that cannot be listed: it is not an empty one, so every game and its copies stay. A launch opens the games once the folder can be listed.

Every new version is on trial until its Worker has greeted Core and Core has recorded that; until then the previous copy and its text prefix stay reserved. A restart continues the trial. If the Worker does not start, the previous version returns and that content is not tried again until the App restarts. If in-game code differs, returning waits until a running game exits: the game may hold that code from an earlier run of the App, or from another version on trial with the same code. A first installation has no version to return to: the game stays visible with its error and is not recorded as working.

An incomplete or incompatible item never replaces a working version. If a newer App wrote a game's record, this App leaves the record and its copies as they are and does not open the pack. Removing a pack keeps the game's settings, presets and backups, because they are stored by game ID outside the pack.

## Try a pack

```sh
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir ContractFixtures/reference_pack --output /tmp/reference_pack
```

Drop `/tmp/reference_pack` on the Core App. Rebuild and drop the verified directory again for a local development update; Core recognizes changed content even at the same declared pack version. Published tags and archives remain immutable.

### Offline file transforms

`management.fileTransform` declares one file editor. Its `catalog` and `export` name commands in the module's command contract. Core provides the file/directory pickers, localized tool window, Boolean/integer/factor editors, draft, preview and receipt; the pack supplies its `labels` localization prefix (including its final dot), semantic `icon`, ordered `categories` (id/title/icon), and `ruleIcons`. The Worker owns all source decoding, validation, preview and file output. There are no executable layout or scripting hooks.

Catalog input is `{source}`; it returns `{sourcePath,rules}`. A rule has `id,category,titleKey,kind,value`; numeric rules add minimum/maximum, factor rules add percentPresentation. Preview of a nonempty draft uses the same command with `preview` set to typed changes; the receipt carries sourcePath, changed counts and examples by rule. Export sends `{source,destination,changes}` to the other command and receives `{folder,changed}`. Catalog, preview and export receipts must echo the selected source path byte-for-byte; a receipt cannot redirect the next operation to another file. Preview is optional. The editor displays a preview only for the matching source and unchanged draft, never modifies the input archive, and displays an output-folder receipt only after a successful export.

### Independent maximum and lock on a metric

A vital can declare `maximumEdit: {id, count, action}`. When present its maximum comes from the named control’s `value`, not from the current control’s `maximum`. It owns its own draft, bounds, admission, opaque binding and receipt. Without it, `maximum` stays a read-only label. Count and percent metrics may report a numeric `minimum` in command units (e.g. 0.01 for 1% on a factor). Counts may also report integer `capacity`. Narrower live limits apply to both text and commands. An unrepresentable floor does not authorize an edit.

A numeric card can declare `lock: {id, action}` instead of referencing a feature row. The lock reports a separate Boolean `value` (confirmed selection), `active` (actual effect), optional `issue` and `binding`. Both forms render a single lock button, never an additional toggle row. Omitted controls are unavailable, not zero or off; changing a binding invalidates interactions intended for its previous owner. Numeric edits, maximum edits and exact locks may additionally report `preEntry:{token:UUID,phase:"awaitingOwner"|"eligibleOwner"}` only for a positively verified bounded first acquisition (ordinary fixed-domain local draft, never a selected future object). Awaiting has no value or native binding; the same token becomes eligible only with a genuine connected native owner and nonempty binding, and Core submits at most one action per fresh accepted process receipt, maximum before current before lock, each confirmed by readback. Loss or change of the verified process/lease/context/owner retires that token. A real eligible setting may explicitly report `value:null,readback:{kind:"setting"}` when no configured target exists; it can accept a typed value, never a lock before the value is confirmed.

### Installed action plans

A one-shot action can report a localized button label (`Control.button`) and a
`latched` state, for example while an installed plan can be cancelled. When the
state belongs to a particular option, the action uses the last choice input's
selected option's `latched` state. A row-wide label or latch overrides the
corresponding option field. Either the row or the chosen option can mark the
button as destructive. A click is refused if the selected IDs, effective label,
destructive role or latch have changed since the button was drawn. Numeric
drafts stay editable through a presentation change. An input
may set `inputEnabled: false` to freeze its acknowledged `value` without
making the action itself unavailable. A suggested `selected` default is not
an acknowledged value: without a reported value the action cannot be sent.
This permits cancellation using the same value and opaque row binding.
On a dependent choice input, a group can mark exactly one choice with
`selected: true` as the Worker's suggestion when neither a valid draft nor a
reported control selection exists. A group can instead mark its actual
installed choice with `inputEnabled: false` on that choice, freezing only
that group's picker and sending the acknowledged ID for cancellation,
not a suggested default. Missing, ambiguous, refused or hidden markers
never authorize a new selection. Other groups remain editable. A dependent picker may use the same ID in
different explicit groups (not twice in one group or across a grouped and
an ungrouped choice); the current group determines its presentation and
action. Search and native callbacks retain that group identity.
A frozen input does not accept drafts or
revive an old native callback; a changed binding or freeze state retires the
row's editing generation. The Worker still owns all lease and command
admission. A choice followed by a number uses the existing picker and fixed
numeric editor in the same shared action row.

Percent `step` is measured in displayed percentage points: omission preserves the one-point editor, a positive number sets that increment, and null enables continuous input. `meaning` defaults to relativeScale; cappedScale, coefficientOverride, absoluteProbability and addedPoints preserve the native numeric meaning (addedPoints are not factor units).

A speed row can declare `percent:{minimum,maximum,step,factor:true,reset}` to use its actual typed bounds and reset for text edits and shortcuts. The quick slider keeps the existing 10–500% anchors for a wider range, clipping to narrower bounds; omission preserves the original 25–300% speed editor. A report can separately declare `readback:{kind:"setting"|"coefficient"|"previous"|"unavailable"}` or `{kind:"configured",value:<separately observed coefficient>}`. Absence of the latter reading shows a dash, not the configured setting.

A toggle can declare `multiplier:{id,percent,preset,action,resetTitle?}` to keep its existing toggle identity and a separate editable percentage. The preset is a placeholder in command units; reset is independently validated and only shows a button when its localized resetTitle is present. A native probability override's explicit `reset:null` sends null, distinct from zero; the Worker must report `value:null` for a currently native setting. An omitted control is unavailable.

Metric `style:"stat"` uses existing statistic cards. Optional unit is count, seconds or perSecond when count bounds are used; percentage bounds declare their own unit. Clock cards use seconds or minutes:seconds and display minutes:seconds. A relative stat may declare `relative:{measurement,resetTitle,clearTitle,clear:{id,action}}`; the measurement receives the independent configured-readback coefficient, reset uses the declared numeric reset, clear has its own receipt binding. A percent metric without a lock can display its existing reset button with a localized resetTitle. Count or max edits can receive a non-presented exact `ceiling`, while counter `detail` supplies a localized current annotation. Metric groups optionally declare integer `columns` 1–5, default four.

An ordinary action without inputs or a shortcut may declare `confirmation:{title,message}`; the native confirmation is retired if its target identity changes. A percent row may declare a separate `pairedAction:{id,button,action,help?,shortcut?,shortcutTitle?}`. The native button commits only its focused field; the action runs after a matching successful probability receipt with current original owners, never after refusal or a changed world. A shortcutTitle identifies an action whose button uses a shared label; omission uses its parent row’s title.

### Stable shortcut layout and outcomes

A workbench may declare `shortcuts: {slots, storageVersion, actionPrefix?, aliases?, retired?}`. Slots list every shortcut action in its released physical order, plus `decreaseGameSpeed`, `increaseGameSpeed` and `disableAll` when offered. A null slot is vacant; the dedicated shortcuts do not consume a general slot. Omitting the declaration retains v1 page-order allocation. The stored layout version and optional `shortcut.action.` prefix preserve existing module-scoped preferences; canonical keys take precedence over aliases, also over an alias of another action, and retired keys are cleaned only from a readable layout. An alias whose chord another action uses is not imported and stays stored until the chord is free or the player resets the shortcuts. Alias imports use the same action IDs in Profiles. An optional `legacyProfileDefaults` array of frozen action-to-chord tables identifies a released unversioned full Profile and avoids importing its derived defaults as custom overrides. Chords use keyCode/modifiers/keyLabel. No pack may read or write another namespace or an old global UserDefaults domain.

For a command triggered by a shortcut, the Worker may put `shortcutFeedback` in that reply's workbench: `completed`, `enabled`, `disabled`, `deferred`, or `unconfirmed`. Core never treats a connected process as proof that an effect happened. Without an explicit outcome it can confirm a toggle only from the same receipt's matching desired and active Booleans; detached intent is deferred, and unknown outcomes have distinct feedback. Retired target replies stay silent. A held speed shortcut advances only when the current receipt confirms the requested effective coefficient. A detached or otherwise deferred first tap may save its target and play deferred feedback, but it neither advances the hold nor presents a successful speed-target notice. An explicit completion cannot make a setting-only, unavailable, previous, or mismatched configured reading effective; older reports may carry the coefficient in value without a separate readback field. Declare optional `shortcuts.speedPrecision: "float32"` when that game reports a native single-precision coefficient. Other speed readings compare exactly. Unknown or missing effect confirmation cannot advance the held shortcut.

A toggle may instead declare `options:[Row]`, with one or two ordinary toggle options (without shortcuts or nesting) followed by one ordinary select. Core renders the existing compact checkbox group, picker, shortcut and main toggle in one native row. Each option keeps its original ID, separate action binding, availability, receipt and search terms. The main row must not also declare a multiplier.

A named `maximumEdit` or `multiplier` may declare localized `title`, optional `help`, and `searchTerms`. This gives that existing input its own search entry, using its actual admission and value availability. Selection navigates the parent section, without editing a value or sending a command. Omission adds no secondary result; help and search terms require a title.


### Choice editors

A group `{"kind":"editor","editor":{…}}` puts one to five `inputs` and one to six `actions` on one card. An action names the inputs it sends in `inputIDs`, the one it acts on in `subject`, and the ones it edits in `changes`. The optional `searchInput` is the choice that the card's search field filters.

The required `layout` says which of them belong together, by their IDs:

```json
"layout": {
  "header": ["effect"],
  "rows": [["level", "setLevel", "rarity", "setRarity", "remove"], ["uses", "setUses"]]
}
```

- `header` lists the inputs that stand beside the title. It takes no actions and may be left out.
- Each entry of `rows` is one line. Place every input and every action exactly once.
- An action whose `changes` name a single input stands right after that input, in the same row.

A pack declares no widths. Core draws two choices followed only by actions as a pair of pickers that share the line, and every other row as compact captions, fields and buttons at the trailing edge. The first row and rows containing a subject, search choice or its owner selector are reachable before any subject is picked; other rows appear once a subject for one of their controls is picked. An input that the Worker omits and an action that it hides take no space. A line wraps only when the page is too narrow for it, and an input then stays with its own action.

### Resource editors

A group `{"kind":"resourceEditor","editor":{…}}` declares an `id`, localized `title`, semantic `icon`, a numeric `count` contract, and an `action` with a value parameter. It may declare a separate Boolean `lock` action, `lockedText`, `initialItem`, and `preferReported`. Core renders the common native grouped selector, localized descriptions, count field and optional lock. Choosing an item or filtering the list writes nothing.

A static `catalog` names a sealed pack resource. It contains ordered `groups` with id/names and ordered `items` with id/group/names, optional descriptions/icon, and distinct typed `params` identifying the native item. Both languages, `en` and `zh-CN`, are required. The catalog is retained from the verified declaration; no command reads it from disk again. A dynamic editor omits the path and declares a distinct `refresh` command; its Worker supplies the same catalog object and `catalogVersion` with the first available observation and whenever the definitions change. Later reports from the same verified owner may carry only the version. After Worker or target replacement, even a repeated version must renew the directory; last-known names alone never authorize an edit. The explicit refresh must be able to return the complete catalog even if the Worker already sent it to an earlier Host.

The editor's control reports `resource:{items:{<id>:{value?,locked?,issue?,binding?}},catalogVersion?,catalog?,refreshNeeded?,missingIssue?}`. A missing reading is not zero; unknown locks are disabled. Reported values are authoritative, including an explicit zero. Core combines the verified item's typed parameters with declared constants, the panel binding, the item's binding and the submitted value, rejecting overlapping keys. New target, catalog or item-owner bindings retire old drafts. For an observation that needs a cache or inventory read, the editor's declared refresh runs once, coalesced, after the current admitted receipt; a failed read waits for the next eligible observation. There is no recurring timer or idle read. The Worker remains responsible for checking the returned native binding before any write.


### Observed session readiness and feedback

A pack whose connection or launch availability depends on its Worker can declare
`session.observedReadiness: true`. Its complete reports carry `connectionMode`
(`attachable`, `launchOwned`, or `offlineOnly`) and may carry `sessionIssues`,
a dictionary of localized refusal tokens keyed by the declared session roles
`refresh`, `connect`, `disconnect`, `launch`, and `disableAll`. Before a current
observation, the opted-in pack cannot authorize attachment or launch. Process
lifetime and activation events can refresh readiness; an idle connected pack
does not acquire a recurring timer. The Worker still verifies every actual command.

A report may carry persistent `currentIssues` (`[{id,text}]`) and, on a successful
action receipt, a `notice:{text,tone}` with `success` or `information`. Core presents
these through its existing issue and feedback surface; a stale receipt never
presents a notice or reauthorizes the connection. A metric may report
`lockVisible:false` to omit the declared lock on that card when one linked
feature is displayed on another current metric. A visibility change retires
captured metric-control interactions. Other packs keep the existing defaults.
