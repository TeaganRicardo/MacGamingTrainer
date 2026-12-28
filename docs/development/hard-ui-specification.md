# Hard UI Specification for Game Modules

This specification defines the mandatory visual, layout, input, focus, motion, naming/copy, and window-ownership rules for every game module in `MacGamingTrainer`. Read it alongside the [Hades II Control Ownership Audit](../../Modules/hades2/evidence/shared_ui_controls.md) and the [Game Module Engineering Standard](game-module-standard.md) before designing or modifying any module UI.

Rules are tagged by how they are enforced:

- **`[CI-enforced]`** — fails automatically in CI build, static, or contract scripts.
- **`[Regression-tested]`** — guarded by unit, runtime, or headless model, layout, or runtime contract tests.
- **`[Hard review rule]`** — mandatory review gate across all new modules and UI PRs.

> **Why these rules are strict:** macOS 26+ SwiftUI/AppKit native rendering, AppKit field-editor focus preservation, IME composition, and `AttributeGraph` re-entrancy constraints caused subtle regressions in earlier iterations (e.g., snapped accordions, swallowed focus rings, clipped pickers, dropped text drafts). Core owns the shared primitives so every game inherits the fixes without re-inventing them.

---

## 0. Host Shell Blueprint, Ownership Boundaries & Core Component Map

Use this map before sketching a module. Host renders the shell; the module supplies game presentation, sections, search destinations, and management actions.

### 0.1 Host and Module Ownership

```text
Host sidebar                     Workbench
------------------------------   --------------------------------------
Game card, connection, refresh   Host: full-width search, feedback overlay
Section navigation               Module: Values, Common Controls,
Current Issues (when active)             and game-specific sections
                                 Module mounts Game Management
                                 using Core groups supplied by Host
```

