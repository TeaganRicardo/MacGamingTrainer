# Game module UX acceptance

Use this checklist for a new game module or changes to a game's workbench or tools.

- Map each section, picker, action, editable input, alert and save workflow to an equivalent Hades or Hades II interaction role. Compose existing TrainerCore controls and theme roles. Game modules supply names, capabilities, state and actions. They do not define a second picker, button, disclosure, alignment or typography system. If a genuinely new role is needed, propose a shared component separately before using it.
- Render the same first-level sections, order and actionable row locations when stopped, externally launched, at the menu, connected and blocked. Show available catalogs as read-only previews. For runtime-dependent fields use shared unavailable or empty states in place. Distinguish browsing, dormant configuration, and live-only changes. Keep offline tools reachable independently.
- The sidebar shows the next action that actually works. Any difference in launch, connection, or save semantics belongs to the game module and should be apparent in the common UI.
- One shared heading, help or status role per relevant group. Retain necessary prerequisites, observed values and useful errors. Avoid repetitive local fine print, local font and sizing rules, or a unique default selection and keyboard path for the same kind of picker.
- Readiness, capability and lifetime checks are common inputs for controls, keyboard shortcuts and search. Recheck on dispatch. Each available search result reaches its control, while an unavailable match explains the unmet condition with no dead action.
- A background observation does not own a user's edit or clear its error. Preserve priority and serialized transport for real actions; do not represent desired values as observed or automatically repeat an unconfirmed write. Debounce and validate intents at the correct lifetime.
- Keep the edit and input through a negative or pending acknowledgment; close only when the current edit is accepted. Staging, confirmed Apply with verified backup, and external export each report a distinct result. Tell players how an exported mod is enabled; do not report that a generated file is active in-game.

## Evidence before integration

1. In the actual native window, compare the selected reference and the new module at minimum and usual widths, in English and Simplified Chinese, with identical scaling and appearance. Check heading and button alignment, type roles, number baselines, stable section navigation and disabled affordances. Use the existing native hierarchy and picker alignment assertions, not complete-image pixel equality.
2. Click and use Tab/Return/Escape through launch, waiting and active state, picker/disclosure/search, delayed or rejected edits, then switch game pages. Test owner changes and delayed replies. Assert request count and user-visible state in a fixture; use synthetic saves for commit/backup checks.
3. Report the pinned commit and separate source inspection, model tests, native UI tests and supported-game observation. A fixture or build pass does not replace native interaction acceptance. During iterations use the module fast lane; before integration keep the existing full macOS and Linux checks and test both Hades modules if any common behavior changed.
