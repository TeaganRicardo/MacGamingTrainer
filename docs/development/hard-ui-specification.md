# UI specification

Packs declare the page in `workbench.json`; Workers report state and Core draws it. See [workbench fields](game-pack-workbench.md). [TrainerTheme](../../Sources/Core/UI/TrainerTheme.swift) and [TrainerMotion](../../Sources/Core/UI/TrainerMotion.swift) own visual tokens. Keep native accessibility behavior and test identifiers; custom VoiceOver, Reduce Motion and Increase Contrast adaptations are not a goal.

## What a pack decides

### Sections

Every page follows this order:

1. **Values** (`host.section.values`): all editable numbers, and no card that only shows one. The most-used metrics come first: collapsed, the section shows exactly one row, as many cards as the width fits. Four columns, three on a narrow page; the width alone decides, in every game, section and language. A long name takes a second line and then ends in "…", with the full name in its help. It never changes a card's height.
2. **Common Controls** (`host.section.common`): frequent toggles, then `gameSpeed` alone in a separate row group. Choices and actions belong in game sections.
3. Game sections, with short titles (about 1–3 English words or 2–6 Chinese characters).
4. **Game Management** (`host.section.management`), last and `separated`.

A duplicated control must share its name and state (`feature` links a card to a toggle). Default keys follow page order, so put mid-fight switches in the first ten positions (`⌃⌥1`–`⌃⌥0`). Speed has its own pair. Keys are physical; Disable All has one fixed global binding (`⌃⌥⌫`). Assigning keys in use swaps the two controls. Changes last until the App closes; only an explicitly saved Profile keeps them, and Shortcut Settings says so once a key was changed. Keys that macOS refuses are a Current Issue. See the [shortcut contract](game-pack-workbench.md#shortcuts).

### What to show

Only working controls ship. Planned controls appear on review branches only. Closed, loading or unsupported games retain every control with its issue. Report kept settings offline, not live readings (`—`); one-off actions remain unavailable. Lists stay browsable independently of action admission.

### Warn instead of refusing

Warn on game-rule violations; refuse only what cannot be done safely or at all (for example, the target owner is stale). Attach the warning to the exact choice, visible when selected; show impossible choices as refused with a reason in `detail`. Separate the normal path from current-run overrides, which must leave permanent unlocks alone.

### Locks and switches

Gray/open means off; orange/closed means chosen but unconfirmed; purple/closed means observed active. Saved intent or a successful request is not live proof.

- `lock` holds an exact number; `feature` switches an effect whose number may move. Editing never flips a feature. If neither applies, omit the padlock.
- If incompatible, enabling the feature clears/disables the fixed lock, but numeric editing stays available and an ON lock can always be turned OFF. Disabling the feature re-enables locking without restoring the previous target. When changing compatible effects, test both activation orders.
- Infinite/keep means the cost is blocked, not refilled, refunded or topped up; switching ON does not heal. State exclusions in `help`.
- Early edits require the same bound owner or [verified first acquisition](game-pack-workbench.md#control-state). Drafts never transfer owners; orange persists until game confirmation.
- A waiting reversible plan is `latched` and its button says Cancel or Undo.

Multiplier resets use stored units (1 for a 100% factor, 100 for unfactored percentages); every `relativeScale` percentage card (and every `percent`-style `cappedScale` card) needs a reset and localized `resetTitle` (or `relative.resetTitle`). Keep the header slot for the padlock. Added percentage points show `%` like every percentage; the title says that the value is a bonus. They have no implied 100% reset.

### Wording

Show one language; search matches both. Use official game terms and existing descriptions as choice help, never invented descriptions or suffixes. Levels, counts, rarity and status belong in muted `detail`. Explain outcomes and limitations plainly, not hooks, leases or symbols; build/version/UUID can help diagnose launch and compatibility failures. Sentences end with punctuation; labels/buttons do not. Join brief facts with ` · `.

Use short verbs and shared terms: Game Speed / 游戏速度, Apply / 应用, Cancel / 取消, Undo / 撤销, Generate / 生成, Acquire / 获取, Remove / 移除, Reset / 重置. Reuse the [published Core terminology](game-pack-workbench.md#shared-terminology), not module-local synonyms. Distinguish scales (100% unchanged), probability and added points; a setting is not final measured damage, price or speed.

### Icons and tints

Select [semantic icons](../../Sources/Core/UI/TrainerSemanticIcon.swift) and [metric tints](../../Sources/Core/UI/TrainerMetricTint.swift) by meaning; neighboring icons must be distinguishable. A control that several games share has the same icon and tint in each. Health is `vitality`, mana/stamina `energy`, main money `currency`, armor `protection`. Only icons are tinted; titles convey meaning.

## Changing Core's views

These changes affect all games. Check the App in both languages at minimum width with wide shortcuts. [DeclaredPackJourney](../../tests/core_journeys/DeclaredPackJourney.swift) checks geometry and lock slots; candidate review is in the [module standard](game-module-standard.md).

### Looks the owner chose

- Dark only, `NSApp.appearance` at the App root (view color schemes miss AppKit).
- No page status banner; connection and lasting issues are in the sidebar. One status dot, no header focus ring, purple marker on selected section.
- The window narrows to 708 pt. Without room for an expanded sidebar beside the page, show the compact sidebar; keep the saved choice and expand again when the window widens. Opening the sidebar there widens the window only as needed. Keep the divider neutral during hover and drag.
- Never scroll the workbench sideways or shrink text to fit. On a narrow page, rows continue on a second line and metric cards use three columns. A Values section's cards form one grid, collapsed or not.
- The top bar holds only the window buttons, with either sidebar. In full screen it is the standard title bar, hidden until the pointer reaches the top edge. The compact sidebar shows Current Issues below its icons.
- In the compact sidebar, the leading bar marks the selected game. Click another icon to select it, or click the selected icon to open the same connection controls as its card. Keep activation separate from drag sorting in both layouts.
- The page follows the game being played: a game that comes to the front selects its page, and the App opens on a game that already runs, else on the first in the sidebar. An open sheet, edit or shortcut recording keeps its page. Shortcuts act on the game in front all the same, and on the page shown while the App is in front.
- Verb buttons have no icons; padlocks have no border. Consistent picker/action widths use `TrainerPickerWidthRole`/`TrainerActionWidthRole`.

### Rows keep their height

Connection, selection and warnings must not change row height. Only disclosure, narrow wrapping and inputs specific to a selected item may do so. Related controls share a row where they fit.

| Message | Place |
| --- | --- |
| Unavailable reason | Control hover help |
| Choice status/warning | Muted picker note, full help |
| Action result | Toast; a warning stays until the App is in front and its time has passed |
| Lasting problem | Current Issues, removed once resolved |
| Game build the pack does not support | The same Current Issue for every game, also while it is closed: both builds, what still works, and **Get Game Modules** |
| macOS may be asking the player to allow a connection | A toast while a connection to an Intel game takes longer than usual |
| Sheet/tool guidance | `TrainerInlineNotice` |

### Keep native fields mounted

AppKit fields own drafts, focus and IME composition. Reflow the same children with `TrainerInlineWrapLayout`, not conditional containers or `ViewThatFits` around text fields. Use eager metric grids, not lazy containers; `TrainerDisclosure` suspends edits without committing them. Change field identity (`.id`) only with its value owner, not when a reading arrives.

### Text input

Use `TrainerTextField` and `TrainerObservedDrafts`. Send an edit on commit only when `completion.changed` is true. Readings cannot overwrite an open draft; owner changes raise `trainerDraftGeneration`. Return/Escape/arrows belong to the IME while `hasMarkedText()` is true. Never assign `NSTextField.isBordered` (even false). Compare AppKit properties before assigning. Queue model callbacks outside `updateNSView`/`dismantleNSView`, checking the owner again.

### Pickers, buttons and help

On macOS 26+ SwiftUI Picker has no `NSPopUpButton` to repaint. Use `.trainerPicker(role, state:)`, including popup width. Individual disabled choices, muted notes, submenu and per-choice help need `TrainerNestedPopupButton`; absent help is `nil`. Pass trailing controls as direct children to `TrainerPickerActionLayout`; nested stacks can clip. Align wide shortcuts with `.trainerShortcutBadgeLane`, not fixed width. Editable shortcut indicators record a new chord directly on click, including while offline; fixed shortcuts remain display-only. The recording badge keeps its current lane width and uses the shared capture controller. Escape, clicking elsewhere, window focus loss or hiding the page cancel recording; assignments use the same rules as shortcut settings. Apply accent locally; keep AppKit `AccentColor` consistent. Put help on labels, not whole rows, which would override control help.

`TrainerNestedPopupButton` makes its menu when the player opens it. The closed control follows only its title, help and owner (`selectionIdentity`); `entries` is read on opening, while the menu is open and again for a pick, so write it as an expression that reads the model. An open menu updates its items in place until it closes and disables the ones that are gone; new items, also one with an ID that was gone, wait for the next opening. Another owner retires the items for good: pass what the choices are for (document, binding, parent choice, directory) as `selectionIdentity`, never the list or a counter that its changes advance. An owner that can go and come back needs a revision, not its value. An item's ID must name the same choice in every list; never use its position.

### Pages of other games

Keep visited pages mounted for drafts/scroll. Hide their native scroll views, not just opacity/hit-testing; external panels/popovers/sheets/event monitors follow visibility. Observe `TrainerGamePageVisibilityGate` at the smallest necessary view. Game context/model owns connection, shortcuts and saves even if a page was never opened; not `onAppear`.

### Redraw only what changed

A view observes only its own semantic projection; authoritative transaction data never directly drives a broad redraw.

- A complete report or backend status is private authority (`@ObservationIgnored`). Publish the typed parts a view shows, and only when they differ: one `Equatable` property for a page-wide value, `TrainerKeyedFields` for one value per control, editor or item.
- Each section, control, list item and management action is its own view that reads its own part. Pass the model or source, not values read by the parent. Do not wrap a broad reader in `.equatable()`.
- `TrainerGameContext.objectWillChange` means that the sidebar shows something else. `lifecycleChanges` means that work settled, for quit, updates, removal and permissions; no view follows it. Only `TrainerManagementGroupSource` resolves the management actions, outside any view; views follow its published list and one permission per action.
- Search destinations are fixed for a query. Each result row reads its availability, which is resolved again on use.
- Save windows follow the same rule. A section of the Save Editor observes the document, its own row and draft, the review or the files; a backup's row observes its own backup, selection and rename. A keystroke is not a new review: `closeRevision` only authorizes questions about unsaved work.
- Observation compares text by canonical equivalence, so "é" and "e" with an accent are equal and do not notify. Publish an ID whose bytes matter by comparing its UTF-8, as `TrainerSaveEditorModel.selectedSourceID` does.
- Drafts, disclosure, questions and navigation belong to the control, section or page that owns them, not to the report. Mark tokens, counters and caches that are not UI state `@ObservationIgnored`.

Witness a new projection in the existing journeys: the same report again, and a change to a neighbour, must not reach its readers.

A busy Worker is not a connection change. Only requests sent with `TrainerRequestActivity.connection` (connect, attach, launch, disconnect, a refresh the player asked for) and a Worker replacement may color a game's dot; settings, actions, saves and automatic readings keep the last observed color. Such a request counts from the click, also while it waits for earlier work, and is checked again when it leaves. Never infer this from an operation name, `busy` or `TrainerRequestInteraction`, which only decides queue admission.

### Motion

Use `TrainerMotion` roles on player actions, not readings; toasts/notices fade in place. For smooth clipped height changes animate a measured height, not `nil` ↔ number.

### Search

Search expands and scrolls; never executes actions or opens sheets. Unavailable controls remain searchable with the same reason. Resolve against the current query at use time; queued clicks can precede result updates.

### Sheets, alerts and tool windows

Use the shared primary and secondary buttons for self-rendered sheet footers; leave native alerts and file panels native. Cancel is neutral, bound to Escape, and never the visually emphasized default. Only safe read-only Done uses the native Return default; Return is never an implicit save, stage, restore, delete, or discard. Editable text owns Return (including multiline newline), Escape, and IME completion; the shared window-scoped `.trainerSheetEscape` handles otherwise-unowned Escape. Explicit Done may stage an Advanced Editor draft; its Cancel and Escape discard the unsubmitted draft only. Outer clicks do not close modal sheets or other tool windows. Escape during shortcut recording cancels only recording. Scope late replies using `TrainerSheetLifetime`; alert actions capture the question they displayed. `TrainerToolWindowStore` foregrounds an existing window without rebuilding/reloading edits. Switching games ends main-window editing only. Disable All needs no menu keyboard shortcut. Diagnostics counts only visible checks; unknown is never passed.