Health, mana, and specific management actions are examples chosen per game. See [§3](#3-workbench-information-architecture-copy--player-facing-naming) for section order, [§4](#4-window-geometry-theme-tokens--cross-module-visual-parity) for the sidebar and geometry, and [§10](#10-feedback-current-issues-workbench-search-management--tool-windows) for search and management. Keep Host-owned controls out of module views.

### 0.2 Choose the Core Component

Use the shared component that matches the player's task. Its layout and tokens follow [§4](#4-window-geometry-theme-tokens--cross-module-visual-parity), [§5](#5-native-macos-26-picker--hierarchical-popup-contract), and [§6](#6-action-buttons-semantic-icons-7-phase-features--shared-controls).

| Player task | Core component |
| --- | --- |
| Edit a vital, amount, stat, counter, or multiplier | [Metric cards](../../Sources/Core/UI/Components/TrainerStatControls.swift): `TrainerVitalMetricCard`, `TrainerAmountMetricCard`, `TrainerStatMetricCard`, `TrainerCounterMetricCard`, or [`TrainerCheatMultiplierCard`](../../Sources/Core/Cheats/TrainerCheatRenderer.swift). Every card requires an explicit `accessory: TrainerMetricAccessory` (`.lock` / `.feature` for declared genuine locks; `.readOnly` for a noninteractive header slot); reset-to-default belongs exclusively in secondary `resetAction` context menus |
| Toggle a feature, edit a multiplier, or run a one-shot action | Typed cheat catalog and [Core cheat rows](../../Sources/Core/Cheats/TrainerCheatRenderer.swift) |
| Change game speed | [`TrainerTimeWarpRow`](../../Sources/Core/UI/Components/TrainerTimeWarpRow.swift) |
| Find and acquire an item or reward | [`TrainerAcquisitionPanel`](../../Sources/Core/UI/Components/TrainerAcquisitionPanel.swift) |
| Combine several inputs and actions on one card | The declared [`layout`](game-pack-workbench.md#choice-editors) of an editor, drawn by `TrainerPackChoiceEditor` |
| Browse grouped resources and edit quantities | [`TrainerResourceEditor`](../../Sources/Core/UI/Components/TrainerResourceControls.swift) |
| Choose and act, choose a pair, or override a percentage | `TrainerLabeledControlRow(..., layout: .pickerAction)`, `TrainerDualPickerActionRow`, or `TrainerPercentageSettingRow` (§6) |
| Supply management actions | `TrainerManagementCatalog`; mount the Host-supplied groups with `TrainerManagementGroups` (§10) |

### 0.3 Where Feedback Goes

| Scope | Shared surface |
| --- | --- |
| Persistent target or session issue | Sidebar Current Issues (§10) and disabled primary-action tooltip |
| Transient operation result, warning, or parameter-review prompt | Host feedback toast (§10) + subdued latched confirmation button |
| Per-control unavailability or limitation reason | Control-scoped contextual help (`trainerUnavailableFieldHelp`, button `helpText`, `TrainerNestedPopupButton.toolTip`) |
| Active selection/lease phase or caveat limited to a dropdown choice | Muted `TrainerPopupLabel.mutedSuffixes` (`· ...` / `· ⚠︎ ...`), row icon tint (`theme.accent` / `theme.warning`), and full sentence in contextual help (§5) |
| Guidance or recovery inside modal sheets, Save Editors, or tool windows | `TrainerInlineNotice` in that sheet or workspace (§10) |

---

## 1. Core Product-UI Principles (Owner Decisions)

1. **Permanent Controls Stay Mounted and Visible (`#638`, `#648`, `#754`)** `[Hard review rule]`
   - Permanent workbench sections, metric cards, toggles, pickers, and action rows MUST remain mounted and visible when the game is disconnected, unsupported on a sub-state, or awaiting live data (rendered in their disconnected, unavailable, or empty state).
   - **Never** gate permanent controls behind `if model.connected` or replace an entire workbench dashboard with a disconnected placeholder view.
   - **Mounted ≠ falsely editable while disconnected**:
     - **Live-observed controls** (vitals, run currency, live stats, live inventory, live exits, one-shot spawns/actions) stay visible while disconnected or outside an operable scene, **MUST be disabled (`editable: false` / `state: .unavailable`) and cleared to placeholder `"—"` on disconnect**, except the explicit local metric-draft grant in §1.6 below.
     - Only **durable desired settings** (common feature toggles, desired multipliers, game speed, conditional occurrence probability overrides) remain editable while disconnected (rendered in `.detached`).

2. **No Persistent Top Workbench Status Banner (`#646`)** `[Hard review rule]`
   - Do **not** render a persistent connection or status banner at the top of a module's main workbench.
   - Surface connection phase, target build state, and active unresolved problems in the sidebar game card, `TrainerCurrentIssues`, and per-control phase state (`TrainerFeaturePresentation`).

3. **Warn Instead of Refusing; Keep Workbench Boxes Constant-Height (`#763`, `#832`, `#834`, `#889`, `#901`)** `[Hard review rule]`
   - Prefer contextual warnings (`· ⚠︎ ...`, toast notices) while allowing legitimate requests to proceed over hard-blocking controls on guessed game-rule pre-conditions.
   - Outside explicit user-triggered `TrainerDisclosure` panels, main workbench cards and rows MUST keep **Zero Workbench Box Height Shift**: never dynamically insert or remove inline `.caption` status annotations, empty-state placeholders, or `TrainerInlineNotice` banners that resize a box and reflow the page.
   - Route non-reflowing feedback through the four shared channels:
     1. Per-control unavailability or limitation reasons → control-scoped contextual help (`trainerUnavailableFieldHelp` on disabled `TrainerNumberField`/`TrainerTextField`, `helpText` on buttons, `toolTip` on `TrainerNestedPopupButton`).
     2. Active selection/lease phase or caveat → concise muted suffix in `TrainerNestedPopupButton` (`TrainerPopupLabel.mutedSuffixes`), row icon semantic tint (`theme.accent` / `theme.warning`), and full explanatory sentence in contextual help without hover-only mystery on active blocks.
     3. Transient workflow review or operation warnings → Host `TrainerFeedbackOverlay` toast + latched confirmation button (`latched: true, subduedLatched: true`).
     4. Persistent session/target blockers → Sidebar `TrainerCurrentIssues` + disabled action tooltip.
   - Put supplemental control instructions in contextual help without replacing the control's existing status or validation help.

4. **Reversible / Lease Actions Toggle Verb to Subdued Latched Cancel (`#721`, `#728`, `#1048`)** `[Hard review rule]`
   - Actions that arm a temporary game hook or queued lease (e.g., staged reward override, pending spawn/replacement) MUST toggle smoothly via [`TrainerSecondaryActionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift) from an action verb (`Apply` / `Queue`) to a cancel verb (`Cancel` / `Undo`) with `latched: true, subduedLatched: true`. This keeps active state unmistakable without competing visually with primary prominent controls.

5. **Strict Active-UI-Language Only & Zero Raw SwiftUI Controls in Modules (`#749`, `#751`, `#754`, `#755`, `#645`)** `[Hard review rule]`
   - Display every trainer label and game-catalog entry strictly in the active App UI language via Core localization — **never synthesize bilingual `"CN · EN"` / `"EN · CN"` strings or proactively append translations**. (If the game's own active-language text naturally uses a foreign-language proper noun or loanword, keep it as authored by the game without adding extra translation suffixes.)
   - Never drop down to unstyled SwiftUI `Button`, `TextField`, `Picker`, `Toggle`, or hand-rolled modals/cards in game modules when a Core `Trainer*` primitive or composite exists.

6. **Unified Metric-Card Lock Contract & Unobserved Pre-Entry / Pre-Arming (`#1334`)** `[CI-enforced]` `[Hard review rule]`
   - **Default header-slot lock contract:** Every shared metric card (`TrainerVitalMetricCard`, `TrainerAmountMetricCard`, `TrainerCounterMetricCard`, `TrainerStatMetricCard`, `TrainerMultiplierMetricCard`, `TrainerCheatMultiplierCard`) requires an explicit `accessory: TrainerMetricAccessory` parameter (`.lock` / `.feature` for a genuine declared lock; `.readOnly` reserves a noninteractive header slot when no exact lock is declared). **Never** place "Restore Default" (`TrainerResetButton`) in the primary header slot; move reset-to-default actions to secondary `.contextMenu` via `TrainerMetricResetAction` (`resetTitle` in `workbench.json` may now coexist with `lock` or `feature`).
   - **Unobserved / offline pre-entry & pre-arming:** A reported metric or lock with an unchanged explicit owner binding may accept a local draft before its reading arrives, only while the Worker reports no issue, input is enabled, and the session admits the command. A durable, explicitly admitted offline intent is sent to its Worker action; no local native write is carried into an unknown future owner. A regular default-player or fixed-domain metric may also accept a **local draft only** when its Worker positively grants a bounded first acquisition from one verified compatible installation; only the same token's first verified process, lease and native owner may claim it, not a later profile, selector, or replacement. Consume once after a fresh successful process-scoped receipt, recheck the actual target, binding and generation, and confirm any staged maximum, then current target, before arming the paired lock. Retire on owner/readiness/trust changes, disconnect, Disable All or termination. Pre-armed locks render in orange (`trainerLockAwaitingEffect`) until confirmed active by the game.
   - **Values controls:** Use the original neutral gray for an idle lock, orange for a requested lock waiting to take effect (including an offline preset or pre-armed lock), and product purple only for a confirmed active lock. Keep the existing padlock, action, accessible name and phase help; a selection or successful preference write alone is not proof of a live effect.
   - **Same effect:** Keep both entrances. Use one localized action name, one setter and the same acknowledged state when connected. The Hades I God Gauge card switches **Full God Gauge**, not a fixed gauge target. In Dead Cells, **Keep Health Full** restores living players to maximum HP. The Health, Cells, Gold, Flask, Malaise and Timer cards toggle the same named feature as the Common Controls row, including offline presets and pending choices. A closed lock here means the feature was selected, not that the displayed number is fixed: Infinite Gold and Infinite Cells waive particular spending, not all balance changes. Editing a number does not toggle its feature. Stats without an exact lock do not display an inert padlock; both ammunition cards may repeat the shared Infinite Ammo feature, not a per-slot lock.
   - **Exclusive effects:** Keep exact-target locks distinct from their conflicting features. In both Hades games, enabling Infinite Gold or Infinite Rerolls clears the corresponding fixed lock. Disable the lock button, not the numeric input. If a conflicting lock is still observed, allow clearing it as in the former [Hades II page](https://github.com/TeaganRicardo/MacGamingTrainer/blob/ca7580cf9807500dcd363736eb69f74ed9228fb8/Modules/hades2/frontend/Views/Hades2ValuesSection.swift#L171-L199). Turning Infinite off restores the button, not the old target.
   - **Independent effects:** Document activation order, editing and release before changing precedence. In the Hades fixtures below, either order keeps both controls on. An edit updates the fixed target. Turning either control off leaves the other active.
     - **Hades I Health:** Lock first to retain the current target; Infinite first fills Health, so the lock captures maximum. On damage the fixed target takes priority. With only Infinite left, damage restores full Health.
     - **Hades II Health:** Either order captures current Health. Infinite prevents damage from reducing it; the lock reapplies the edited target on the timer.
     - **Hades II Mana:** Lock first to retain the current target; Infinite first fills Mana, so the lock captures maximum. With both active, a mana change refills Mana, then the timer reapplies the edited target.

---

## 2. Appearance, Color & Surface Ownership

1. **Single App-Level Dark Appearance Owner (`#702`, `#753`)** `[Hard review rule]`
   - The product is dark-only. [`AppDelegate.applicationWillFinishLaunching`](../../Sources/App.swift#L10-L16) sets `NSApp.appearance = NSAppearance(named: .darkAqua)` once at startup, and [`TrainerToolWindowStore`](../../Sources/Core/UI/TrainerToolWindows.swift) sets `window.appearance = NSAppearance(named: .darkAqua)` on every Core-managed tool window.
   - **Never** set `.preferredColorScheme(...)` per module view, sheet, or row to fix dark-mode rendering, and **never** use translucent light/glass materials that bypass the opaque graphite palette.

2. **Single Product Accent Color Owner** `[Hard review rule]`
   - Product purple is [`TrainerTheme.standard.accent`](../../Sources/Core/UI/TrainerTheme.swift#L83) (`Color(red: 0.64, green: 0.51, blue: 1.0)`), matching the bundle accent catalog (`NSAccentColorName` / `Resources/Assets.xcassets/AccentColor`).
   - `.tint(theme.accent)` is scoped to accent-bearing controls ([`TrainerPrimaryActionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift), latched [`TrainerSecondaryActionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift), [`TrainerToggleControl`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift#L55), and [`TrainerCheckboxControl`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift#L86)) rather than window roots or [`.trainerPicker(_:state:)`](../../Sources/Core/UI/Primitives/TrainerPicker.swift#L27-L32), so SwiftUI `Picker`s keep neutral native dark chrome matching `TrainerNestedPopupButton` and unlatched `.bordered` buttons stay neutral under macOS 26+ SDK rendering.

3. **All Colors, Surfaces & Borders Come from `@Environment(\.trainerTheme)`** `[Hard review rule]`
   - Never hardcode background hex/RGB colors or custom corner radii in a game module. Use [`.trainerSurface(_:cornerRadius:)`](../../Sources/Core/UI/TrainerTheme.swift#L277-L336) or `.trainerPanel()` on [`TrainerTheme`](../../Sources/Core/UI/TrainerTheme.swift#L79-L145):

| Token / Role | Exact Value (`TrainerTheme.standard`) | Purpose |
| --- | --- | --- |
| `.canvas` (`background`) | `rgb(0.075, 0.078, 0.090)` | Main content & sheet canvas backdrop |
| `.sidebar` (`sidebarBackground`) | `rgb(0.092, 0.096, 0.110)` | Left game-switcher sidebar |
| `.panel` (`panel`) | `rgb(0.120, 0.124, 0.140)` | Standard rows, metric cards, panels, collapsed sidebar cards |
| `.raised` (`panelRaised`) | `rgb(0.158, 0.163, 0.183)` | Selected sidebar card, floating toast (`TrainerFeedbackOverlay`) |
| `.selected` (`selectedFill`) | `rgb(0.190, 0.184, 0.238)` | Active/selected row surfaces |
| `.subtle` (`subtleFill`) | `white @ 0.04` | Search wells, shortcut badges, grouped list section headers |
| `mutedFill` | `white @ 0.13` | Subdued fills |
| `separator` | `white @ 0.09` | Default 1pt hairline border on `.panel`, `.raised`, `.selected` & dividers |
| `accent` | `rgb(0.64, 0.51, 1.0)` | Active toggles/locks, selection markers, slider fill, primary actions |
| `success` | `.green` | Connected status dot, confirmed receipts, passed checks |
| `warning` / `deferred` | `.orange` | Waiting/mismatch/detached phase, pending restore, validation error, invalid field dash |
| `info` | `.cyan` | In-flight busy status dot, informational toasts |
| `inactive` | `.gray` | Off/idle/disconnected feature icons & indicators |

4. **Boundary & State Opacities** `[Hard review rule]`
   - Card/panel/divider borders MUST use `theme.separator`, and selection bars use `2pt` — see [`TrainerTheme`](../../Sources/Core/UI/TrainerTheme.swift#L173-L179).
   - Use `disabledOpacity = 0.45` for unsupported/disabled rows (`TrainerFeaturePresentation`, unavailable workbench search items) and `unavailableOpacity = 0.65` for temporarily unavailable stat cards (`TrainerStatMetricCard`).

5. **Metric Card Semantic Tint Palette** `[Hard review rule]`
   - Baseline cross-module metric card tints in `TrainerMetricGrid` follow `.pink` for Health/Vitality, `.cyan` for Mana/Energy, `.yellow` for primary Gold/Currency, `theme.warning` for Armor/Shield, and `theme.accent` as the default for Stats, Multipliers, Rerolls, and general counters.
   - Use theme metric tints for game-specific signatures. Tint the glyph and keep the control and value text in their standard foreground colors. The label and symbol identify the metric at every availability state.
   - Hades II groups impact, precision, speed, reach, area, duration, movement, resource use, recovery, capacity, evasion, resistance, chance, and charge by meaning. The primary row keeps the shared Life, Magick, Armor, and Gold colors. Elemental Affinity uses coral Fire, blue Water, sand Earth, mint Air, and violet Aether.
   - The custom tint values have calculated sRGB contrast ratios of 7.33:1 to 11.00:1 against the standard graphite panel. Disabled and unavailable states still use the platform's shared opacity treatments.

---

## 3. Workbench Information Architecture, Copy & Player-Facing Naming

1. **Canonical Section Taxonomy, Order & Icons** `[Hard review rule]`
   - Every module's sidebar and workbench follows the same section rhythm (the `sections` of [Hades II](../../Modules/hades2/workbench.json) and [Hades](../../Modules/hades/workbench.json)):
     1. `values`: `数值调整` / `Values` (`TrainerSemanticIcon.Section.metrics`) — always first. Consolidate **as many directly editable game values as possible** here (vitals, currencies, counters, combat stats, multipliers, resources, etc.) rather than scattering straightforward numeric edits into ad-hoc sections. Because this section naturally grows as a module matures, its collapsed state (`numericControlsExpanded = false` by default) MUST show **strictly 1 always-visible row (`TrainerMetricGrid`, 4 columns) of the 4 most frequently used value controls**, with all remaining editable values placed inside [`TrainerDisclosure`](../../Sources/Core/UI/Components/TrainerDisclosure.swift#L6-L51)`(isExpanded: model.numericControlsExpanded)` (`.padding(.top, 12)`), toggled by a concise **`展开` / `收起` (`Expand` / `Collapse`)** [`TrainerDisclosureButton`](../../Sources/Core/UI/Components/TrainerDisclosure.swift#L53-L89) in the `values` section header (and auto-expanded when workbench search reveals a `.values` destination). Top `values` **may intentionally overlap** with controls placed in lower sections (for example, a frequently toggled multiplier that also needs a prominent lower-section toggle shortcut, or a truly game-unique parallel numeric widget placed in its own domain section).
     2. `common`: `常用功能` / `Common Controls` (`TrainerSemanticIcon.Section.general`) — always follows `values` (**never** replace it with a narrow "Combat" / `战斗能力` section). Its design goal is to assign the easiest-to-remember digit hotkeys (`⌃⌥1`–`⌃⌥9`, `⌃⌥0`) via visible top-to-bottom allocation (`TrainerHotkeyLayout.defaultLayout`): place the game's most frequently used **toggle-style cheats** here (benchmarked against what mature trainers for that game, such as established Windows trainers, cover) in a grouped card (`VStack(spacing: 1)` + `.trainerGroupedRows()`), generally followed at the end of `common` by a standalone [`TrainerTimeWarpRow`](../../Sources/Core/UI/Components/TrainerTimeWarpRow.swift) (`游戏速度` / `Game Speed`), whose hotkeys are **always** `⌃⌥−` (`Control+Option+-`) and `⌃⌥+` (`Control+Option++`).
     3. Game-specific domain sections — **no hard structural restriction** between `common` and `management`; organize remaining sections freely as fits the game's mechanics, keeping section titles concise (2–6 Chinese characters / 1–3 English words) and using [`TrainerSemanticIcon.Section`](../../Sources/Core/UI/TrainerSemanticIcon.swift) where applicable.
     4. `management`: `游戏管理` / `Game Management` (`TrainerSemanticIcon.Section.settings`, `separatedFromPrevious: true`) — always last.

2. **Unified Cross-Game Player Glossary** `[Hard review rule]`
   - Reuse Core `host.*` keys wherever Core already owns the wording (`host.refreshStatus`, `host.disableAll`, `host.shortcutSettings`, `host.saveManagement`, `host.viewLog`, `host.value`, `host.amount`, etc.).
   - Core owns shared workbench titles, standard action labels and common connection state. Module tables add only game-specific wording. Use these exact cross-game terms:

   | Concept | Required `zh-CN` | Required `en` | Forbidden Drift |
   | --- | --- | --- | --- |
   | Time scale row | `游戏速度` | `Game Speed` | `游戏变速`, `Time Warp` |
   | Diagnostics tool | `运行自检` | `Run Diagnostics` | `诊断巡检` |
   | Disclosure header toggle | `展开` / `收起` | `Expand` / `Collapse` | Multi-clause sentences inside header button |
   | Search placeholder / empty | `搜索功能…` / `未找到匹配的功能。` | `Search functions…` / `No matching functions.` | Embedding game names in search placeholder |
   | Action verbs | `应用`, `取消`, `撤销`, `生成`, `获取`, `打开`, `移除` | `Apply`, `Cancel`, `Undo`, `Generate`, `Acquire`, `Open`, `Remove` | Multi-word slogans or ad-hoc synonyms |
   | Probability reset | `恢复默认` / `恢复原生` | `Restore Native` / `Reset` | Invented per-row wording |
   | Current-run Force override | Explicit `强制…（本轮）` | Explicit `Force … for This Run` | Unqualified ambiguous `Force` |

3. **Plain-Language Primary Copy With Concise Troubleshooting Facts** `[Hard review rule]`
   - Lead player-facing labels, tooltips, status lines, banners, and error messages with plain, non-developer wording and **never** expose internal implementation vocabulary (`params`, `desired-state`, `JSONL`, `Hook`, `Lease`, `Phase`, `Waiting`/`Mismatch`/`Detached`, `ViewThatFits`, `Core`, `TrainerNestedPopupButton`, internal symbol/data IDs such as `SecretPoint`/`StoryResetData`, `"runtime observation"`, or `Dummy Preview`). Keep implementation-roadmap labels such as “First journey,” “Next,” and “Later” out of player-facing UI.
   - On build-mismatch or debugger/launch failure errors, you **may** include concise human-comparable troubleshooting facts alongside the plain-language explanation (such as game version, Steam build ID, image UUID, or a brief failure reason) so players can compare versions or report issues cleanly; reserve deep protocol/diagnostic dumps for `TrainerDiagnosticsView` and logs.

4. **Punctuation & Label Formatting** `[Hard review rule]`
   - Complete explanatory sentences, tooltips, empty states, and errors end with `。` (`zh-CN`) or `.` (`en`).
   - Section headings, row titles, metric names, picker choices, and action button verbs carry **no trailing period**.
   - Compound subtitles and badges separate segments cleanly with ` · `.

---

## 4. Window Geometry, Theme Tokens & Cross-Module Visual Parity

1. **Standardized Dimensions & Rhythm (`TrainerTheme.standard`)** `[Hard review rule]`

   All tokens live in [`Sources/Core/UI/TrainerTheme.swift`](../../Sources/Core/UI/TrainerTheme.swift#L79-L145), [`Sources/App.swift`](../../Sources/App.swift#L57-L110), and [`Sources/Core/UI/Components/TrainerSaveEditorShell.swift`](../../Sources/Core/UI/Components/TrainerSaveEditorShell.swift#L234-L318):

   | Category | Token / View | Exact Specification |
   | --- | --- | --- |
   | Main Window | `Window` scene | Default `1160 × 860`, `.windowResizability(.contentMinSize)`, `.windowStyle(.hiddenTitleBar)`, `.windowToolbarStyle(.unified)`, `.toolbarBackground(.hidden, for: .windowToolbar)`, `backgroundColor = .clear` |
   | Viewport Minimum | `TrainerHostView` | `contentMinWidth: 760`, `contentMinHeight: 740` |
   | Sidebar | `TrainerSidebar` | `sidebarWidth: 260`, `sidebarPadding: 18`, `sidebarCardPadding: 14` |
   | Page & Sections | `TrainerWorkbenchViewport`, `TrainerSection`, `.trainerPanel()` | `pagePadding: 28`, `pageSpacing: 22`, `sectionSpacing: 12`, `panelPadding: 20` (default panel horizontal padding uses `rowHorizontalPadding: 22`) |
   | Rows & Icons | `TrainerRow`, `TrainerIconLabel` | `rowHorizontalPadding: 22`, `rowMinimumHeight: 64`, `inlineRowVerticalPadding: 10`, `rowContentSpacing: 16`, `rowIconSpacing: 14`, badge box `40 × 40` (`rowIconSize`), glyph `20 × 20` (`rowGlyphSize`), bg opacity `0.12` active / `0.045` idle |
   | Inline Control Groups | `TrainerTheme` | `inlinePairSpacing: 6` between related controls (label/control, field/unit); `inlineGroupSpacing: 12` between groups; dual inline picker badge/action lanes use `rowContentSpacing: 16` to align with single-picker rows; `compactControlSpacing: 8` for compact management actions |
   | Radii | `.continuous` rounded rects | `panelCornerRadius: 12`, `cardCornerRadius: 10`, `controlCornerRadius: 8`, `compactCornerRadius: 6` |
   | Action Widths | `TrainerActionWidthRole` | `connectionActionWidth: 160`, `compactActionWidth: 88`, `shortcutBadgeMinimumWidth: 52`, `shortcutCaptureWidth: 180` |
   | Picker Widths | `TrainerPickerWidthRole` | `pickerCompactWidth: 152`, `pickerStandardWidth: 216`, `pickerWideWidth: 288`, `pickerActionMaxWidth: 420`, `pickerActionLabelWidth: 200` |
   | Numeric Inputs | `TrainerTheme`, `TrainerNumberField`, metric cards | `compactFieldWidth: 58` (metric cards), `inlineFieldWidth: 64` (short inline numeric fields and multiplier rows), `occurrenceFieldWidth: 82` (percentage/native rows), `resourceFieldWidth: 100` (resource/gain amounts, typed percentage cards/gains, and save retention limits), vital card fields `54pt`; `TrainerNumberField` keeps default `.center` alignment (never override to `.leading`) |
   | Panel Search | `TrainerTheme` & `TrainerSearchField` | `panelSearchWidth: 260` (`TrainerResourceEditor`; `TrainerAcquisitionPanel` uses `minWidth: 128`, `idealWidth`/`maxWidth: 260`) |
   | Cards & Notices | `TrainerListCard`, `TrainerInlineNotice` | `listCardPadding: 12`, `noticePadding: 12`, `noticeFillOpacity: 0.08`, `emptyStatePadding: 24` |
   | Overlays & Tool Windows | Sheets, Popover, Toast, Save Editor | `sheetPadding: 28`, `sheetSpacing: 16`, `popoverDetailsWidth: 360`, `toastMaxWidth: 560`; `.trainerSaveEditorWindow()` = `width: 980`, `minHeight: 700`, `idealHeight: 850`; `TrainerSaveEditorWorkspace` results `minHeight: 300`, ideal `445` (review open) / `610` (closed), review height `240` |

   The Hades II workbench was measured using the real Host shell in an isolated AppKit window on macOS 27.0.1. English and Simplified Chinese gave the same widths with Run Values expanded. AppKit clamped a 1,000 pt resize request to 1,077 pt.

   | Window width | Workbench scroll viewport | Workbench content after page padding |
   | ---: | ---: | ---: |
   | 1,077 pt minimum | 816 pt | 760 pt |
   | 1,160 pt default | 899 pt | 843 pt |
   | 1,280 pt wider window | 1,019 pt | 963 pt |

   Hosted App packaging and Release use Xcode 27.2. Verification checks the linked macOS SDK and declared minimum macOS in the delivered executable, not just the build machine's toolchain. The macOS fixture lane keeps its older SDK for compatibility coverage.

   The viewport starts after the 260 pt sidebar and 1 pt divider. The workbench content column has 28 pt of padding on each side. Compare other modules at these viewport widths when using Hades II as the layout reference.

2. **Cross-Module Geometry Invariants** `[Hard review rule]`

   Any new module must maintain visual parity across both `zh-CN` and `en` (verified through owner visual acceptance):
   - **Eager 4-column metric dashboard**: Metric cards MUST be arranged with [`TrainerMetricGrid`](../../Sources/Core/UI/Components/TrainerMetricGrid.swift) (4 columns, `12pt` spacing). **Never use `LazyVGrid`** for rows containing input fields — scrolling or collapsing lazily recycles `NSTextField` views and silently destroys active drafts.
   - **Row card height parity (`≤ 1.5pt`), zero wrapping height growth & full-width utilization** `[CI-enforced]` (`tests/fixtures/swift/DeclaredPackJourney.swift`): Every card in a `TrainerMetricGrid` row (e.g., `TrainerVitalMetricCard`, `TrainerAmountMetricCard`, `TrainerCounterMetricCard`, `TrainerStatMetricCard`, `TrainerMultiplierMetricCard` in [`TrainerStatControls.swift`](../../Sources/Core/UI/Components/TrainerStatControls.swift)) MUST match its siblings' painted heights within `1.5pt`, and single-value `NSTextField` mid-Y coordinates within `1.0pt`. **No metric card may wrap titles, numeric values, `/` separators, or unit/observed suffixes onto multiple lines or increase card height when numbers or labels are long.** Enforce single-line clipping/scrolling (`usesSingleLineMode = true`, `wraps = false`, `isScrollable = true`) on numeric fields, `.lineLimit(1)` with tightening/scale-down/truncation on card titles, read-only values, and unit suffixes, and flexible field widths that utilize the card's actual available horizontal space instead of cramped narrow fixed boxes.
   - **Reserve header lock footprint**: Lockless metric cards MUST place [`TrainerLockSlot()`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift) (`26 × 24`) in their card header accessory so header height matches locked siblings. Similarly, `TrainerPercentageSettingRow` places `TrainerLockSlot()` when reset is hidden.
   - **Header-to-card spacing**: Measured painted gap between a `TrainerSection` title and the top edge of the first card must stay in `8–18pt` and match sibling modules within `1.5pt`.
   - **Full-size icon badges**: `TrainerIconLabel` MUST keep its `40 × 40` pt badge footprint with its `20 × 20` pt glyph centered without clipping (verified in both `zh-CN` and `en` during owner visual acceptance).

3. **Sidebar Card, Lock & Section Selection Polish (`#639`, `#641`, `#642`, `#645`, `#648`, `#1108`)** `[Hard review rule]`
   - [`TrainerSidebarCard`](../../Sources/Core/UI/TrainerSidebar.swift) owns sidebar card chrome: it renders the module's `24 × 24` official game icon declared via [`TrainerGamePresentation`](../../Sources/Core/Host/TrainerGameModule.swift#L32-L43) (`moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns"`, packaged via `appResources`), a single trailing `8×8` status dot, and the expanded [`TrainerConnectionStatusCard`](../../Sources/Core/UI/Components/TrainerStatusControls.swift#L3-L154) above the section list. Header disclosure uses `.focusable(true, interactions: .activate)` + `.focusEffectDisabled()` so no spurious focus ring wraps collapsed/expanded headers, collapsed cards install a full padded click overlay button across the whole card surface, and the purple selection marker bar belongs on the active section row rather than the outer game card. Keep build and status subtitles out of the card header; use the connection card and its help and detail.
   - Card locks MUST use Core borderless `TrainerLockButton` styling from [`TrainerToggleControl.swift`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift).

---

## 5. Native macOS 26+ `Picker` & Hierarchical Popup Contract

1. **Single Presentation Owner & Localized Titles** `[Hard review rule]`
   - Every in-window SwiftUI `Picker` MUST supply a real localized title (`Picker(text("..."), selection: ...)`, **never `Picker("", ...)`**), apply `.labelsHidden()` when a sibling label owns the row title, and use [`.trainerPicker(_:state:)`](../../Sources/Core/UI/Primitives/TrainerPicker.swift#L38-L43).
   - Attach [`.trainerPicker(_:state:)`](../../Sources/Core/UI/Primitives/TrainerPicker.swift#L38-L43) on `TrainerNestedPopupButton` too (matching [`TrainerPackRows.swift`](../../Sources/Core/Pack/TrainerPackRows.swift)) so width allocation, availability state, and animation suppression align cleanly with sibling `Picker`s.
   - Allowed `TrainerPickerWidthRole` values ([`TrainerTheme.swift`](../../Sources/Core/UI/TrainerTheme.swift#L182-L229)), all applying macOS 26+ `.buttonSizing(.flexible)` so native popups fill their allocated width:
     - `.compactValue`: fixed `152pt` (comparison/slot selectors)
     - `.rowValue`: fixed `216pt` (standard row selectors, Save Editor domain picker)
     - `.rowAction`: `minWidth: 216pt`, `maxWidth: .infinity` (single-picker action rows)
     - `.layoutAllocated`: width proposed by custom parent `Layout` (dual selectors inside `TrainerPickerActionLayout`, `TrainerDualPickerActionRow`, or `TrainerDualInlinePickerLayout`, ensuring paired comparison pickers share balanced columns)
     - `.form`: `minWidth: 216pt`, `idealWidth: 288pt`, `maxWidth: 288pt` (Save Editor source/target bar, sheet forms)
     - `.expanding`: `minWidth: 216pt`, `maxWidth: .infinity` (`TrainerResourceEditor`, stacked `TrainerGroupedOptionPicker`)
   - In Rooms & Rewards, Modify Exit's two native pickers share the overall picker lane of Next Occurrence. Size both rows' shortcut lanes from the same live bindings: leave no slot when neither is bound and reserve the wider badge for both when either is bound.

2. **Hard Prohibitions on `Picker`** `[Hard review rule]`
   - **Never** set custom `.frame(width:)` or content-driven max widths on an in-window `Picker`.
   - **Never** apply raw `.disabled(...)` directly to a `Picker`; pass `state: .interactive` or `state: .unavailable` to `.trainerPicker(...)` so availability maps strictly to the two canonical native popup states.
   - **Never** repaint the popup bezel, draw a fake chevron, or bridge AppKit views to override `Picker` drawing. On macOS 26+, SwiftUI renders `Picker` directly with **no `NSPopUpButton` in the view tree**; repaints leave native graphics visible underneath.
   - **Never** omit `.trainerPicker(...)` on flexible pickers: macOS 26+ defaults pickers to intrinsic button width rather than filling the proposed row allocation (`TrainerPickerWidthModifier` applies `.buttonSizing(.flexible)`).
   - Ancestor animations are stripped automatically by `.trainerPickerWidth` (`transaction.animation = nil; disablesAnimations = true`) so section expansion/selection never animates popup contents.

3. **All Non-Primary Dropdown Metadata, Explanations, Warnings & Disabled Reasons Must Be Muted (`#763`, `#765`, `#834`, `#889`, `#901`)** `[Hard review rule]`
   - Whenever a dropdown choice displays **any non-primary metadata** — including levels, rarities, counts, lock/status annotations, explanatory notes, caveats/warnings (`· ⚠︎ ...`), disabled refusal reasons — or needs section headers / nested submenus, or needs disabled-state hover help (`toolTip`) while matching native double-chevron (`↕`) popup chrome, use [`TrainerNestedPopupButton`](../../Sources/Core/UI/Primitives/TrainerNestedPopupButton.swift) (`NSPopUpButton(frame: .zero, pullsDown: false)` with `usesItemFromMenu = false`) together with `TrainerPopupLabel(primary: String, mutedSuffixes: [String] = [])` and `TrainerPopupMenuEntry` (`.sectionHeader`, `.item`, `.submenu`). Pass `nil` (never `""`) for `toolTip` when the selected leaf's official description should surface on closed-popup hover.
   - **Official descriptions stay on hover**: A content choice with an official player-facing description passes it as its exact leaf’s `toolTip` in `TrainerNestedPopupButton`; the selected leaf also supplies help for the closed control. The target dwell is 200 ms. Do not append descriptions to titles (including Arcana cards). Preserve muted functional metadata, keyboard behavior, disabled choices, and browseability while disconnected. Group headers, trainer options, and content with no official description do not need invented text.
   - **Visual hierarchy inside menus & closed titles**: `TrainerNestedPopupButton` keeps the primary option name in crisp primary label styling while rendering every element of `mutedSuffixes` grayed/muted (`NSColor.secondaryLabelColor` when enabled, `NSColor.tertiaryLabelColor` when disabled). **Never** append levels, rarities, counts, statuses, explanations, or warnings into plain primary strings at full contrast inside a menu item or closed popup title.
   - **SwiftUI `Picker` `.disabled(...)` vs `.selectionDisabled(...)` pitfall**: On macOS, SwiftUI `Picker` ignores `.disabled(...)` on individual option views — the `NSMenuItem` remains clickable unless styled via `.selectionDisabled(...)` (which still lacks multi-tone muted suffixes). For any selector containing disabled entries with refusal reasons, prefer `TrainerNestedPopupButton` with `.item(id:label:enabled:selected:)`.
   - **Exact-leaf & closed-summary warning attribution**: Attach caveat/warning suffixes both on the **exact selectable leaf entry** in the menu AND in the closed popup button's `TrainerPopupLabel` when selected — **never** place a warning only on a parent `.submenu(...)` header where keyboard selection or closed inspection hides it.
   - **Keep hard-ineligible entries visible & decouple catalog browsing (`#720`, `#728`)**: Keep genuinely hard-ineligible entries visible in the menu as disabled items with a muted reason suffix rather than stripping them out (preserving stable ordering and explaining why an entry is unavailable). Whenever a selector's catalog options are already populated (i.e., browsing does not depend on live-process capture), **browsing and selecting catalog items MUST stay interactive even when the execution button (`Acquire` / `Apply` / `Generate`) is unavailable**.
   - Verify muted metadata in both the open menu and the closed value; using the shared popup alone does not supply the label hierarchy.

---

## 6. Action Buttons, Semantic Icons, 7-Phase Features & Shared Controls

1. **Verb Buttons Are Icon-Free Text-Only & Reversible Leases Latch Subdued (`#721`, `#728`, `#1048`)** `[Hard review rule]`
   - [`TrainerPrimaryActionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift) (`.borderedProminent` + `theme.accent`) and [`TrainerSecondaryActionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift) (`.bordered`, optional `latched` / `subduedLatched`) MUST own every text-bearing action/verb button — **including destructive buttons such as `Remove` / `Cancel`**. Verb buttons render **text only — never icons**. Labels use `allowsTightening(true)` and `minimumScaleFactor(0.78)`. They are single-line except for secondary actions in a managed row, which may use two lines.
   - Use `latched: true, subduedLatched: true` when an active hook/lease transforms the button from `Apply` / `Queue` into `Cancel` / `Undo`.
   - Size action buttons exclusively via `TrainerActionWidthRole` (`.automatic`, `.compactRow` = `88pt`, `.managedRow` = `132pt`, `.connection` = `160pt`, `.sheet` = `minWidth 88pt`). **Never** use `.sheet` on main-workbench controls, and **never** cap label/button containers with hardcoded narrow `maxWidth` values (such as `.frame(maxWidth: 88)`) that clip localized text.
   - Reserve icons for [`TrainerSectionButton`](../../Sources/Core/UI/Components/TrainerListControls.swift#L35-L84), [`TrainerResetButton`](../../Sources/Core/UI/Components/TrainerListControls.swift#L4-L33) (`26 × 24`, `.mini`), [`TrainerSelectionControl`](../../Sources/Core/UI/Components/TrainerListControls.swift) (`24 × 24`), [`TrainerOverflowMenu`](../../Sources/Core/UI/Components/TrainerListControls.swift) (`ellipsis`), and compact toolbar icon buttons.

2. **Semantic Icons** `[Hard review rule]`
   - Choose a typed [TrainerSemanticIcon](../../Sources/Core/UI/TrainerSemanticIcon.swift) once in the feature catalog or destination. Rows, cards, search results and shortcuts reuse it. Map dynamic resources and Save domains by stable ID in the module. Keep glyph drawing and sizing in Core [TrainerGlyph](../../Sources/Core/UI/Primitives/TrainerGlyph.swift). Native control affordances and official sidebar artwork remain separate.
   - Check monochrome silhouettes at 12 pt (metrics), 16 pt (compact) and 20 pt (rows) at 1× and 2×. Preserve open counters and gaps. Use the title and control to convey lock, multiplier or unlimited state. Keep adjacent actions with different outcomes visually distinct.

3. **7-Phase Durable Feature State Machine** `[Regression-tested]` `[Hard review rule]`
   - All durable boolean/multiplier features MUST project their state through [`TrainerFeaturePresentation`](../../Sources/Core/UI/Components/TrainerFeatureControls.swift#L20-L94) into `TrainerFeatureControlState`:

| Phase | Condition | Tint | Interactive (`supported && canEditDesired`) |
| --- | --- | --- | --- |
| `.unsupported` | `!supported` | `.secondary` (`opacity: 0.45`) | `false` |
| `.off` | `!enabled` | `.secondary` | `canEditDesired` |
| `.active` | `connected && active` | `theme.accent` | `canEditDesired` |
| `.pending` | `connected && activationPending` | `theme.accent` | `canEditDesired` |
| `.waiting` | `connected && (dormant \|\| !canActivate)` | `theme.warning` (`isWarning = true`) | `canEditDesired` |
| `.mismatch` | `connected && !active && !dormant && canActivate` | `theme.warning` (`isWarning = true`) | `canEditDesired` |
| `.detached` | `!connected` | `theme.warning` | `canEditDesired` |

   - **`activationPending` is request-scoped only**: `true` solely while an explicit desired-intent request is in flight awaiting reply/observation — **never drive it with a wall-clock timer**.
   - **Tooltip placement rule**: Feature description `helpText` MUST be attached to the leading `TrainerIconLabel` only (as [`TrainerFeatureToggleRow`](../../Sources/Core/UI/Components/TrainerFeatureControls.swift#L132-L165) does) — **never attach `.help(...)` to the whole row**, or it replaces the switch's own phase explanation tooltip (`host.feature.phase.*`).

4. **Shared Composites, Declarative Cheat Renderers & Card Composition (`#828`, `#833`, `#841`, `#881`)** `[Hard review rule]`
   - **Toggles & Checkboxes**: Use [`TrainerToggleControl`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift#L8-L63) (`.switch`, `.regular`, `.fixedSize()`) and [`TrainerCheckboxControl`](../../Sources/Core/UI/Primitives/TrainerToggleControl.swift#L68-L90).
   - Show only implemented controls. Keep an implemented feature visible with its current reason when a target, selection or run is missing. Keep future work out of the page, search and shortcut settings. Search must reach each additional management tool and use the same availability as its launcher.
   - **Declarative Cheat Renderers (`#828`, `#841`)**: New modules with standard toggle, multiplier/value, lock, or one-shot cheats MUST bind their typed catalog (`TrainerCheatCatalog`, `TrainerCheatDefinition`, `TrainerCheatKind`) to Core renderers in [`TrainerCheatRenderer.swift`](../../Sources/Core/Cheats/TrainerCheatRenderer.swift) (`TrainerCheatToggleRow`, `TrainerCheatMultiplierRow`, `TrainerCheatMultiplierCard`, `TrainerCheatOneShotRow`).
   - **Numeric card units**: Pass the typed field to percentage cards and paired rows rather than supplying a free-form multiplier suffix. Custom editors derive the same information from the field, rule or provider metadata. Display relative scale as percent of the declared basis (100% is unchanged), absolute probability as percent of the roll, and additive bonuses as percentage points. Derive placeholder, readback, inline error, preview from that same definition. A count does not use a percentage suffix. Keep native/automatic, pending, unavailable and observed numeric states distinguishable; do not round or send an edited value from a compact display string. Record each typed multiplier card or row in the [scoped numeric inventory](game-module-standard.md#11-test-harness--ci-tribal-knowledge), even if it uses an existing field.
   - **Numeric readback provenance** [Regression-tested]: Follow the [per-field inventory](workbench-numeric-readback.tsv). Show numeric samples as current only when reported for the current session/owner. Show acknowledged historical samples explicitly as past, never in place of a fresh sample. A missing value is distinct from an observed zero or neutral coefficient. A reported coefficient, preset, or saved lock target is not final damage, price, movement speed or game clock speed. When the protocol contains separate targets and measurements, show them separately; a non-measured coefficient editor uses the protocol's reported value, not its saved target. Settings may remain editable offline as settings. Passive readings, refreshes, and unchanged editor exits must not emit a write.
   - **Grouped Cards & `VStack(spacing: 1)` Row Separation**: Inside `.trainerGroupedRows()`, stack sibling `TrainerRow` / `TrainerLabeledControlRow` controls with **`VStack(spacing: 1)`** (NEVER `VStack(spacing: 0)` paired with manual `Divider()`). Keep one cohesive control family per card, separating distinct cards by `theme.sectionSpacing` (`12pt`), and **never nest [`TrainerTimeWarpRow`](../../Sources/Core/UI/Components/TrainerTimeWarpRow.swift) inside another `.trainerGroupedRows()` card** (it applies `.trainerGroupedRows()` itself).
   - **Dynamic Multi-Row Caption & Shortcut-Lane Equalization (`#833`, `#881`)**: Equalize stacked dual-picker captions via a hidden `ZStack` of sibling captions (see `exactBoonCaption` in the former [`Hades2BoonAcquisitionPanel.swift`](https://github.com/TeaganRicardo/MacGamingTrainer/blob/ca7580cf9807500dcd363736eb69f74ed9228fb8/Modules/hades2/frontend/Views/Hades2BoonAcquisitionPanel.swift)), AND equalize panel-local trailing shortcut badge lanes via [`.trainerShortcutBadgeLane(_:)`](../../Sources/Core/UI/Primitives/TrainerBadge.swift) or a `ZStack(alignment: .leading)` holding `.hidden()` copies of every sibling row's live [`TrainerShortcutBadgeSlot`](../../Sources/Core/UI/Primitives/TrainerBadge.swift) — **never hardcode `Color.clear.frame(width: theme.shortcutBadgeMinimumWidth)`**, which breaks when a player rebinds a wider shortcut chord (e.g., `⌃⌥⇧⌘F12`).
   - **Inline Option Wrapping Inside `64pt` Rows (`#833`)**: Optional inline checkboxes/toggles sharing a `64pt` row MUST wrap labels cleanly using `.fixedSize()` + `ViewThatFits` (or equivalent width-preserving container) so neither `en` nor `zh-CN` overlaps adjacent controls.
   - **Resource Editors & Selection Repair**: [`TrainerResourceEditor`](../../Sources/Core/UI/Components/TrainerResourceControls.swift#L26-L165) MUST keep `.id(selection)` on its `TrainerNumberField` AND reconcile `selection` when search filtering or catalog updates exclude the active ID (using [`TrainerOrderedOptionReconciler`](../../Sources/Core/UI/TrainerOrderedOptionReconciler.swift#L17-L25) or catalog observers) so the Picker never goes blank while its amount field targets a hidden item.
   - **Game Time Scale & Standard Shortcuts**: Simulation / game-speed controls MUST use [`TrainerTimeWarpRow`](../../Sources/Core/UI/Components/TrainerTimeWarpRow.swift) (`defaultMapping`: anchored log `[0.1, 0.5, 1.0, 2.0, 5.0]`, detents `[0.5, 1.0, 2.0]`, slider width `200pt`), without a separate actual/pending speed caption, and wire `decreaseGameSpeed` / `increaseGameSpeed` shortcuts (`decreaseShortcut:` / `increaseShortcut:`). Always bind them as dedicated chords **`⌃⌥−`** (`Control+Option+-`, `keyCode: 27`) and **`⌃⌥+`** (`Control+Option++`, `keyCode: 24`) via `TrainerHotkeyLayout.defaultLayout(..., dedicated:)` so they never consume the sequential `⌃⌥1`–`⌃⌥0` digit hotkeys.
   - **Other Standard Rows**: [`TrainerDualPickerActionRow`](../../Sources/Core/UI/Components/TrainerDualPickerActionRow.swift), [`TrainerDualInlinePickerLayout`](../../Sources/Core/UI/Components/TrainerDualInlinePickerLayout.swift), [`TrainerGroupedOptionPicker`](../../Sources/Core/UI/Components/TrainerResourceControls.swift#L168-L265), [`TrainerPercentageSettingRow`](../../Sources/Core/UI/Components/TrainerPercentageSettingRow.swift), [`TrainerAcquisitionPanel`](../../Sources/Core/UI/Components/TrainerAcquisitionPanel.swift), [`TrainerManagedRowLayout`](../../Sources/Core/UI/Components/TrainerManagedRowLayout.swift).

---

## 7. Responsive Layout, Disclosure & View Identity Stability

0. **Zero Workbench Box Height Shift** `[Regression-tested]` `[Hard review rule]`
   - Main workbench cards, rows, and sidebar cards MUST keep constant vertical geometry across connection, selection, search-filter, and lease state changes (outside explicit user-triggered `TrainerDisclosure` panels).
   - Never inject dynamic `.caption` status/limitation lines, `TrainerEmptyState` blocks, or `TrainerInlineNotice` banners inside main workbench panels/rows. Surface empty/unavailable states inside the disabled selector placeholder and control-scoped help instead, and never nest `.trainerGroupedRows()` inside `.trainerPanel()`.

1. **No View-Branch Switching for Responsive Layout** `[Hard review rule]`
   - **Never** switch structural containers by width, e.g. `if isNarrow { VStack { ... } } else { HStack { ... } }`. Rebuilding the view tree drops AppKit first-responder focus, cancels active IME composition, and loses unsaved drafts on window resize or `en` ↔ `zh-CN` switching.
   - Instead, rearrange subviews with custom SwiftUI `Layout` implementations (`TrainerSheetHeaderLayout` in [`TrainerSheetScaffold.swift`](../../Sources/Core/UI/Components/TrainerSheetScaffold.swift#L55-L106), [`TrainerPickerActionLayout`](../../Sources/Core/UI/TrainerPickerActionLayout.swift), [`TrainerDualInlinePickerLayout`](../../Sources/Core/UI/Components/TrainerDualInlinePickerLayout.swift), [`TrainerInlineWrapLayout`](../../Sources/Core/UI/Components/TrainerInlineWrapLayout.swift), `TrainerDualPickerActionLayout`).

2. **`TrainerPickerActionLayout` Direct-Children Rule** `[Hard review rule]`
   - When using `TrainerLabeledControlRow(..., layout: .pickerAction)`, pass the Picker and trailing controls (e.g., `TrainerShortcutBadgeSlot`, `TrainerSecondaryActionButton`) as direct siblings — **never wrap trailing controls in an intermediate `HStack`**. Nested `HStack`s under-report intrinsic badge (`52pt` minimum) and compact action (`88pt` minimum) widths to [`TrainerPickerActionSizing`](../../Sources/Core/UI/TrainerPickerActionSizing.swift), causing clipping next to a flexible `Picker`. Also note that nil/empty `TrainerShortcutBadgeSlot` views report `< 0.5pt` width and collapse with zero phantom gap.

3. **Retaining Children Across Expand/Collapse & Accordion Height Animation** `[Hard review rule]`
   - **Never** gate collapsible panels containing controls/inputs behind `if expanded { ... }`. Always wrap them in [`TrainerDisclosure`](../../Sources/Core/UI/Components/TrainerDisclosure.swift#L6-L51) paired with [`TrainerDisclosureButton`](../../Sources/Core/UI/Components/TrainerDisclosure.swift#L53-L89), which keeps the view tree mounted, disables hit-testing/accessibility when collapsed, and keeps scrolled-to outside editors visible via `TrainerDisclosureFocusAnchor`.
   - **No `.frame(height: expanded ? nil : 0)` animation**: Switching SwiftUI frame height between `nil` and `0` snaps instantaneously on macOS even inside `withAnimation`. Accordions that clip variable content (see [`TrainerSidebarCard`](../../Sources/Core/UI/TrainerSidebar.swift#L6-L157)) MUST measure the unclipped intrinsic height into `@State` using a `PreferenceKey` (updated in a non-animated `Transaction`) and animate a numeric `CGFloat` via `AnimatableModifier`.

---

## 8. Text Input, IME, Focus, Click-Away, AppKit Bridges & Sheets

1. **Draft Isolation, `completion.changed` No-Op & Reset Barrier** `[Regression-tested]` `[Hard review rule]`
   - Use [`TrainerTextField`](../../Sources/Core/UI/Primitives/TrainerTextField.swift) / [`TrainerNumberField`](../../Sources/Core/UI/Primitives/TrainerField.swift) backed by [`TrainerObservedDrafts`](../../Sources/Core/UI/TrainerObservedDrafts.swift) (`.trainerObservedDrafts(...)`) so background observations never overwrite the currently focused field while keeping unfocused fields synced.
   - **Numeric vs free-form text alignment**: [`TrainerNumberField`](../../Sources/Core/UI/Primitives/TrainerField.swift) defaults to `.center` alignment for numeric inputs (never override to `.leading`); [`TrainerTextField`](../../Sources/Core/UI/Primitives/TrainerTextField.swift) keeps default `.left` alignment for free-form text, search fields, profile names, and Save Editor form fields.
   - **Mandatory `guard completion.changed` no-op**: Every `onCommit` handler MUST start with `guard completion.changed else { return completion.text }` so focusing and blurring/tabbing through an unchanged field never sends phantom mutations or feedback toasts.
   - **Live vs desired draft reset barrier**: Clear live-observed drafts (`vitals`, resources, stats) to `""` on disconnect, and bump an `editGeneration` identity barrier on session/run resets (as in [`TrainerPackResourceEditor.swift`](../../Sources/Core/Pack/TrainerPackResourceEditor.swift)) so stale drafts and orange validation frames cannot carry into a new run.
   - **No keystroke commits**: Modules validate once inside `onCommit(TrainerTextField.Completion)`. Return commits by calling `window?.makeFirstResponder(nil)` and consuming the Return event (`return true`) so AppKit does not re-select text and leave the editor open.
   - **IME-safe Escape**: Escape checks `!textView.hasMarkedText()` before cancelling; marked composition stays native. Confirmed Escape restores `initial` and `initialValidationMessage`, then fires `onCancel?()`.
   - **Sticky validation errors**: Returning `completion.rejected(message:restoring:)` displays an immediate `1.5pt` dashed (`[3, 2]`) `NSColor.systemOrange` `CAShapeLayer` outline (no fade animation) plus `toolTip`. Re-focusing and blurring an unchanged rejected draft preserves the error until corrected, cancelled, or superseded by a new background observation (`refreshObservation()`).
   - **Disclosure suspension**: [`TrainerTextEditingDismissal`](../../Sources/Core/UI/Primitives/TrainerTextField.swift#L615-L648) (installed via `.trainerDismissTextEditingOnClickAway()` on the shell and Save Editor windows) checks [`TrainerDisclosureClickIntent.contains(event)`](../../Sources/Core/UI/Components/TrainerDisclosure.swift#L94-L123) so clicking a collapse button suspends the draft (`suspendForDisclosure`) without committing or discarding it, preserving unfinished IME composition.

2. **AppKit `NSViewRepresentable` Guardrails** `[Hard review rule]`
   - **Compare before assigning in `updateNSView`**: Every `NSTextField` property assignment (`placeholderString`, `font`, `alignment`, `isEnabled`, `isBezeled`, `drawsBackground`, `textColor`, accessibility fields) MUST be guarded by `if field.prop != desired`. Assigning unchanged properties during SwiftUI updates triggers AppKit layout invalidation and can crash/re-enter `AttributeGraph` after edit blur.
   - **Never assign `NSTextField.isBordered`**: Setting `isBordered` — even `false` — causes AppKit to clear a `.roundedBezel` border (`TrainerTextField.configure` uses `isBezeled`, `bezelStyle = .roundedBezel`, `drawsBackground = false`).
   - **Never synchronously notify end-editing during `dismantleNSView`**: [`TrainerTextField.Coordinator.cancel`](../../Sources/Core/UI/Primitives/TrainerTextField.swift#L290-L319) queues `onEditingChanged(false)` asynchronously with generation/owner checks so teardown inside a SwiftUI update cannot mutate `@Published` state synchronously or clear a replacement editor sharing the same logical focus key.

3. **Modal Sheets (`TrainerSheetScaffold`, `TrainerSheetLifetime` & `.trainerSheetDoneGestures`) (`#749`, `#753`, `#757`, `#758`)** `[Hard review rule]`
   - Modal sheets MUST use [`TrainerSheetScaffold`](../../Sources/Core/UI/Components/TrainerSheetScaffold.swift#L6-L51) (`padding: 28`, `spacing: 16`, reflowing `TrainerSheetHeaderLayout`, `.trainerSurface(.canvas)`).
   - Guard async work or delayed callbacks tied to a presented sheet with [`TrainerSheetLifetime`](../../Sources/Core/UI/Components/TrainerSheetLifetime.swift) (`appear()`, `invalidate()`, `accepts(presentationID)`) so closing and re-opening a sheet never applies stale async completions to the new presentation.
   - Wire sheet completion through [`.trainerSheetDoneGestures(enabled:outsideWindowClicks:perform:)`](../../Sources/Core/UI/Components/TrainerSheetScaffold.swift#L112-L125) and matching `.defaultAction` / `.cancelAction` footer bindings. Return (`keyCode 36`), numeric Enter (`76`), Escape (`53`) without modifiers, and clicks on the parent window all invoke the **exact same Done callback** as the footer Done button:
     1. If an active `NSTextView` has `hasMarkedText()`, let the IME finish first.
     2. If it is a field editor, call `window.makeFirstResponder(nil)` first and abort dismiss if validation rejects focus resignation.
     3. In multiline `NSTextView` (`!editor.isFieldEditor`, such as `TrainerSaveJSONEditorView`), `Shift-Return` inserts a newline while unmodified `Return` finishes Done.
     4. Return `nil` from the event monitor so parent-window clicks never bleed through to blocked controls.
   - **Capture guard & safe Done**: Pressing `Esc` during shortcut key capture cancels capture **only** — it MUST NOT close the sheet or Settings window. Neutral Done/Close buttons and gestures MUST NEVER silently trigger unrequested Save, Restore, or Delete mutations.

---

## 9. Motion & Page-Visibility Isolation

1. **Four Strict `TrainerMotion` Roles** `[Hard review rule]`

   All animations MUST come from [`TrainerMotion`](../../Sources/Core/UI/TrainerMotion.swift):

   | Role | Timing | Allowed Usage |
   | --- | --- | --- |
   | `.directManipulation` | `0s` (`nil`) | Pointer drags, direct input tracking, slider thumb following |
   | `.selection` | `0.18s .smooth` | Selection highlights, game page fade, lock icon transition, hover/focus stroke fades |
   | `.disclosure` | `0.24s .smooth` | `TrainerDisclosure`, `TrainerSidebarCard` height/opacity, Save Editor review pane reveal |
   | `.transientFeedback` | `0.16s .easeOut` | Opacity-only transitions on toasts, status dots, banners, empty states |

   - **Never** attach blanket animations to live observations, backend payloads, or polling state.
   - **Never** animate toasts/notices via spatial sliding through content (opacity only).
   - Native controls (`Toggle`, `Button`, `Picker`) retain their system motion.
   - [`TrainerMappedSlider`](../../Sources/Core/UI/Primitives/TrainerMappedSlider.swift) uses zero animation during drag, applies `.interactiveSpring(response: 0.18, dampingFraction: 0.82, blendDuration: 0.04)` only on keyboard/mouse settle, cleans up previews on `@GestureState` cancellation (not just `onEnded`).

2. **Visibility Isolation Rule (`TrainerGamePageVisibilityGate`)** `[Hard review rule]`
   - [`TrainerGamePages`](../../Sources/Core/Host/TrainerGamePages.swift#L28-L38) builds a game page on its first selection and then keeps it mounted in a `ZStack` (using `.opacity`, `.allowsHitTesting`, `.zIndex`). Those do not stop AppKit from tracking the `toolTip` and keyboard focus of the page's native controls, so the shared viewport also hides its `NSScrollView` on deselection without waiting for the outgoing fade (`#2280`). The incoming page keeps its selection fade; obsolete queued hides must not affect a later selection. Launch builds only the selected page, so each added module costs no page build or page memory until the player opens it (`#1118`). A page the player returns to keeps its drafts, scroll position and section state.
   - A page MUST NOT be the only place where its game's work runs. Target monitoring, hotkeys, connection, Save management and localization registration belong to the game's `TrainerGameContext` or model, so they work before the player opens the page. A page's `onAppear` may add a refresh, as `TrainerHostView` does for the target monitor.
   - Subscribe to [`TrainerGamePageVisibilityGate` / `TrainerGamePageVisibilityObserver`](../../Sources/Core/Host/TrainerGameContext.swift#L27-L69) **at the narrowest leaf view that needs visibility** (e.g., an individual slider, `TrainerWorkbenchSearchField`, `TrainerFeedbackOverlay`, `TrainerCurrentIssuesEntry`, or `TrainerDisclosure`). **Never** attach it at a module's root page view, or switching games invalidates and diffs the entire workbench tree.

3. **One View per Workbench Section (`#1112`)** `[Regression-tested]` `[Hard review rule]`
   - A module page is one view per workbench section, reading the module's `@Observable` model ([module standard §2.3](game-module-standard.md#2-architecture-module-boundaries--core-purity)). Each section's body reads only the state that section shows, so a change redraws that section and no other.
   - The page root stacks the sections, presents sheets and observes page visibility. It reads nothing else from the model. Pass the model to each section; never pass values read at the root, since that redraws every section whenever one of those values changes.
   - Read `trainerManagementGroups` only in the Management section, and pass it to `TrainerManagementGroups`. The Host rebuilds those groups whenever its own state changes, and only that view follows it.
   - The page frame (`TrainerHostView`) does not observe the Host context. The context publishes several times per setting edit, and a rebuilt page environment updates every control on the page, even when no section body runs.
   - The [Core pack renderer](../../Sources/Core/Pack/TrainerPackView.swift) owns this structure.

---

## 10. Feedback, Current Issues, Workbench Search, Management & Tool Windows

1. **Ephemeral Toasts vs Persistent Current Issues** `[Hard review rule]`
   - [`TrainerFeedbackNotice`](../../Sources/Core/UI/TrainerFeedbackOverlay.swift#L10-L19) is an ephemeral event (`UUID()` identity per event, even for identical copy). [`TrainerFeedbackTiming`](../../Sources/Core/UI/TrainerFeedbackTiming.swift) holds ordinary notices for `6s` and warnings for `8s` (+ `0.25s` fade), pausing on hover, action focus, open Details popover, or hidden game page.
   - [`TrainerCurrentIssue`](../../Sources/Core/UI/TrainerCurrentIssues.swift#L5-L15) (`model.hostCurrentIssues`) MUST be a **bounded projection of current unresolved owner state** — never an append-only notification history. The sidebar entry disappears and closes its Details popover as soon as `issues.isEmpty` or the page hides.
   - Reserve [`TrainerInlineNotice`](../../Sources/Core/UI/Components/TrainerListControls.swift) for modal sheets, Save Editors, and dedicated tool windows that own workflow-specific guidance or recovery — do not insert it dynamically inside main workbench cards or add a module-wide banner above the controls. Keep persistent session warnings in the Host sidebar.

2. **Workbench Search Contract** `[Regression-tested]` `[Hard review rule]`
   - `TrainerWorkbenchSearchCatalog` uses [`TrainerWorkbenchSearch.matches`](../../Sources/Core/UI/TrainerWorkbenchSearch.swift#L5-L14) (case/diacritic-insensitive `en_US_POSIX` multi-word match preserving module destination order) and [`TrainerWorkbenchSearchField`](../../Sources/Core/UI/Components/TrainerWorkbenchSearchField.swift).
   - Search is **navigation-only** — it reveals and navigates to a section/control (expanding any enclosing disclosure), never executing a game mutation on selection, and **preferring section navigation over opening surprise modal sheets** when targeting Management entries.
   - Availability (`isAvailable`) and `unavailableReason` MUST read the same capability state as the destination control.
   - `TrainerWorkbenchSearchPresentation` re-evaluates against the live query inside `submit`/`select` (clearing via the clear button submits before SwiftUI body recomputes) and ignores Up/Down/Return while an IME has marked text (`TrainerSearchNativeInput`).

3. **Tool Window Ownership (`TrainerToolWindows`)** `[Regression-tested]` `[Hard review rule]`
   - Modules **must not** allocate raw `NSWindow` instances. Open auxiliary windows exclusively through `@Environment(\.trainerToolWindows)` (`TrainerToolWindowStore` in [`Sources/Core/UI/TrainerToolWindows.swift`](../../Sources/Core/UI/TrainerToolWindows.swift)).
   - `TrainerToolWindowStore.open(id:title:content:)` brings an existing window to front **before invoking the `content()` factory** so re-opening never re-reads disk or clobbers staged Save Editor drafts.
   - Provide `canClose` (`{ !model.busy }`) and `onClose` cleanup; host termination checks `toolWindows.canCloseAll`.
   - Switching games ([`TrainerGameSelectionFocus`](../../Sources/Core/Host/TrainerGamePages.swift#L50-L73)) resigns active field editors in the main window only — never in open independent tool windows.

4. **Shared Management, Shortcuts, Diagnostics & Core Save Foundation (`#607`, `#749`, `#752`, `#757`, `#758`, `#902`, `#996`)** `[Regression-tested]` `[Hard review rule]`
   - Route sidebar/page/menu management actions through `TrainerManagementCatalog` (`TrainerManagementGroups`), Profiles through `TrainerProfileManagerView` ([`TrainerProfileSelection`](../../Sources/Core/UI/Components/TrainerProfileSelection.swift) + `isNewer` newer-schema visibility), and Diagnostics through [`TrainerDiagnosticsView`](../../Sources/Core/UI/Components/TrainerDiagnosticsView.swift).
   - Use one Game Management panel with the shared wrapping text-action groups (`Daily`, `Settings`, `Maintenance`) when they have actions. Use the catalog's Host defaults for log utilities and Save Management where supported. Keep Launch, Connect, and Disconnect in the sidebar connection card.
   - **Save Editor Foundation vs Per-Game Customization**: Because save structures differ deeply per game, Save Editors are expected to be customized per game while relying on Core strictly as the **foundation layer** (Core Save transactions, [`TrainerStructuredSaveEditorClient`](../../Sources/Core/Save/TrainerStructuredSaveEditorClient.swift), `.trainerSaveEditorWindow()`, and reusable [`TrainerSaveEditorShell`](../../Sources/Core/UI/Components/TrainerSaveEditorShell.swift) chrome such as `TrainerSaveEditorWindowHeader`, `TrainerSaveEditorWorkbenchBar`, `TrainerSaveEditorWorkspace`, `TrainerSaveEditorReviewHeader`, and failure/recovery banners). Modules whose save data fits generic tabular catalogs may use [`TrainerSaveEditorModel.makeWindow`](../../Sources/Core/Save/TrainerSaveEditorModel.swift) / [`TrainerSaveEditorView`](../../Sources/Core/Save/TrainerSaveEditorView.swift) directly; customized Save Editors MUST build on those Core foundation controls and transactions rather than re-inventing chrome or transactional semantics. See [`docs/reference/core/management-workflows.md`](../reference/core/management-workflows.md).
   - **Fixed Panic Chord Display (`#607`, `#749`, `#752`)**: [`TrainerShortcutSettingsView`](../../Sources/Core/UI/Components/TrainerShortcutSettingsView.swift) displays the non-editable global Disable-All hotkey `⌃⌥⌫` ([`TrainerHotkeyLayout.disableAllChord`](../../Sources/Core/Input/HotkeyChord.swift)). Never duplicate Disable-All with a menu `.keyboardShortcut(...)` or show an inline badge on row controls.
   - **Honest Diagnostics Counters**: `TrainerDiagnosticsView` (`TrainerDiagnosticStatus`: `.passed`, `.warning`, `.failed`, `.unknown`) MUST compute totals from **actually displayed checks** — `.unknown` MUST NEVER be rolled into `.passed`, and warnings keep distinct warning styling rather than looking like hard failures.
   - **Pageable Save Editor State & Draft Preservation (`#757`, `#758`, `#902`, `#996`)**: Pageable Save Editor workspaces MUST gate Next/Prev buttons on `canNextPage` / `canPreviousPage`, record `pageHistory` **only on valid page replies**, reset cursor/offset to `0` when filters/scopes change, and preserve valid inline field drafts after an in-place hot Apply.

---

## 11. Choosing a UI Reference

Use Hades II as a worked example for game-shaped choices such as section placement, control choice, and wording. Start module code from the [declared Reference pack](../../ContractFixtures/reference_pack) and use Core's shared UI. Follow the rules above rather than copying a shipped page wholesale.

[Reference Grade #1232](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1232) records the completed fixes and native fixture results. Rendered-App acceptance remains the owner check in [§12](#12-ui-verification-matrix).

---

## 12. UI Verification Matrix

Before merging any new module or Core/module UI change, verify all applicable items:

| Check | Automated / Manual | What Must Pass |
| --- | --- | --- |
| Headless model, save & context contracts | Module macOS & Linux suites (`[Regression-tested]`) | Numeric completion/validation, lock & feature state machines, Save Editor transactions, search & capability gates, multi-game isolation |
| Rendered app acceptance | User-run (`[Hard review rule]`) | Visual check of live App per `AGENTS.md` ("Before a release"): narrow bilingual window (~760pt) without clipped trailing controls or badges; composing IME text across section disclosures without committing partial input; cancelling a draft without writing (`Esc` vs field blur); switching focus, profile, or game page away from an active draft without mutating hidden/inactive pages |
