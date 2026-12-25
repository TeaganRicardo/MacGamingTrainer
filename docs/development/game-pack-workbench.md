# Declared workbench of a game pack

A game pack carries no Swift UI. It declares its workbench as data, its Worker reports the state of that workbench, and Core renders both with the components every game page uses ([#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077)). The smallest working example is [`ContractFixtures/reference_pack`](../../ContractFixtures/reference_pack).

| Part | Owner | Source |
| --- | --- | --- |
| Which controls exist, their titles, icons, order and commands | Pack: `workbench.json` | [`GamePackWorkbench`](../../Sources/Core/Runtime/GamePackWorkbench.swift) |
| Values, availability and reasons | Pack Worker: the `workbench` field of a reply | [`WorkbenchState`](../../Sources/Core/Runtime/WorkbenchState.swift) |
| Rendering, focus, unsubmitted text, search, requests in flight | Core | [`Sources/Core/Pack`](../../Sources/Core/Pack) |
| Timeout, target trust and ownership of each command | Pack: `commands.json`, enforced by Core | [`TrainerCommandAdmission`](../../Sources/Core/Runtime/TrainerCommandAdmission.swift) |

Version 1 is still being built out and has not shipped in a released pack. Stage 4 of #2077 extends it with what Dead Cells needs (pickers, percentages, game speed, shortcuts, profiles). It is frozen when the first pack is released; from then on, a change that an older Core cannot show needs a new `workbenchVersion`.

## Declare a workbench

Name the file in `module.json` and ship it, with both string tables, as `appResources`:

```json
"hostCapabilities": { "workbench": "workbench.json", "presentationKeyPrefix": "referencePack.", ... }
```

`workbench.json` has a `session` and `sections`:

- `session.refresh` is required. `connect` and `disconnect` come together; without them the pack is offline only. `disableAll` is optional. Core sends `quit` before the App quits, so the Worker can release what must not outlive it; a pack that declares `quitResetSettingsPaths` needs it.
- A section has an `id`, a `title` key, an `icon` and `groups`. A group is `metrics` (number cards; `collapsed` ones appear when the player expands the section), `rows` (`toggle` or `action`) or `management`, which appears exactly once.
- An `action` names a command from `commands.json`, optional fixed `params`, and a `valueParam` when the control has a value to send.
- Titles and help are keys of the pack's own tables. The only Host texts a pack may name are the three standard section titles (`GamePackWorkbench.hostTexts`). Icons are `TrainerSemanticIcon` names and tints are `TrainerMetricTint` names.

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
    "addGold": {"issue": {"key": "referencePack.issue.full", "arguments": ["9999"]}, "binding": {"expectedGold": 125}}
  }
}
```

- `value` is what the game or the Worker last confirmed. Leave it out when there is no reading; Core shows `—` and never assumes a default. A requested value is not a reading. Core shows exact signed and unsigned integers and round-trippable real text; a metric the current count editor cannot represent without loss stays visible but unavailable for editing.
- `active` says whether the game reports a switch's effect. `value` alone is only the player's choice, so a switch that is on without `active` shows as waiting.
- `issue` is why the control cannot be used now. The control, its lock button and its search result all show this reason. A control the Worker leaves out is unavailable.
- `binding` returns unread with the control's next action. Put the run, item or profile the control describes in it, and refuse an action whose binding no longer matches. A binding cannot use a name already supplied by the declaration or its value parameter. A changed binding retires that control's unfinished draft; it cannot be committed to the new identity.

Give the reply the target scope of what it describes: `process` or `observation` for a reading of the game, `independent` for settings that hold without it. Core drops a reply about an earlier game process and asks once more through `session.refresh`.

The Worker still validates every command. Declared bounds only let Core refuse a typo without a round trip.

Every successful workbench command returns the complete report. A missing or unreadable report invalidates the old readings. Greetings and unrelated management replies do not report the workbench.

Core drops the whole state when the Worker stops or the connected game process changes, then asks the next Worker through `session.refresh`.

## Try a pack

```sh
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir ContractFixtures/reference_pack --output "$HOME/Library/Application Support/MacGamingTrainer/Modules/reference_pack"
```

Core opens the packs in that folder at launch. A pack it cannot use is skipped with a reason in the log, and the others still open. A game built into the App takes precedence over a pack with the same ID. Installing, updating and removing packs while the App runs is stage 3 of #2077.
