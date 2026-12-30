# UI specification

A game pack has no Swift UI. It declares its page in `workbench.json`, its Worker reports the state, and Core draws both. So this document has two parts:

- [What a pack decides](#what-a-pack-decides): what the player sees because of what you declare, word and report. Field syntax is in [Declared workbench](game-pack-workbench.md).
- [Changing Core's views](#changing-cores-views): platform traps for work in `Sources/Core/UI`, `Sources/Core/Pack` and `Sources/Core/Save`. The compiler catches none of them.

Colors, sizes, widths and timings are not repeated here. They live in [`TrainerTheme`](../../Sources/Core/UI/TrainerTheme.swift) and [`TrainerMotion`](../../Sources/Core/UI/TrainerMotion.swift).

Accessibility adaptations are a non-goal. The owner had the app's own VoiceOver, Reduce Motion and Increase Contrast work removed ([#2141](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2141)). Keep what native controls do by themselves, and the accessibility identifiers that tests use to find controls.

## What a pack decides

### Sections

Every game uses the same order, so a player who knows one page knows the next:

1. **Values** (`host.section.values`): everything the player edits as a number, such as vitals, currencies, stats and multipliers.
2. **Common Controls** (`host.section.common`): two row groups. Put frequently used toggles first and the `gameSpeed` speed row alone second. Put choices and actions in the relevant game section.
3. The game's own sections, in whatever order fits the game. Keep titles short: about 1–3 English words or 2–6 Chinese characters.
4. **Game Management** (`host.section.management`), last, with `"separated": true` for the divider above it in the sidebar.

In Values, put the most used cards in one visible `metrics` group and the rest in a `collapsed` group behind Expand. One row of four is the shared look and the default column count. Use another count where the content calls for it, as Hades II does for its five elements.

A control may appear twice when both places are useful. The Health card and the Keep Health switch are one example. Both entries must then drive the same state under the same name. A card names the switch in `feature` for this.

Core gives default hotkeys in page order, or in the order of `shortcuts.slots` if the pack declares it. The first ten land on `⌃⌥1` to `⌃⌥0`, so put the switches players use mid-fight first.

### What to show

- Declare only controls that work. Leave planned features off the page, except on a [review page](game-pack-workbench.md#show-a-page-before-it-works), which is never merged. In a shipped pack its existing controls keep working.
- Core keeps every declared control on the page while the game is closed, loading or unsupported, and shows it as unavailable. The owner asked for that in every game ([#648](https://github.com/TeaganRicardo/MacGamingTrainer/pull/648)). Say why in the control's `issue`.
- While disconnected, report the settings the Worker keeps: switches, multipliers, game speed, chances. Leave out live readings such as health, gold, stats and inventory, so they show `—`. A one-off action needs the game and stays disabled.
- Keep lists browsable when only the action is unavailable. A player can look through items before the game runs.

### Warn instead of refusing

If a choice only breaks one of the game's own rules, such as a room pool, a god limit or a progression order, let the player choose it and add a warning. Refuse only what the code cannot do. This is an owner decision ([#832](https://github.com/TeaganRicardo/MacGamingTrainer/issues/832)).

- Put the warning on the exact choice, not only on its submenu. The closed picker shows the selected choice's own warning.
- List a choice that really cannot work as refused, with the reason in `detail`. If it disappears, the player can't tell why.
- Where the game has a normal path and you also offer a current-run override, make it a separate control whose name says so.

### Locks and switches

The player reads three padlock states:

| Padlock | Meaning |
| --- | --- |
| Gray, open | Off |
| Orange, closed | Chosen, not confirmed by the game: set before the game runs, waiting for a scene, or not read back yet |
| Purple, closed | The game reports the effect as active |

Report `active` only from a reading of the game. A click or a saved preference is not proof.

- **Fixed value or effect.** `lock` holds the number the player sees. `feature` switches a named effect, such as Infinite Gold, whose number can still move. Editing the number never flips a `feature`. If the game offers neither, declare neither, and the card has no padlock.
- **Conflicts.** If an effect and a fixed lock on the same value can't both hold, turning the effect on clears the lock and disables its button. The number stays editable, and a lock that is still on can always be turned off. Turning the effect off makes the lock available again without restoring the old target ([#1334](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1334)). If both can hold, test both activation orders before you change which one wins.
- **Infinite means nothing is spent.** An "infinite" or "keep" control blocks the cost in the game. It does not refill, refund or top up, and turning it on does not heal ([#2272](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2272)). Name in `help` any cost it doesn't cover.
- **Setting a value early.** Core can accept a number or a lock before the reading arrives, for the same bound owner or a [positively verified first acquisition](game-pack-workbench.md#control-state). The local draft never transfers to a later owner; the lock stays orange until the game confirms the effect.
- **Actions that can be taken back.** While a plan is waiting in the game, report the action as `latched` and change its `button` to Cancel or Undo. Without the new title the player sees a lit Apply button that cancels.

Give each multiplier card a reset value in its stored unit (1 for a 100% factor). Every editable `percent` card with a reset value needs a localized `resetTitle` for the context menu. Keep the header slot for the padlock. An added bonus in percentage points has no implied 100% reset.

### Wording

- One language at a time. Never show or build a "中文 · English" pair. Search matches both languages by itself.
- Use the game's official names in the player's language. If the game has an official description for a choice, pass it as the choice's `help`. It appears on hover. Don't append it to the name, and don't invent one where the game has none.
- Put levels, counts, rarity and status in `detail`, not in the name. Core shows them muted, in the menu and in the closed picker.
- Write for a player. Leave out how it works inside: hook, lease, payload, worker, table or symbol names. For an unsupported build or a failed launch, the game version, Steam build or image UUID helps the player compare, so include it.
- Start with the outcome in plain words. Sentences end with a period (`。` in Chinese). Titles, names, choices and buttons don't. Join short facts with ` · `.
- Keep buttons to a short verb. Shared terms, so that games match:

| Use | Chinese | Not |
| --- | --- | --- |
| Game Speed | 游戏速度 | Time Warp, 游戏变速 |
| Apply, Cancel, Undo | 应用、取消、撤销 | |
| Generate, Acquire, Remove | 生成、获取、移除 | |

Everything Core words itself, such as Expand, Run Diagnostics, Restore Default, connection states and search, is in [`Host.strings`](../../Resources/Localization/en.lproj/Host.strings) and needs no pack text.

Percentages: 100% is unchanged for a scale, a chance is the chance of the roll, and an added bonus is in percentage points. Declare the matching `meaning`. A multiplier or saved target is not a measured result, so don't title it as final damage, price or speed.

### Icons and tints

Choose from [`TrainerSemanticIcon`](../../Sources/Core/UI/TrainerSemanticIcon.swift) and [`TrainerMetricTint`](../../Sources/Core/UI/TrainerMetricTint.swift) by meaning, and check in the App that neighboring icons can be told apart. Tint health as `vitality`, mana or stamina as `energy`, the main money as `currency` and armor as `protection`, as the other games do. Beyond those four, tints group cards by meaning and are yours to assign. A tint colors only the icon, so the title has to say what the card is.

## Changing Core's views

A change here reaches every game. Look at it in the App in English and Chinese, at the narrowest window, with a wide shortcut assigned. Many past layout defects passed the tests. [`DeclaredPackJourney`](../../tests/core_journeys/DeclaredPackJourney.swift) checks the geometry and lock slots of metric cards. The [release checklist](release-checklist.md) lists what to try in a release build.

### Looks the owner chose

- Dark only. `NSApp.appearance` in [`App.swift`](../../Sources/App.swift) is the one owner. A `.preferredColorScheme` on a view doesn't reach AppKit menus and panels.
- No status banner above the page ([#646](https://github.com/TeaganRicardo/MacGamingTrainer/issues/646)). Connection state is in the sidebar card and unresolved problems are in its Current Issues.
- Sidebar cards: one small dot whose color is the status, no focus ring on the card header, and the purple marker on the selected section rather than on the card ([#638](https://github.com/TeaganRicardo/MacGamingTrainer/issues/638)).
- Buttons with a verb have no icon ([#644](https://github.com/TeaganRicardo/MacGamingTrainer/issues/644)). Padlocks have no border ([#645](https://github.com/TeaganRicardo/MacGamingTrainer/issues/645)).
- Pickers and buttons of the same kind have the same width in every game ([#640](https://github.com/TeaganRicardo/MacGamingTrainer/issues/640), [#647](https://github.com/TeaganRicardo/MacGamingTrainer/issues/647)). Choose a `TrainerPickerWidthRole` or `TrainerActionWidthRole`, not a width.

### Rows keep their height

A card or row doesn't grow when the connection, a selection or a warning changes, because everything below it jumps. Use a place that is already there:

| Message | Where it goes |
| --- | --- |
| Why this control is unavailable | Hover help on the control |
| State or warning of a choice | Muted text in the picker, full sentence in its help |
| Result of an operation | Toast |
| Problem that lasts | Current Issues in the sidebar, removed once it is solved |
| Guidance in a sheet or tool window | `TrainerInlineNotice` there |

Three things may change the height: Expand and Collapse, wrapping at a narrow window, and an editor input that applies only to the selected item. Controls that belong together share a row where they fit. The boon editors once became six full-width rows each, and that was a regression ([#2281](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2281)).

### Keep native fields mounted

Core's text fields are AppKit fields. Unfinished text, keyboard focus and an input-method composition live in the native view, so replacing that view loses them.

- Don't swap containers by width around a field, with `if narrow { VStack } else { HStack }` or `ViewThatFits`. Move the same children with a custom `Layout`, as [`TrainerInlineWrapLayout`](../../Sources/Core/UI/Components/TrainerInlineWrapLayout.swift) does. `ViewThatFits` is fine around buttons and checkboxes, which hold no text.
- Don't put fields in `LazyVGrid` or another lazy container. It recycles them on scroll. [`TrainerMetricGrid`](../../Sources/Core/UI/Components/TrainerMetricGrid.swift) is eager for that reason.
- Collapse with [`TrainerDisclosure`](../../Sources/Core/UI/Components/TrainerDisclosure.swift), not `if expanded`. It keeps the draft and suspends an open edit instead of committing it.
- A changed `.id` discards the draft. Tie it to the owner of the value (`controlGeneration`, the selected item), not to whether a reading has arrived.

### Text input

[`TrainerTextField`](../../Sources/Core/UI/Primitives/TrainerTextField.swift) and [`TrainerObservedDrafts`](../../Sources/Core/UI/TrainerObservedDrafts.swift) own this behavior.

- `onCommit` runs each time a field loses focus, also when nothing changed. Check `completion.changed` before you send anything, or tabbing through a page writes to the game.
- A new reading must not overwrite the field being edited. A changed owner must discard it: raise `trainerDraftGeneration`.
- Return, Escape and arrow keys belong to the input method while `hasMarkedText()` is true. Check that before you act on them.
- Never assign `isBordered` on an `NSTextField`, not even `false`. AppKit then clears the rounded bezel.
- In `updateNSView`, compare before you assign. Setting an unchanged AppKit property can invalidate layout and re-enter SwiftUI's update.
- Don't call back into a model from `dismantleNSView` or `updateNSView`. Both run inside a SwiftUI update. Queue the call and check that its owner is still current.

### Pickers, buttons and help

- On macOS 26 and later SwiftUI draws `Picker` itself, with no `NSPopUpButton` in the view tree. Repainting or patching it leaves the native control visible underneath. Use [`.trainerPicker(role, state:)`](../../Sources/Core/UI/Primitives/TrainerPicker.swift), which also makes the popup fill its width. Without it the popup keeps its natural width.
- `Picker` ignores `.disabled` on a single option. Use [`TrainerNestedPopupButton`](../../Sources/Core/UI/Primitives/TrainerNestedPopupButton.swift) for refused options, muted text, submenus or help per option. Pass `nil` rather than an empty text when there is no help.
- Next to a flexible picker, a nested `HStack` reports too little width and its badge or button is clipped. Pass trailing controls to [`TrainerPickerActionLayout`](../../Sources/Core/UI/TrainerPickerActionLayout.swift) as direct children.
- Players can assign wide shortcuts. Align badge columns with `.trainerShortcutBadgeLane`, which measures the current ones, not with a fixed width.
- Apply `.tint(theme.accent)` to the control that needs it. On a window or page it also colors neutral buttons and pickers. `AccentColor` in the asset catalog holds the same purple for AppKit, so change both together.
- `.help` on a whole row replaces the help of the controls inside it. Put the description on the label and leave the switch its own state help.

### Pages of other games

[`TrainerGamePages`](../../Sources/Core/Host/TrainerGamePages.swift) builds a page when its game is first selected and then keeps it, so drafts and scroll position survive switching.

- Opacity and `.allowsHitTesting(false)` do not hide a page from AppKit. Its tooltips and key focus stay active, which showed one game's help over another ([#2280](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2280)). The viewport therefore hides its native scroll view. Anything drawn outside that scroll view, such as a panel, popover, sheet or event monitor, has to follow page visibility itself.
- Observe visibility in the smallest view that needs it, through `TrainerGamePageVisibilityGate` in [`TrainerGameContext.swift`](../../Sources/Core/Host/TrainerGameContext.swift). At the page root, every switch re-evaluates all controls.
- The page may never have been opened. Connection, hotkeys and saves belong to the game's context or model, not to `onAppear`.

### Redraw only what changed

The Host context publishes several times per edit. If the page root reads that state, every control on the page updates, which froze the page for a moment ([#1112](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1112)). Keep one view per section, let each read only its own state from the model, and pass the model down rather than values read at the root. `TrainerHostView` does not observe the context, and only the management section reads `trainerManagementGroups`.

### Motion

Use the `TrainerMotion` roles and animate what the player did. Don't attach an animation to readings or replies, or numbers slide on every refresh. Toasts and notices fade in place.

Switching a frame height between `nil` and a number can snap instead of animating. Where a clipped card has to open smoothly, animate a measured height, as [`TrainerSidebarCard`](../../Sources/Core/UI/TrainerSidebar.swift) does. `TrainerDisclosure` still switches between `nil` and 0, so don't copy its height.

### Search

Search navigates. It expands and scrolls to a control but never runs an action or opens a sheet. An unavailable control can still be found, with the same reason the control shows. Resolve the choice against the current query when it is used ([`TrainerWorkbenchSearch`](../../Sources/Core/UI/TrainerWorkbenchSearch.swift)): the clear button and queued clicks arrive before SwiftUI has updated the results.

### Sheets, alerts and tool windows

- Return, Escape and a click on the parent window do what the sheet's Done button does, or Cancel where it asks for a decision ([`.trainerSheetDoneGestures`](../../Sources/Core/UI/Components/TrainerSheetScaffold.swift)). Done and Close never save, restore or delete unasked. While a shortcut is being recorded, Escape cancels only the recording.
- A sheet can be closed and opened again while a request runs. Check a late reply with [`TrainerSheetLifetime`](../../Sources/Core/UI/Components/TrainerSheetLifetime.swift).
- SwiftUI may dismiss an alert before it runs the button's action. Give each button the question it was drawn for, not the current one.
- Open extra windows through [`TrainerToolWindowStore`](../../Sources/Core/UI/TrainerToolWindows.swift). It brings an open window to the front before it builds any content, so opening it again can't reload a save over unsaved edits. Switching games ends text editing in the main window only.
- Disable All (`⌃⌥⌫`) is a fixed global hotkey, so it needs no `.keyboardShortcut` in a menu.
- In Diagnostics, count only the checks shown, and never count an unknown result as passed.
