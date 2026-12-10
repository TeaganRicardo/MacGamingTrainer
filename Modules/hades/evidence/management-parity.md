# Hades management and Save Editor scope

Parent: [#573](https://github.com/TeaganRicardo/MacGamingTrainer/issues/573).
Semantic Save Editor delivery: [#584](https://github.com/TeaganRicardo/MacGamingTrainer/issues/584).

The integrated Hades I batch has separate source-backed maps for [Common and Boons & Effects](38284-10929685/combat_effects.md) and [Resources, Gathering, Rooms & Rewards](38284-10929685/rooms_resources.md). Their live one-shot state remains outside feature profiles.

## Management entrypoints

| Player task | Hades II owner | Hades I owner |
| --- | --- | --- |
| Refresh connection/runtime observation | Host session + game model | Same Host session, Hades `status` |
| Disable all continuous intent | Game adapter/runtime + process speed | Hades adapter/runtime + process speed |
| Save backups, staged restore, recovery | Core Save tool window | Same Core Save tool window, Hades membership provider |
| Shortcut settings | Host capture controls, game shortcut store | Same controls, Hades shortcut store |
| Feature presets | Hades II Profile service | Hades `HadesProfileStore`, separate `hades/profiles` directory and schema |
| Current session, history, completed-log cleanup | Host `TrainerLogSink` | Same Host owner, Hades target-process lifetime |
| Diagnostics and export | Game observation/report + Host logs | Hades observation/report + current Host-owned log files |
| Semantic Save Editor | Hades II document/workspace and codec | Hades-owned version-16 document, typed domains/Advanced, pinned workspaces and native tool windows; [evidence and execution boundary](38284-10929685/save_editor.md) |
| Re-sign/restore game image | Hades II image preparation | No Hades I preparation workflow is claimed |

The Management section uses Daily Actions, Settings & Profiles, and Maintenance & Diagnostics groups. Controls use the existing Host panels/buttons/sheets, collapse into vertical layouts when needed, and appear in bilingual workbench search. Profiles and diagnostics close their page-anchored sheets when the game page is hidden. The existing Save tool window keeps its original persistent game context.

## Feature profile semantics

A profile stores Hades continuous feature preferences, the game-native simulation-speed multiplier, and optional normalized shortcut bindings (`shortcuts`). Older profiles without `shortcuts` keep existing bindings unchanged, and an unsupported shortcut layout version preserves existing shortcuts while surfacing a localization warning on dismissal-clearable sheet state (`profileShortcutWarning`). It does not store native saves, absolute hero/resource edits, acquisition/removal actions or room tokens. The profile format is independently owned by `Modules/hades/backend/profiles.py`: the feature-set schema version owned by `PREFERENCE_SCHEMA_VERSION` in `Modules/hades/backend/schema.py` (older versions migrate on read), `gameID: hades`, normalized name, update time, and validated `DEFAULT_PREFERENCES` values. A Hades II/invalid profile is rejected without rewriting its bytes; a profile from a newer Trainer is refused with its own error, skipped by listing and never replaced by a same-name save. Names map to hashed filenames and cannot select arbitrary filesystem paths.

Save reads the durable preference owner. Apply validates the complete preset and persists desired state before entering the runtime. While connected, one native `configure` call reconciles resident settings through their existing native mounting/teardown, followed by `sgg::App::TimeScale` speed reconciliation when its desired value differs from the observed applied value. While disconnected, the preset remains desired until an explicit connection restores it. Feedback distinguishes that pending state. A lost configure result stops the flow; the action is never retried and game-speed mutation does not continue after that unknown outcome. Reconnection retains the existing runtime recovery journal guard.

Diagnostics performs an explicit status refresh only when already connected. An offline report does not attach a debugger or launch a game. The report identifies the supported image from the module manifest, the actual backend/protocol, observed connection/hero/game-native speed multiplier, and durable desired settings. A supported-image declaration is not a new live image-verification result. Export refreshes the report, flushes Host diagnostics, and writes the report plus current Trainer log text to a user-selected JSON file. Native game logs and saves are excluded; the Host remains the log writer, retention and cleanup owner.

## Native Save inventory and #584

Read-only source inspection used the supported native image declared in `module.json.supportedBuild`. The local scripts under `Game.macOS.app/Contents/Resources/Content/Scripts` establish these owners:

| Domain | Native evidence | Editor implication |
| --- | --- | --- |
| Serialization/loading | `Main.lua:1008–1040` strips room/run history then serializes eligible globals with `luabins.save`; `1071–1083` restores non-ignored globals | Preserve typed Lua tables and unknown serializable globals; do not infer the enclosing `.sav` format from the Lua payload alone |
| Resources and progression | `RunManager.lua:157–205` initializes `GameState.Resources`, `WeaponUnlocks`, Mirror unlock/selection/levels | Semantic edits must own proven linked state; seven runtime resource setters do not implement offline Save editing |
| Relationships | `GiftScripts.lua:1–5`, `190–220` initializes and changes `GameState.Gift` values | Gift levels and awarded traits need source-backed linked operations; direct stored values remain separately editable |
| Statistics/history/equipment | `RunManager.lua:1724–1958` appends run history, updates caches and weapon projections | Stored statistics remain directly editable; selected equipment and linked derived caches need explicit owner analysis |
| Save membership | Module `saveManagement` + `HadesSaveProvider` | Core manages profile `.sav`, `.sjson`, `.ctrls` and `activeProfile` files; current `SGB1` parsing only identifies the active profile for backup naming |

Native source hashes and official bilingual identity extraction are owned by `Modules/hades/backend/save_catalog.json.sourceEvidence`.

#584 implements those owners through the independent [Save Editor](38284-10929685/save_editor.md). Its native artifact map, representation differences from Hades II, linked Mirror/aspect operations, direct statistics and typed/path editing, recoverable replacement and authored complete journeys are recorded there. Unknown native impact receives an editable warning. Executed checks and final-head review remain the completion gates under the current pause.

## Verification boundary

`Modules/hades/tests/test_hades_management.py` covers profile isolation/validation, disconnected desired state, connected configure/speed reconciliation, durable-write failure, outcome-unknown non-replay and offline diagnostic truth. The existing `test_hades_frontend.py` native harness covers management decoding without erasing runtime authority, profile dispatch and bilingual discovery. Executed automation evidence belongs to each exact-source PR; native and rendered acceptance belong to the owner (see `AGENTS.md`). Native Save-load and later game-authored persistence require their own evidence.
