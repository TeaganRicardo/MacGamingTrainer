# Declared workbench of a game pack

A game pack carries no Swift UI. It declares its controls as data, its Worker reports their state, and Core renders both with the components every game page uses. Start from [`ContractFixtures/reference_pack`](../../ContractFixtures/reference_pack), the smallest working example.

| Part | Owner | Source |
| --- | --- | --- |
| Which controls exist, their titles, icons, order and commands | `workbench.json` | [`GamePackWorkbench`](../../Sources/Core/Runtime/GamePackWorkbench.swift) |
| Values, availability and reasons | The Worker: `workbench` in a reply | [`WorkbenchState`](../../Sources/Core/Runtime/WorkbenchState.swift), also compiled into every Worker |
| Drawing, focus, unsent text, search, requests in flight | Core | [`Sources/Core/Pack`](../../Sources/Core/Pack) |
| Timeout, target trust and ownership of each command | `commands.json` | [`TrainerCommandAdmission`](../../Sources/Core/Runtime/TrainerCommandAdmission.swift) |

A declaration has no conditions or expressions. If what a control may do depends on the game, the Worker decides and reports it.

`workbenchVersion` is 1. Until the first standalone pack is released ([#2267](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2267)), change version 1 in place. After that, a change that an older Core cannot show needs a new version.

The pack builder and Core run the same validation: an unknown field, an undeclared command or a missing translation refuses the whole pack and says why. In a Worker report Core ignores a field it does not know, so a misspelled one fails silently.

## Declare the page

Name the file in `module.json` as `hostCapabilities.workbench`, and ship it with both string tables (`<id>.en.json`, `<id>.zh-CN.json`) as `appResources`. The top level has `workbenchVersion`, [`session`](#session), `sections`, and optionally [`management`](#management) and [`shortcuts`](#shortcuts).

A section has `id`, `title`, `icon`, `groups` and optionally `"separated": true` for a divider above it in the sidebar. Titles, help, buttons and search terms are keys of the pack's own tables; the only Host texts it may name are the three in `GamePackWorkbench.hostTexts`. Icons are [`TrainerSemanticIcon`](../../Sources/Core/UI/TrainerSemanticIcon.swift) names.

| Group `kind` | Holds |
| --- | --- |
| `metrics` | `metrics`, a grid of [number cards](#number-cards). Optional `columns` (1–5, default 4) and `collapsed`, which hides them until the player expands the section |
| `rows` | [`rows`](#rows) |
| `acquisition` | One `action` row as `row`, drawn as a panel with a search field. Its last input is the searched item, a choice; up to two before it are settings. All inputs stay set after the action |
| `editor` | A [choice editor](#choice-editors) |
| `resourceEditor` | A [resource editor](#resource-editors) |
| `management` | Core's own management actions. Declare it exactly once |

### Actions

An `action` says what a control sends:

```json
"action": {"command": "set_value", "params": {"field": "gold"}, "valueParam": "value",
           "offline": {"command": "save_gold"}}
```

`params` are constants (whole numbers, strings, Booleans). `valueParam` names the parameter for the control's value; a control without a value has none. `offline` is sent instead while the report is not `connected` and inherits whatever it leaves out. Declared bounds only let Core refuse a typo early, so the Worker still validates every command.

Control IDs are unique across the page. Shortcuts are stored under them, so renaming a released one loses the player's key unless you declare an [alias](#shortcuts).

### Number cards

A metric needs `id`, `title` and `icon`. Without `edit` it only shows a reading.

| `style` | Shows and edits |
| --- | --- |
| `count` (default) | A number, `edit.count` |
| `vital` | A current value and its maximum. `edit.count` changes the current value |
| `percent` | A multiplier, `edit.percent` (required) |
| `stat` | A statistic. `edit.percent`, or `edit.count` with the card's own `unit`: `count` (default), `seconds` or `perSecond` |
| `clock` | Whole seconds as minutes:seconds, `edit.count` with a maximum up to 999999 |

| Optional field | Does |
| --- | --- |
| `tint` | A [`TrainerMetricTint`](../../Sources/Core/UI/TrainerMetricTint.swift) name |
| `help`, `searchTerms` | Hover text; further texts to search, never shown |
| `feature` | The ID of a toggle that the card's lock button repeats |
| `lock: {id, action}` | A lock with its own state, instead of `feature`. The action sends a Boolean |
| `maximumEdit: {id, count, action}` | For `vital`: an editable maximum. It reports under its own ID, not through the card's `maximum`. With a `title` (and `help`, `searchTerms`) it gets its own search result |
| `resetTitle` | For `percent`: a context menu entry that sends `reset`, which must be a value the player could type |
| `relative: {measurement, resetTitle, clearTitle, clear: {id, action}}` | For a percent `stat` with a `reset`: a context menu that shows the measured value, resets the card or sends the `clear` action. The measured value is the card's `readback` of kind `configured` |
| `edit.receiptFeedback: {waiting, saved, applied}` | For percentages: texts for an edit that runs, was saved offline or was applied live. Each gets the card's title and the percentage |

`count` has `minimum`, `maximum` and `whole` (default true). `percent` has:

| Field | Meaning |
| --- | --- |
| `minimum`, `maximum` | As the player reads them: 150 means 150% |
| `step` | Displayed percentage points between allowed values, default 1. `null` allows any value |
| `factor` | `true` if the command and the state carry 1.5 for 150%. Default false |
| `reset` | What an emptied field sends, in the unit of the command. Rows need it |
| `meaning` | `relativeScale` (default), `cappedScale`, `coefficientOverride`, `absoluteProbability`, or `addedPoints` (number cards only, never with `factor`) |

### Rows

A row has `kind`, `id`, `title`, `icon`, `action`, and optionally `help` and `searchTerms`.

| `kind` | Does | Own fields |
| --- | --- | --- |
| `toggle` | Switches a feature | `shortcut`, and `multiplier` or `options` |
| `action` | Sends one request | `button` (required), `inputs`, `shortcut`, `destructive`, `confirmation`, `retainsSelection`, `repeatable`, `repeatableChoice` |
| `select` | Sends a choice as soon as it is picked | `sorted` |
| `percent` | Replaces the game's own percentage until it is cleared | `percent` with `reset`, `pairedAction` |
| `speed` | Sets the game speed as a factor. At most one, alone in its group | `percent` |

- `multiplier: {id, percent, preset, action, resetTitle?}` puts an editable percentage beside a toggle and reports under its own ID. `preset` is the placeholder, in the unit of the command; `resetTitle` adds a reset button. It can have its own search result, like `maximumEdit`.
- `options` puts one or two plain toggles and then one `select` into the toggle's row.
- In a `percent` row, `"reset": null` is for a game that has its own rate until it is overridden: clearing the field sends `null`, and the Worker reports `"value": null` while the game's own rate applies. A missing `value` means no reading.
- `pairedAction: {id, button, action, help?, shortcut?, shortcutTitle?}` adds a button such as "Generate" to a `percent` row. If the player presses it while editing, Core first sends the percentage and runs the action only after a report confirms it.
- `speed` without `percent` accepts 25% to 300%. With one it accepts the declared range, which needs `factor: true` and a `reset`; the slider then covers its part between 10% and 500%.
- `"destructive": true` marks an action that takes something away. `confirmation: {title, message}` asks first; it needs an action without inputs or shortcut.
- After an action its inputs are cleared. An action whose inputs all equal the reported values is refused. `"retainsSelection": true` keeps them and lets the player send the same again.
- `"repeatable": true` lets the player press again while the last request is still queued. `repeatableChoice` names a choice input instead, and only options reported as `repeatable` allow it. Both need a connected report with a `binding` and a command that requires a trusted target.

### Inputs

An action row takes one input, two choices, or a choice followed by a number. Nothing is sent until the action is. An input has `kind` (`choice`, or `number` with a `count`), `id`, `title` and `param`, the parameter that carries it. `"sorted": true` on a choice or a `select` row lists the options by name in the player's language; otherwise they keep the Worker's order. A leading choice can declare `retainChoice` with the same observed-owner rule as a top-level editor choice. A pack using either form requires `owner_retained_choice_v1`.

### Choice editors

A group `{"kind": "editor", "editor": {…}}` puts up to five `inputs` per subject and one to six `actions` on one card, with an `id`, a `title`, an `icon` and optional `searchTerms`. `searchInput` names the choice that the card's search field filters.

| Action field | Meaning |
| --- | --- |
| `id`, `button`, `action` | As in a row. `help`, `searchTerms`, `destructive` and `repeatable` are optional |
| `inputIDs` | The inputs it sends |
| `subject` | The choice it acts on. The Worker must allow each subject, see [Editor state](#editor-state) |
| `changes` | The inputs it edits. If they all still show their reading, the action is refused |
| `confirmAdjustment` | A button text for a second press, needed after Core had to replace a retained choice |

| Extra input field | Meaning |
| --- | --- |
| `dependsOn` | An earlier choice that decides this input's options and value |
| `optional` | The Worker may leave the input out for some choices |
| `retainChoice` | For a dependent choice: keep the player's pick when the owner changes, or take the next lower option in `choiceOrder`, else the lowest. For a top-level choice: keep the exact still-available picked option only within its reported `selectionOwner` (no shared preference or fallback order) |
| `preference` | A name under which several editors share one retained choice |

The required `layout` places every input and every action exactly once:

```json
"layout": {
  "header": ["effect"],
  "rows": [["level", "setLevel", "rarity", "setRarity", "remove"], ["uses", "setUses"]]
}
```

`header` holds inputs beside the title. Each entry of `rows` is one line. An action whose `changes` name a single input stands right after that input. Until a subject is picked it shows the first line and the lines that hold a subject, the searched choice or their owners. An omitted input or a hidden action takes no space.

When several acquisition routes belong on **one card**, declare their separate choices and actions in that editor. Set `layout.settingsSubject` to the initial action subject. Header inputs with the same command parameter share one visible slot; picking another route changes its settings, not its neighbors’ selections. An unsupported header setting remains disabled, never sent. A line of settings belonging only to the inactive route is hidden. Numeric header drafts retire when the subject changes; when `layout.confirmSettingsChange` is true, switching to a different set of settings by pressing another action uses its `confirmAdjustment` before sending. Otherwise the existing retained-choice adjustment confirmation applies. Packs using this layout require `editor_subject_settings_v1`; existing layouts do not.

### Resource editors

A group `{"kind": "resourceEditor", "editor": {…}}` is a picker with an amount and an optional lock for each item, for games with many counted resources. It has `id`, `title`, `icon`, `count` and an `action` with a `valueParam`, and optionally:

| Field | Meaning |
| --- | --- |
| `catalog` | The path of a shipped JSON catalog. Leave it out if the Worker supplies the catalog |
| `refresh` | A command that reads catalog and amounts, used for nothing else on the page. Required without `catalog` |
| `lock`, `lockedText` | An action that sends a Boolean, and the note shown beside a locked item |
| `initialItem`, `preferReported` | The first selection; prefer items that have a reading |

A catalog lists `groups` (`id`, `names`) and `items` (`id`, `group`, `names`, `params`, optional `descriptions` and `icon`) in display order. Names carry both `en` and `zh-CN`. `params` identify the item to the game and are sent with its edits.

### Management

`management` says which of Core's own sheets the pack offers, beside refreshing, disabling everything and shortcuts:

| Entry | Declares | Commands in `commands.json` |
| --- | --- | --- |
| `profiles` | `help`: what this game keeps in a profile | `list_profiles`, `save_profile`, `load_profile`, `delete_profile`, `manage_newer_profile` |
| `diagnostics` | `help`: what the checks look at; optional [`passive`](#commands-that-work-without-the-game) | `diagnostics` |
| `saveEditor` | Optional `icons` by domain ID. Needs `saveManagement` in `module.json` | `save_editor_` + `inventory`, `open`, `target`, `query`, `detail`, `stage`, `unstage`, `review`, `cancel`, `apply`, `close` |
| `maintenance` | A list of `{id, title, icon, action, confirm?}` | The command of each `action` |
| `fileTransform` | An editor for one offline file | Its `catalog` and `export` |

Profiles, diagnostics and the Save Editor use the same names, parameters and replies in every pack. Answer them with the shared `ProfileStore`, `WorkerDiagnosticsReport` and `WorkerSave`.

- `load_profile` also returns the complete `workbench`, next to the `profiles` and the `shortcuts` that `save_profile` was given. If the profile was committed but applying it to the game failed, return those `shortcuts` in the failure's state too: Core applies them on their own. An ordinary refusal carries none.
- To offer replacing a damaged save, declare `save_editor_preview_recovery` and `save_editor_confirm_recovery` together.
- `maintenance` is for work on the files of a stopped game, such as preparing its signature. Core refuses it while the game runs or starts, and asks first if there is a `confirm` text. The request can wait in a queue, so the Worker must check again that the game is stopped right before it changes anything. Report an `issue` under the entry's ID when there is nothing to do.

`fileTransform` edits the rules of one source file and exports the result to a folder the player picks. The Worker never changes the source. The entry declares `catalog` and `export`, an `icon`, ordered `categories` (`id`, `title`, `icon`), `ruleIcons` by rule ID and `labels`, a prefix ending in a dot for the texts listed in `FileTransform.roles`.

| Request | Reply |
| --- | --- |
| `catalog` with `{source}` | `{sourcePath, rules}`. A rule has `id`, `category`, `titleKey`, `value` and `kind`: `boolean`, `integer` (with `minimum`, `maximum`) or `number`, a factor (with bounds and `percentPresentation`: `scale`, `chance` or `discount`) |
| `catalog` with `{source, preview}` | `{sourcePath, changed, examples}`. By rule ID, `changed` holds the number of places the rule changes and `examples` one `{before, after}` pair of strings |
| `export` with `{source, destination, changes}` | `{sourcePath, folder, changed}`, with `changed` as above |

`preview` and `changes` map rule IDs to new values. Core refuses a reply whose `sourcePath` is not exactly the requested one. Return `folder` as an absolute path to an existing directory at or inside the selected destination. Core resolves symbolic links before showing the receipt and checks the location again before revealing it in Finder.

### Shortcuts

`"shortcut": true` gives a toggle, an action or a paired action a global shortcut. Core assigns the defaults in page order, stores changes under the game ID and the control ID, and shows them in Shortcut Settings. Game speed has its own default keys. The key of `session.disableAll` is fixed.

Declare a top-level `shortcuts` once players have shortcuts to keep, so that moving a control on the page does not move its default key:

| Field | Meaning |
| --- | --- |
| `slots` | Every shortcut in its released order, with `decreaseGameSpeed`, `increaseGameSpeed` and `disableAll` when offered. `null` keeps a place free |
| `storageVersion` | The version of the stored layout, from 1 |
| `actionPrefix` | `shortcut.` (default) or `shortcut.action.`, whichever earlier releases of the game stored |
| `aliases` | Old ID → current ID. The player's key moves along unless another action uses it |
| `retired` | Old IDs whose stored keys are removed |
| `legacyProfileDefaults` | Default keys of releases whose profiles stored every key, so that they are not imported as the player's choice: `[{<ID>: {keyCode, modifiers, keyLabel}}]` |
| `speedPrecision` | `"float32"` if the game reports its speed in single precision. Otherwise Core compares exactly |

## Report state

A reply that observes the game carries the complete state under `workbench`, never a patch. So does every successful reply to a command of a control, the session or `load_profile`: without it Core drops all readings. A refusal may carry it in its state.

```json
"workbench": {
  "connected": false,
  "status": {"key": "referencePack.status.offline"},
  "controls": {
    "enabled": {"value": true, "active": false},
    "gold": {"value": 125},
    "addGold": {"issue": {"key": "referencePack.issue.full", "arguments": ["9999"]}, "binding": {"expectedGold": 125}},
    "arrows": {"value": 5, "capacity": 20},
    "quality": {"value": "plain", "list": "qualities"}
  },
  "lists": {"qualities": [{"id": "plain", "title": {"key": "referencePack.quality.plain"}}]}
}
```

Give the reply the target scope of what it describes: `process` or `observation` for a reading of the game, `independent` for settings that hold without it. Core drops a reply about an earlier game process and asks once more.

A text is `{key, arguments?}` from the pack's tables or a Host key. When a disconnected report has `host.status.restartRequired`, `host.backend.error.sessionRestartRequired` or `host.backend.error.targetRestartRequired` in `status`, `detail` or `currentIssues` (with `observedReadiness`: as the `connect` entry of `sessionIssues`), Core takes the route as unusable and switches to the [commands that work without the game](#commands-that-work-without-the-game).

| Field | Meaning |
| --- | --- |
| `connected`, `controls` | Required |
| `status`, `detail` | The text of the connection card, and its reason |
| `waiting`, `scene`, `settings` | See [Connect and stay current](#connect-and-stay-current) |
| `lists` | Options that several controls share, by name |
| `currentIssues` | Standing problems: `[{id, text, title?}]` |
| `notice` | One message about this action: `{text, tone}` with `success`, `information` or `warning`. Only a `warning` shows on a failed reply |
| `shortcutFeedback` | The outcome that a [shortcut](#shortcut-outcomes) signals |
| `connectionMode`, `sessionIssues` | Only with [`session.observedReadiness`](#session) |
| `gameVersion`, `runtimeRevision` | Short version identifiers for the diagnostic log |

### Control state

A control that the report leaves out is unavailable. What a value may claim, and why, is in §6 of the [module standard](game-module-standard.md).

| Field | Meaning |
| --- | --- |
| `value` | What the game or the Worker last confirmed, never a requested value. Leave it out without a reading: Core shows `—` and assumes no default |
| `issue` | Why the control cannot be used now. The control, its lock button, its shortcut and its search result all show it |
| `binding` | Fields that Core returns unread with the control's next action. Put in the run, item or profile that the control describes, and refuse an action whose binding no longer matches. When it changes, Core drops what the player had typed or picked. It must not repeat a parameter name |
| `active` | For a switch: the game reports its effect. While connected, a switch that is on without `active` shows as unconfirmed |
| `dormant` | For a switch that is on: it works but has nothing to act on now |
| `minimum`, `ceiling` | Narrower bounds for now, in the unit of the command, for number cards, `maximumEdit` and number inputs. A percentage card uses only `minimum`; percentage rows, multipliers and game speed use neither |
| `capacity` | A whole number shown behind a count, which also limits it. A count that only its capacity limits can declare a high `maximum` |
| `maximum` | The shown maximum of a vital without `maximumEdit` |
| `detail` | A short note on a `count` card |
| `lockVisible` | `false` hides a card's lock, for example while a linked card shows it |
| `readback` | For game speed and `relative`: `{kind, value?}`, see below |
| `button`, `latched` | For an action: another button text, and whether it is in effect, such as a plan that the button now cancels |
| `subject` | For an action in `rows` without inputs: the choice it is about to change, shown before the button. It needs a `binding` unless there is an `issue` |

- Core shows every digit of a number. One that its editor could not read back unchanged stays visible but cannot be edited.
- A number card with neither `value` nor `issue` still takes an edit if it has a `binding`: Core holds the number and sends it with the first reading of the same owner. Disconnected, a card without a binding sends it at once if its command supports offline intent. The card's own `lock` works the same way. Report an `issue` to refuse all of this.
- Numeric edits, `maximumEdit` and an exact `lock` may also report `preEntry:{token:UUID,phase:"awaitingOwner"|"eligibleOwner"}` for an ordinary default-player or fixed-domain metric with a positively verified bounded first acquisition (one compatible installation or verified current process, never an unproven profile or selected object). Awaiting has no `value` or `binding`. The same token can become eligible only with the actual connected native owner and nonempty binding. Core submits at most one action per fresh accepted process receipt, confirming maximum before current and current before lock. Owner, lease or process replacement, refusal of authority, unknown outcome or cancellation retires the intent. A genuinely eligible unset configuration can report `value:null,readback:{kind:"setting"}` to accept a typed target, not a lock before that target is confirmed.
- For game speed, `value` is the speed that the player set. `readback.kind` says what is known about the game: `coefficient` (the game runs at `value`, the default while connected), `setting` (only saved, the default otherwise), `previous`, `unavailable`, or `configured`, where `readback.value` is the separately observed speed.

### Choices

A `select` row and a choice input report `choices`, or name an entry of `lists` as `list`. A choice has an `id` and either `names` by language, for text from the game, or a `title`.

| Optional field | Meaning |
| --- | --- |
| `detail`, `detailNames` | Muted notes, as texts or as `{language: [note]}` |
| `help`, `searchTerms` | Description by language; further literal names to search |
| `enabled: false` | Shown but refused |
| `count` | How many there are, shown from two on |
| `warnings` | Rules of the game that this choice breaks. Core marks them and still sends the choice |
| `section` or `sectionNames` | A heading, as a text or by language |
| `menu` | The submenu, by language, that holds the choice. To refuse a whole submenu, list one refused choice in it |
| `button`, `destructive` | Change the action's button while this choice is picked. Only one choice input of an action in `rows` can do that |
| `latched` | This choice's plan is in effect. Core reads it from the action's last choice input |
| `group` | The choice shows only while the choice input before it has that option |
| `selected`, `inputEnabled` | In a group: the suggestion, and `false` for an installed choice that cannot change now. Mark at most one of each per group |
| `repeatable` | See `repeatableChoice` |
| `browsable` | The name stays visible, without its action, while a scene loads |

An input reports under its own ID, and its `issue` blocks the action too. Only the row's `binding` is sent, so Core refuses a report with one on an input.

- `value` is the reading that the action would change, so the action stays off until the player changes an input. If there is nothing to change, report `selected` instead: what to start with.
- `"inputEnabled": false` freezes an input at its `value` and leaves the action usable, for example to cancel an installed plan.
- A click counts only if the picks, the button text, `destructive` and `latched` are still what the button showed.

### Editor state

A [choice editor](#choice-editors) reports each input and each action under its own ID.

- An opted-in top-level choice may report a nonempty `selectionOwner` object containing its exact observed owner identity. This is local selection evidence, never sent as the action's `binding`. Owner loss/change, disappearance of the picked option, and frozen or latched choices end retention; numeric drafts and installed plans are not retained. A confirmed native rebuild can report `selectionReplacement: {previous, successor}` for the retired exact ID and its uniquely verified successor. Only the previously picked ID under the same observed owner may follow that one operation's receipt; this is separate from the default `selected` choice.
- A dependent input reports `variants`, keyed by the option of its owner: `{value, selected, choices or list, minimum, ceiling, inputEnabled, issue}`, or `{"omitted": true}` for an `optional` input that does not apply.
- `choiceOrder` lists the option IDs of a retained choice from lowest to highest.
- An action reports `allowedSubjects`, the option IDs it can act on now, and a `binding`. Without its subject in that list the button stays off.
- `subjectActions` changes the button for one subject: `button` or `buttonNames`, `latched`, `destructive`, `hidden`, `issue`.

### Resource state

A resource editor's control reports `resource`:

| Field | Meaning |
| --- | --- |
| `items` | `{<item ID>: {value?, locked?, issue?, binding?}}`. A missing value is not zero |
| `missingIssue` | The reason for items without a reading |
| `refreshNeeded` | Core sends the editor's `refresh` once after this report. It does not repeat a failed read on a timer |
| `catalogVersion`, `catalog` | For a catalog from the Worker: send both first, then only the version until the catalog changes. A version never names two catalogs. `refresh` must always be able to return the whole catalog, because a new connection needs it again |

An edit sends the item's `params`, the constants, both bindings and the value, so none of these names may repeat.

### Shortcut outcomes

A live toggle gets positive shortcut feedback only when its `value` and observed `active` both match the request in the same accepted receipt. A Worker can select the sound with `shortcutFeedback` (`completed`, `enabled`, `disabled`, `deferred` or `unconfirmed`); a positive tag alone proves no effect. Without a tag, a confirmed live toggle plays `completed`. A detached toggle is deferred unless the Worker explicitly acknowledges a saved OFF choice as `disabled`. One-shot actions and Disable All supply their own outcome evidence.

A held speed key takes its next step only when the report confirms the requested speed, through `value` with a `coefficient` readback or through `configured`.

## Connect and stay current

### Session

`session` names the commands that Core sends for the game as a whole. Only `refresh` is required.

| Role | When Core sends it |
| --- | --- |
| `refresh` | To read the state: after the Worker starts, on a lifecycle signal, or when the player asks. An idle connected page is never polled |
| `connect`, `disconnect` | Declared together. Without them the pack works offline only |
| `launch` | Once, when the player starts the game; then Core waits for its process. Needs `connect` |
| `disableAll` | The player's Disable All |
| `quit` | Before the App quits or the pack is replaced, so the Worker can release what must not outlive it. Needed with `quitResetSettingsPaths` |
| `restore` | To a new Worker after the last one stopped, with the `settings` that it last reported. Only a `command` |
| `reacquire` | When this App gains the game from another one, after Core dropped its readings: reload the saved settings and close an old lease. Only a `command`; without it Core refreshes |
| `runtimeReset` | On a `runtimeReset` signal while connected, before the next read, to retire the Worker's runtime state. Only a `command` |
| `passiveRefresh`, `localDisconnect`, `localDisableAll`, `localQuit` | See [below](#commands-that-work-without-the-game) |

| Option | Effect |
| --- | --- |
| `observedReadiness: true` | The Worker decides whether Core may connect or launch. Every report then needs `connectionMode`: `attachable`, `launchOwned` (only launching works) or `offlineOnly`. `sessionIssues` may give a reason for `refresh`, `connect`, `disconnect`, `launch` or `disableAll` |
| `deferAutomaticConnectUntilReady: {ready, reset}` | For a Worker that follows the game's log. See [Lifecycle](#lifecycle) |
| `refreshAfterSaveRestore: true` | One refresh after Core restored a save |

### Commands that work without the game

A pack with `connect` must still be able to read its state and let go when another App owns the game, the game must be restarted or its native route is unusable (why: §6 of the [module standard](game-module-standard.md)). The builder refuses a pack without these commands.

Set `"pureObservation": true` in `commands.json` for every command that can change neither the game nor a setting the player asked for. A status command that installs hooks or reapplies settings is not one: Core treats a lost reply to a pure observation as a failed read, not as an action with an unknown outcome.

| Role | Needed | Flags of its command |
| --- | --- | --- |
| `session.passiveRefresh` | Unless every `refresh` request qualifies itself | `pureObservation`, no trusted target, no ownership |
| `management.diagnostics.passive` | Unless `diagnostics` qualifies itself | The same |
| `session.localDisconnect` | Always | No trusted target, no offline intent, not a pure observation, no ownership |
| `session.localDisableAll` | With `disableAll` | The same, but with ownership |
| `session.localQuit` | With `quit` | The same; with ownership if `quitResetSettingsPaths` is not empty |

None of them has an `offline` alternative. The local commands must differ from every normal session command but may be the same as each other. They send nothing to the game: they release what the Worker holds and, for Disable All and Quit, clear what the player had switched on. They keep the evidence of an unresolved action and do not claim that effects are gone from the game. If the reply to `disableAll` is lost, Core finishes with `localDisableAll` and does not repeat the original.

### Lifecycle

Core connects when the game appears or the player asks. After the player disconnects, only the player connects to that process again. When the Worker stops or the game process changes, Core drops the whole state and asks again.

**Waiting.** Report `"waiting": true` while connecting is not finished: the game has no run to read yet, or settings still have to be applied. So answer `connect` at once instead of waiting for the game: until the page is connected, Core sends `connect` where it would refresh. When a `connected` report first says `waiting`, Core sends `connect` once more, but not on later refreshes, which would write a refused setting again. With `deferAutomaticConnectUntilReady` it never does so for a connected page.

**Signals.** The Worker tells Core that the game moved on with a [lifecycle signal](../../Sources/Backend/State/WorkerLifecycle.swift), which carries no reading. `mainMenu`, `runtimeReset` and `roomTransitionStarted` end the scene: Core drops the controls, what the player had typed, queued actions and late replies, and keeps the connection. Then it asks once for all signals so far.

**Log-driven Workers.** `deferAutomaticConnectUntilReady` lists the signals that mean the game can be attached (`ready`: `bootReady`, `mainMenu`, `runtimeReady`, `roomLoaded`) and those that take it back (`reset`: `mainMenu`, `runtimeReset`, `roomTransitionStarted`), with none in both.

- A newly launched game is connected automatically only after a `ready` signal. The player can connect sooner, and Core does not wait if the Worker cannot observe the log.
- When a scene ends while connected, Core keeps saved settings on the page and reads again only after a `roomLoaded` or `runtimeReady` that `ready` lists.
- A log can miss that line. Add `scene` to connected reports so the player's own refresh can recover: `{"phase": "ready", "owners": {"hero": "…", "room": "…"}}` with identities of what owns the scene, `{"phase": "loading"}` or `{"phase": "menu"}`. A refresh restores the page if an identity changed or an earlier refresh saw the load. Leave `scene` out when it is not certain.

**Settings.** `settings` are what the Worker keeps only in memory and would lose, such as switches chosen before the game runs. Report only confirmed ones. Core gives them back unread through `restore`, but not to another version of the pack.

## Show a page before it works

The owner reviews a new game's functions on its real page before they are built ([§13.3](game-module-standard.md#133-get-the-list-reviewed)). That page needs no game connection:

- **`module.json`:** as in the reference pack, with the game's own `id`, names and `targetApplication`. Leave out `supportedBuild`, `nativeLibraries` and `saveManagement` for now.
- **`commands.json`:** `status` with `"pureObservation": true`, and `planned`. Neither has a trusted target, offline intent or ownership.
- **`workbench.json`:** the complete page. `session` has only `refresh`, which sends `status`. Every control sends `planned`. A [resource editor](#resource-editors) ships a short sample `catalog`, so it needs no `refresh`.
- **Worker:** `status` reports `connected: false` and gives every control and action an `issue` with a text of the pack, such as "Planned. Not built yet." Core then shows each one disabled, with that reason. `planned` is refused.
- **Choices:** Core hides the later lines of a [choice editor](#choice-editors) until something is picked. Give each choice input a few example `choices` and one as `selected`, each number input a `selected`, and a dependent input its `variants`. Leave out their `issue`, so the owner can look through them. A resource editor reports an empty `resource.items`. Say in `status` that the page shows examples, not readings.

[Build the pack](#try-a-pack) and drop it on the App. Keep it on the work branch: the checks for a merge expect tests that it doesn't have. Later the real commands replace `planned`, and the page stays.

In a shipped pack, add `planned` for the new controls only and leave the others as they are.

## Install, update and remove

The player drops a pack on the window or copies it into `~/Library/Application Support/MacGamingTrainer/Modules`. That folder is what is installed, but Core runs its own verified copy under `.active`, so replacing or deleting an item cannot change a version in use ([`TrainerPackStore`](../../Sources/Core/Pack/TrainerPackStore.swift)). A ZIP is refused with a note to open it in Finder: files that Finder unpacks stay marked as downloaded. If two items hold the same game, the higher `packVersion` wins.

[`TrainerPackLibrary`](../../Sources/Core/Pack/TrainerPackLibrary.swift) follows the folder. An update or removal waits for its own game only, and the Modules sheet says for what:

- the game is connected, starting or must be restarted, or a request or save operation runs;
- a tool window of the game is open, or the player is editing a field on its page;
- the player has not cleared a warning in Save Management about a save write with an unknown outcome;
- the change affects a file in `residentResources` while the game runs.

List in `hostCapabilities.residentResources` every shipped file that a running game loads and that cannot be replaced in place, such as a script. The builder adds native libraries itself.

A new version is on trial until its Worker has greeted Core. If it does not start, the previous version returns, and Core does not try that content again until the App restarts. If in-game code differs, returning also waits until the game exits. A first installation has nothing to return to: the game stays visible with its error. An incomplete or incompatible item never replaces a working version.

Settings, presets and backups are stored by game ID outside the pack, so removing it keeps them. An App does not open a pack whose record a newer App wrote.

## Try a pack

```sh
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir ContractFixtures/reference_pack --output /tmp/reference_pack
"$tool" verify-pack /tmp/reference_pack
```

Stage new source files first: in a Git checkout the build finds its inputs through the index. Drop the directory on the Core App. To try a change, build and drop it again: Core recognizes changed content at the same `packVersion`. A released tag or archive never changes.
