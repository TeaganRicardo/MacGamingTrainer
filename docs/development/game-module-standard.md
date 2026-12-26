# Game Module Engineering Standard & Platform Tribal Knowledge

This standard defines the mandatory architecture, naming, file layout, manifest, localization, cheat-catalog, runtime-safety, hotkey, persistence, Save-transaction, and verification contracts for every game module in `MacGamingTrainer`. Read it alongside the [Hard UI Specification](hard-ui-specification.md), the [Supported Game Build Update Runbook](supported-game-build-update.md), and [AGENTS.md](../../AGENTS.md) before designing or implementing a new module.

Rules are tagged by how they are enforced:

- **`[CI-enforced]`** — fails automatically in CI build, static, or contract scripts.
- **`[Regression-tested]`** — guarded by portable or macOS behavior/contract tests.
- **`[Hard review rule]`** — mandatory review gate across all new modules and platform PRs.

> **Start from the declared pack example:** For a new independent game pack, use [`ContractFixtures/reference_pack/`](../../ContractFixtures/reference_pack) and the [declared workbench contract](game-pack-workbench.md), not a copy of a shipped game's frontend. Keep [`ContractFixtures/reference_module/`](../../ContractFixtures/reference_module) as the bundled-frontend parity and contract fixture during the [#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077) migration; its retirement under [#2192](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2192) requires equivalent behavior tests. The four-game production migration and independent release work are not yet complete. See [§12](#12-reference-scope-for-new-modules) and [§13](#13-new-module-end-to-end-checklist) for the authoring path.

---

## 1. Product & Safety Philosophy (Owner Decisions)

1. **Warn Instead of Refusing; Separate Current-Run Force Actions (`#832`, `#834`, `#1033`, `#1034`, `#1050`, `#1051`)** `[Hard review rule]`
   - Prefer surfacing contextual warnings and letting the player proceed over hard-blocking controls based on speculative game-rule pre-conditions.
   - Where a game offers both standard progression mechanics and an immediate current-run override (for example, forcing an immediate drop/spawn despite normal progression rules), expose the current-run **Force** action cleanly as a separate explicit flow rather than overloading or silently blocking normal acquisition.
   - Hard-refuse ONLY when execution violates real platform/binary safety invariants (e.g., mismatched game build identity, active unknown-outcome lock, missing mandatory target handle).

2. **Editable-by-Default, Direct & Recoverable Saves (`#1028`, `#1030`, `#1041`, `#1042`, `#1043`, `#1047`)** `[Hard review rule]`
   - Every save field that the module codec can cleanly round-trip stays editable; ambiguous or game-internal semantics receive a non-blocking warning rather than an artificial lock (`AGENTS.md`).
   - Hot Save Editor Apply commits directly through Core Save transactions without requiring a second confirmation prompt, confirming the durable disk write. Apply writes the chosen draft even if the slot has changed or the game is running; a hot Apply confirms only the write to disk.
   - Save-capable modules (`saveManagement`) default to recoverable live-editing policies: `hotBackup: true`, `restorePolicy: "hotPreferred"`, `stagedRestore: true`.

3. **Narrow Failure Scoping (`#1036`, `#1038`, `#1039`, `#1040`, `#1045`, `#1046`, `#1049`, `#1052`)** `[Hard review rule]`
   - Scope every error strictly to the affected image, save target, or command. Never wedge unrelated workbench capabilities or discard valid state because an optional subsystem failed or returned partial telemetry.

---

## 2. Architecture, Module Boundaries & Core Purity

The frontend-specific rules below govern existing bundled modules during the transition. A new independent pack follows the shared [declared workbench contract](game-pack-workbench.md) and [§13](#13-new-module-end-to-end-checklist), not a new SwiftUI game module. All shared ownership and safety guarantees still apply.

1. **Strict Module Import Graph (`Tools/BuildSupport/Manifest.swift`)** `[CI-enforced]`
   - Game nouns, offsets, memory/Lua hooks, save codecs, and UI copy stay in the module (`Modules/<id>/frontend/`, `worker/`, `native/` and module-owned resources).
   - Core (`Sources/Core/**`, `Sources/Backend/**`) extracts shared mechanisms once two modules require them, and **Core never imports or names game-specific mechanics**.
   - Core MUST NOT import any game Swift module, and game modules MUST NOT import each other (`Tools/BuildSupport/Manifest.swift` validates the Swift dependency graph at build time).
   - [`Sources/App.swift`](../../Sources/App.swift) uses generated bindings for bundled games and the shared pack library for installed packs. Adding a compatible pack requires zero edits to Core or `Sources/App.swift`.

2. **Typed Command Contract & Generated Swift Bindings (`commands.json`, `Tools/generate_module_commands.sh`)** `[CI-enforced]`
   - Every shipping game module includes `commandContract` in `module.json` and keeps ordered command names, timeouts, admission flags, and optional generated controls in sibling `commands.json`. This is declarative input for the generators and host tools. Bundled Host frontends use checked-in generated Swift bindings; each Worker uses its typed generated command bindings. For an independently installed pack, the builder projects `commands.json` into the verified runtime pack manifest, and Core derives admission from that contract rather than a compiled game-specific Host binding. Neither path uses Python command metadata.
   - The Swift worker validates runtime payloads. Retained Python compatibility tests are migration evidence, not another implementation to add to a new module.
   - For the existing bundled module graph, regenerate typed Swift bindings via `bash Tools/generate_module_commands.sh --all` and run `--check` locally; in CI, each shipped module's `Modules/<id>/tests/test_<id>_module_contracts.py` (`check_command_contract_codegen`) verifies its own generated command bindings on single-module PRs (DAVE THE DIVER retains [its established contract entry](../../Modules/dave_the_diver/tests/test_dave_the_diver_contract.py)), and [`tests/test_core_module_packaging_contract.py`](../../tests/test_core_module_packaging_contract.py) validates the reference module contracts.
   - For a bundled frontend retained during migration, integrate the Swift module into Host Core through [`TrainerGameModule`](../../Sources/Core/Host/TrainerGameModule.swift) and [`TrainerGameContext`](../../Sources/Core/Host/TrainerGameContext.swift).

3. **`@Observable` Model Read by Section Views (`#1112`)** `[Regression-tested]` `[Hard review rule]`
   - Declare the module model `@Observable`. Don't use `@Published` or `objectWillChange` in it. Both Hades workbenches use section-scoped observation (`#1104`, `#1305`).
   - Core tracks only the `TrainerHostModel` requirements of an `@Observable` model. State that only the page shows never reaches the Host.
   - `TrainerModuleServices.backendStatus` is not tracked by Observation. Keep observable status in the model and update it from the session or the services status transitions. Track backend access independently of busy state when offline controls stay available during requests.
   - In `workbenchSearch` and `makeManagementCatalog`, read the model inside the closures you return, not while building the catalog. A read while building makes the Host redraw for that state.
   - Mark stored properties that no view shows `@ObservationIgnored`, such as observer tokens, counters and `lazy` services.

---

## 3. Naming, File Layout & Identifier Conventions

1. **Cross-Layer Module Naming (`module.json`, Swift, Localization)** `[Hard review rule]`
   - What is checked automatically:
     - Manifest validation rejects an `id` outside `^[a-z][a-z0-9_]{0,63}$`.
     - [`Tools/module_inventory.py`](../../Tools/module_inventory.py) discovers each buildable `module.json` directly under `Modules/<id>/`, with a folder name matching the manifest `id`.
     - [`Tools/module_support.py`](../../Tools/module_support.py) validates `frontend.sourceDirectory` inside `Modules/<id>/` and requires an explicit `frontend.swiftModule`. Resource and entitlements source paths are module-relative. The Swift module name must be a valid, nonreserved Swift identifier distinct from `frontend.moduleType`.
     - [Native BuildSupport](../../Tools/BuildSupport/Staging.swift) stages each module manifest, declared data and resources. Compiled workers ship as App helpers, not as source files.
     - Each shipping module’s contract entry ([Hades](../../Modules/hades/tests/test_hades_module_contracts.py), [Hades II](../../Modules/hades2/tests/test_hades2_module_contracts.py), [Dead Cells](../../Modules/deadcells/tests/test_deadcells_module_contracts.py), [DAVE THE DIVER](../../Modules/dave_the_diver/tests/test_dave_the_diver_contract.py)) calls [the shared localization checks](../../tests/module_contract_helpers.py). Its English and Chinese tables must use `{ "schemaVersion": 1, "entries": { ... } }`, with the declared namespace, matching keys and matching placeholders. The runtime also reads original headerless v1 tables for compatibility; new shipping tables declare the version explicitly. [The repository localization entry](../../tests/test_localization_completeness.py) covers Core and the Reference fixture.
     - [`tests/test_cross_game_isolation.py`](../../tests/test_cross_game_isolation.py) requires every `TrainerShortcutStorage` to take the manifest `id` (or `<ModuleType>.descriptor.id`) and bans `@AppStorage` in module frontends.
     - At runtime, `TrainerLocalizationStore.registerModulePresentation` refuses a `presentationKeyPrefix` that does not end in `.` or that overlaps `host.` or another module's prefix.

     The rest of this section is a review rule.
   - [`TrainerShortcutStorage`](../../Sources/Core/Input/TrainerShortcutStore.swift) starts persisted shortcut keys with the manifest `id`. Localization keys, accessibility identifiers and operation names use `presentationKeyPrefix`. The shipped [Dead Cells manifest](../../Modules/deadcells/module.json) uses `deadcells` and `deadcells.`; do not rename existing stored keys. For a hypothetical multi-word module, `astral_ascent` and `astralAscent.` illustrate the distinction.

| Artifact | Convention | Valid Examples | Avoid |
| --- | --- | --- | --- |
| `module.json` `id` | Lowercase `snake_case` (single word where natural) | `hades`, `hades2`, `deadcells`, `astral_ascent` | Hyphens (`dead-cells`), spaces, uppercase |
| Swift module & folder | `Modules/<id>/frontend/` | `Modules/hades/frontend/`, `Modules/hades2/frontend/`, `Modules/deadcells/frontend/` | `Sources/deadcells/`, monolithic single file |
| `presentationKeyPrefix` | `<lowerCamelCase>.` (dot-terminated, disjoint from `host.` & siblings) | `hades2.`, `deadcells.`, `astralAscent.` | `astral_ascent.`, shared prefixes |
| Localization tables | `Presentation/Localization/<id>.{en,zh-CN}.json` | `deadcells.en.json`, `deadcells.zh-CN.json` | Scattered ad-hoc JSON paths |

2. **Canonical Directory & File Decomposition** `[Hard review rule]`
   - Never collapse an entire production module into one monolithic `<Game>Module.swift`. Decompose responsibilities across the Swift frontend, worker, and module runtime:
     - **Swift frontend (`Modules/<id>/frontend/`)**:
       - `Generated/` (`<Prefix>Command.generated.swift`, generated descriptors/feature specs)
       - `<Prefix>Module.swift` (`TrainerGameModule` conformance & catalog/search/management wiring), `<Prefix>Model.swift`, `<Prefix>View.swift`, `<Prefix>Cheats.swift`, `<Prefix>Types.swift`, `<Prefix>CurrentIssues.swift`
       - `Presentation/<Prefix>Presentation.swift` + `Presentation/Localization/<id>.{en,zh-CN}.json` + `Presentation/SidebarIcon.icns` (wired via `TrainerGamePresentation(moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns")` and declared in `appResources`)
       - `Services/` (`ShortcutStore`, `WorkbenchNavigation`, `ManagementActions`, log watcher/refresh gate)
       - Use the full module prefix for canonical root, presentation and ownership files (`DaveTheDiver*`, `Hades2*`, `ReferenceFixture*`). Within a uniquely named Swift module, existing shorter internal domain types/helpers such as `DaveItem`, `DaveControls.swift` and `worker/Live/Dave*.swift` are not pack identifiers. Keep these paths and evidence links stable; do not introduce another root naming convention.
       - `Views/` (one view per workbench section, its sub-panels, and `<Prefix>ManagementViews.swift`). `<Prefix>View.swift` only stacks the sections and presents sheets; see [hard UI specification §9.3](hard-ui-specification.md#9-motion--page-visibility-isolation)
     - **Swift worker (`Modules/<id>/worker/`)**: Keep the adapter entrypoint focused on composition. Put Save codecs, session state, and game-specific command policy in focused files. Keep runtime assets module-owned, with packaged destinations declared in the manifest. Keep game-owned tests, fixtures and helpers in `Modules/<id>/tests/`; shared and cross-game contracts stay under root `tests/`.
     - **Native code (`Modules/<id>/native/`)**: C sources declared in `nativeLibraries` and the generated `SupportedBuildIdentity.h`. The build places each library at `Contents/Resources/Modules/<id>/native/<filename>` in the App.
     - **Tests (`Modules/<id>/tests/`)**: game-owned behavior tests (`test_<id>_*.py`), fixtures, helpers, and watchdog budgets (`# mgt-test: macos` when macOS-only). Root `tests/` keeps only shared and cross-game contracts.
     - **Tools (`Modules/<id>/tools/`)**: optional game-specific offline catalog, Save-ID, or terminology generators.
     - **Evidence (`Modules/<id>/evidence/`)**: everything recorded about this one game: source research, coverage and audit data, incident write-ups and supported-build snapshots. A record tied to one game build goes in that build's snapshot directory (`supportedBuild.referenceDirectory` while it is the supported build), and tests read it from there. Evidence ships only through a declared `appResources` entry. `docs/` keeps only shared platform material and records that span games or Core.

3. **Identifier Formats Across Swift, Wire & Persistence** `[Hard review rule]`

| Identifier | Required Format | Valid Example | Invalid Drift |
| --- | --- | --- | --- |
| `TrainerWorkbenchSectionItem.id` | `<id>-workbench-<section>` (kebab-case) | `hades2-workbench-values` | Localization dot-key (`deadcells.section.vitals`) |
| `TrainerToolWindows` ID | `<id>-<tool>` (kebab-case) | `hades2-save-editor` | Unprefixed `"save-editor"` |
| `accessibilityIdentifier` | `<prefix><area>.<control>` (`camelCase`) | `hades2.numericDisclosure`, `hades2.worldActions.apply` | Unprefixed IDs |
| `cheat.id` & `shortcutID` | `camelCase` | `damageMultiplier`, `decreaseGameSpeed`, `increaseGameSpeed` | `snake_case` or space-separated IDs |
| Wire JSONL commands | `snake_case` (Core Save `core.save.*`) | `set_desired`, `set_stat`, `save_editor_open` | `camelCase` command names |
| `UserDefaults` keys | `<id>.<key>` (`<key>` segment `camelCase` or dot-grouped `camelCase`) | `hades.shortcut.decreaseGameSpeed`, `hades2.shortcut.action.decreaseGameSpeed`, `deadcells.shortcut.increaseGameSpeed` | Unprefixed keys, a different presentation prefix (e.g. `astralAscent.` for `astral_ascent`), or `snake_case` `<key>` segments |

4. **Localization Key Namespaces & Shared Copy** `[Hard review rule]`
   - Group keys strictly under standard namespaces inside `<prefix>`: `.section.*`, `.vital.*`, `.metric.*`, `.stat.*`, `.feature.*`, `.shortcut.*`, `.status.*`, `.manage.*`, `.profile.*`, `.diagnostics.*`, `.saveEditor.*`, `.workbench.*`, `.error.*`, `.warning.*`.
   - Reuse `host.*` keys wherever Core already provides the wording rather than duplicating them under `<prefix>`.
   - Follow player-facing copy, punctuation, and jargon bans defined in [`hard-ui-specification.md` §3](hard-ui-specification.md#3-workbench-information-architecture-copy--player-facing-naming).

5. **Single-Folder Checkout, Staging & Layout Validation** `[CI-enforced]`
   - Follow §13. Declare `buildRequirements.swiftWorker: true` and the module’s `commands.json`. A shipping manifest has no Python adapter, backend source directory or Python Save provider. The Swift worker owns its Save provider.
   - Map every packaged file with `appResources.source` and `appResources.destination`. Sources are relative to the module, except that `@supportedBuild/` resolves within `supportedBuild.referenceDirectory`. Entitlements and native-library sources are module-relative as well. Each `buildRequirements.luaScripts` entry must match a declared **destination**, not a checkout path. For example, Hades maps `runtime/hades.lua` to `backend/runtime.lua`; Hades II maps the same module-relative source name to `backend/runtime/hades.lua`. Neither destination implies a Python package.
   - Treat packaged destinations and native library filenames as manifest-owned compatibility identities, not names to derive from Swift types. For newly versioned independent packs, settle the neutral runtime layout with the [#2077 pack format](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077) before changing existing destinations. Existing shipped Hades and Hades II resources keep their respective `backend/runtime.lua` / `backend/runtime/hades.lua` and `backend/symbols.json` paths until that migration. The native mailbox currently ships as `libMGTHadesCommandMailbox.dylib` (Hades), `libMGTDeadCellsCommandMailbox.dylib` (Dead Cells), or `libMGTCommandMailbox.dylib` (Hades II and DAVE THE DIVER) in each module's own `native/` directory. Preserve these names and byte-identical unchanged library payloads across pack replacement; do not force a game restart merely to regularize filenames. The manifest, not this documentation, is the machine-readable owner of the exact paths.
   - The Reference packages both its sidebar icon and declared `commands.json` resource. A declarative command resource needed for Host admission is product data, not a Python adapter or a second runtime command implementation.
   - The App stages each manifest at `Contents/Resources/Modules/<id>/module.json` and the resources at their declared destinations. The packager reads each declared source from the checkout. The worker receives its staged manifest and resolves the packaged destination. No Python layout marker is needed.
   - Use `bash Tools/BuildSupport/run.sh product-selection <id>` to inspect the selection. Native BuildSupport `stage-runtime` stages its manifest and declared resource destinations. In Git checkouts stage added and removed inputs before a local build.

---

## 4. Manifest (`module.json`), `Info.plist`, Build & Packaging Invariants

1. **Single Owner per Version, Identity & Build Image (`app.json`, `Info.plist`, `module.json`)** `[CI-enforced]`
   - **Product version** (`CFBundleShortVersionString` / `CFBundleVersion`): lives ONLY in [`Info.plist`](../../Info.plist) and changes ONLY in release PRs (`AGENTS.md`).
   - **Pack version**: `packVersion` (`MAJOR.MINOR.PATCH`) in the game's `module.json` is the version its Worker reports; it is independent of the product version.
   - **Product manifest**: product name, bundle ID, minimum macOS, host architectures, and bundled `modules` live in [`app.json`](../../app.json).
   - **Supported game build**: exact verified game build identity lives ONLY under `supportedBuild` in the module's `module.json` (`architecture`, `uuid`, `originalExecutableSHA256`, `referenceDirectory`, optional `nativeUUIDHeader`, `steamBuildID` whenever `steamAppId` is declared, and **exactly one** of `bundleVersion`, `contentBuildInfo`, or `buildVersion` — use `buildVersion` for non-Steam builds, matching [`Tools/supported_build.py`](../../Tools/supported_build.py)).
   - Never hardcode or duplicate versions, build IDs, UUIDs, or SHA-256 hashes in Python/Swift code, workflows, or docs — read them from their owner.
   - Use the module's supported-build identity and the existing Swift Direct boundary; do not duplicate the build identity in module code.

2. **Manifest Blocks & Packaged Resources (`Tools/manifest_contract.py`)** `[CI-enforced]`
   - Validate all manifests with `bash Tools/validate_game_module.sh --all` and `python3 Tools/supported_build.py`.
   - Required blocks: `targetApplication` (`processName` plus at least one of `bundleIdentifier` or `executablePathSuffix`) and `commandContract`.
   - Declare capabilities as applicable: `steamAppId`, `supportedBuild`, `nativeLibraries`, `saveManagement`, `buildRequirements` and `appResources` (including `SidebarIcon.icns`). Xcode or Command Line Tools are build prerequisites only.
   - Use [`TrainerModuleResources.swift`](../../Sources/Core/Host/TrainerModuleResources.swift) for Host-side module resources, with the manifest destination as the lookup key.

3. **Architecture Separation & Atomic `.app` Publication (`#938`)** `[Hard review rule]`
   - Host architecture is governed by `app.json`; target game architecture and any injected C libraries belong in `supportedBuild`.
   - Build outputs publish atomically so a failed link, resource check, or `codesign --verify` never clobbers a previously working `.app` artifact in `dist/` until the new bundle is verified.

4. **Independent Pack Artifact Naming** `[Hard review rule]`
   - Use the manifest's stable lowercase `snake_case` `id` and independent `packVersion` (`MAJOR.MINOR.PATCH`), not the localized game name.

   | Stage | Canonical name | Ownership |
   | --- | --- | --- |
   | Distribution and long-term archive | `MacGamingTrainer-<id>-<packVersion>-<revision>.zip` and matching `.zip.sha256` | Keep the verified ZIP and checksum together; the ZIP contains exactly one pack directory. |
   | Extracted pack | `<id>.pack` | Drop this directory into the App or copy it into the Modules folder. |
   | Installed item | `<id>.mgtpack` (default) | Core retains existing item names, including user renames, and disambiguates name collisions. |
   | Active copy | `Modules/.active/<id>/<packVersion>-<fingerprint>/` | Core-owned verified working copy, not a distribution or backup archive. |

   - Pack identity and replacement are determined by the verified `pack.json` manifest and content, never the folder or ZIP name. A different filename does not create a different game; no manual renaming is required for installation.
   - Use the [independent artifact procedure](release-checklist.md#independent-local-candidates-2077) and [publication rules](release-checklist.md#independent-publication-ready-for-the-final-release-switch). The revision suffix is the short Git checkout revision, not proof of uncommitted content; it may be absent outside Git. Retain the exact ZIP checksum and source/build receipt for local candidates. Official releases use the independent immutable `pack-<id>-v<packVersion>` tag and a strictly increasing pack version.

---

## 5. Localization & Declarative Cheat Catalog Contract (`#828`, `#841`)

1. **Strict Active-Language Localization & Canonical Game Terms (`TrainerLocalization.swift`, `tests/module_contract_helpers.py`)** `[Regression-tested]` `[Hard review rule]`
   - Core-owned controls, standard management actions, common connection state, and the shared workbench/Save Editor vocabulary MUST resolve `host.*` from Core; game-specific wording alone belongs under the module's declared prefix in both English (`en`) and Simplified Chinese (`zh-CN`), with identical keys and format placeholders ([`TrainerLocalization.swift`](../../Sources/Core/Host/TrainerLocalization.swift), [per-module contract checks](../../tests/module_contract_helpers.py)).
   - Render all trainer labels and catalog options strictly in the active App UI language — **never synthesize `"CN · EN"` / `"EN · CN"` bilingual strings or proactively append translations** (preserve foreign terms only where the game's own active-language catalog naturally uses them).
   - Source official game terms (items, characters, stats, slots) from the game's own localization/data catalog rather than ad-hoc machine translations.
   - For non-Steam builds, set `target.gameVersion` equal to `supportedBuild.buildVersion` so terminology and installed-source hash snapshots stay aligned.

2. **Declarative Cheat Catalog (`Sources/Core/Cheats/`)** `[Regression-tested]` `[Hard review rule]`
   - Declare standard toggles, value multipliers, locks, and one-shot triggers with Core's Swift [`TrainerCheatCatalog`](../../Sources/Core/Cheats/TrainerCheatDefinition.swift), `TrainerCheatDefinition`, `TrainerCheatKind` (`.toggle`, `.value`, `.lock`, `.oneShot`), and `TrainerCheatLabel`, rendered through [`TrainerCheatRenderer.swift`](../../Sources/Core/Cheats/TrainerCheatRenderer.swift).
   - Extend the same catalog on every slice. Derive rendered groups, search and feature shortcuts from its entries. A game-specific picker may supply arguments to a catalog action. Observations and game-specific editors can have separate navigation metadata. Keep unimplemented ideas in issues.
   - Check coverage independently. Compare durable actions with the runtime preference fields, accounting for native field names. In the macOS model journey use [the shared catalog contract](../../tests/cheat_catalog_contract.py) as in [the reference journey](../../tests/test_reference_fixture_session_integration.py). Pass independent expected rows to compare with the compiled Swift definitions, registered shortcuts and actual search results. Pass only non-feature bindings (such as Disable All and speed step keys) as auxiliary shortcuts. Exercise missing selections and changes of run as well as the ready state.
   - **Contract Validation & ID Migration**: Keep generated actions in `commands.json`; validate custom catalog actions against the module's command contract. Record retired IDs in `TrainerCheatCatalog.retiredIDs`. When migrating persisted aliases, keep the canonical value if both are present.

3. **Separate Catalogs, Live State, and Action Receipts** `[Hard review rule]`
   - Fetch browseable definitions and display metadata independently from connect, status, and mutating commands. Use shipped build-specific data when sufficient; discover runtime-only definitions from the game when needed. Do not require a live connection for definitions the module already has.
   - Status owns current values, capabilities, and context-dependent choices such as room exit targets. A cached definition is not evidence that its action is currently available.
   - A catalog refresh must not decide whether the game is connected or a previous action succeeded. Keep the current valid view through sparse replies. Scope live-derived caches to the build and runtime generation they describe; do not present an incomplete or stale revision as the current snapshot.
   - When a runtime catalog may exceed the transport's result limit, read a single consistent snapshot in byte-bounded pages. Exercise initial connection, generation replacement, and an interrupted oversized catalog read independently from action receipts.

4. **Official Descriptions in Catalog Selectors (`#1132`)** `[Hard review rule]`
   - Resolve player-facing official descriptions from each game’s supported-build localization by stable content/text ID. Follow description-field inheritance independently of title inheritance. Keep the game’s paragraphs, units, and verified literal numbers; do not guess a rarity/level value or show raw game markup. Document missing source text and unresolved contextual substitutions per language (see [`official-picker-description-audit.md`](official-picker-description-audit.md) for the Hades I / II coverage audit example).
   - Resolve/cache descriptions with the catalog or localization source, never on hover. Keep offline browsing, action availability, and manual selections unchanged. Core receives optional plain text and does not resolve game IDs or parse game formatting.
   - Set the leaf’s `toolTip` (including disabled leaves) or supply the shared grouped/resource picker’s `itemDescription`. The closed control derives its hover description from the selected leaf. Verify real open-menu hover and consider nested, missing, and multiline entries. No inline effect description in item titles.

5. **Structured numeric edits** [CI-enforced for generated controls and checked catalogs] [Hard review rule for other custom editors]
   - A standard editable value declares `numeric` on its existing `commands.json` control row, including counts. Declare `meaning`, `basis`, encoded `unit`, display `step`, display `neutral`, `clear` and `toggleId`. Generated setters also require `storageUnit` (same as `unit`), `precision` (`integer` or `roundTrip` to match the encoded type), `rounding: "reject"` and `lock: "unsupported"`. Keep `default` and `bounds` in the declared encoded unit. JSON integer versus real defaults select the Swift `Int` versus `Double` binding. The paired toggle's `valueId` must name the numeric ID, not a shortcut ID or label.
   - Relative, capped and coefficient editors distinguish percent-of-basis from absolute probability and added percentage points. 150% of an eligible base of 80 is 120; an absolute probability rejects 150%; adding 10 points to 20% is 30%. Counts, seconds and rates keep their own units. An edit storing a factor encodes 150% as 1.5, while an edit storing percent encodes it as 150. Do not detect encoding from a number's magnitude.
   - Keep full editable precision distinct from compact labels, previews and diagnostics. Convert once at the boundary that changes units; don't convert raw views, raw logs or stored values in bulk. Preserve existing defaults, native/unset states, clear, lock and rounding rules. A native probability is not an explicit 0%. The preset is not automatically the neutral value.
   - Custom editors derive a typed numeric descriptor from the existing field, provider or rule definition. For example, a generated percent control provides `percentField`, Workshop derives display from its rule operation and bounds, and structured Save providers supply explicit row metadata. Never mark arbitrary JSON as a numeric edit because a key happens to contain “multiplier” or “chance.” When calling `TrainerNumberField` directly, declare `numeric: .count(basis: ...)` or pass the existing typed descriptor with `numeric: .percent(field)`. The Swift compiler enforces this when compiling the module; the portable generated-contract check does not inspect arbitrary Swift views. Keep a scoped macOS model/UI test so CI compiles and exercises the editor. Neither a generic suffix nor a migration waiver establishes a new field's contract.

---

## 6. Target Identity, Connection Modes, Stale Replies & Unknown Outcomes

1. **Unknown Outcomes Block Mutations Only & Keep Read-Only Status (`#1038`, `#1046`, Hard Rule #2)** `[Regression-tested]` `[Hard review rule]`
   - When a command in [`TrainerBackendSession`](../../Sources/Core/Runtime/TrainerBackendSession.swift) / [`BackendClient`](../../Sources/Core/Runtime/BackendClient.swift) times out or loses its reply, its effect on the game is unknown. **Never replay it automatically.**
   - Lock further mutating requests against that target process until the **game process restarts** (a restarted worker against the same live game PID is NOT a new game process).
   - The one exception is the game's own kept receipt for that exact request (`#1647`). A module opts in with `recoversLostOutcomes`, defines `MGT_MAILBOX_RETAINS_RECEIPT` with a filter for definite receipts, and implements `recoverOutcome` through [`RuntimeRecoveryJournal.recoverOutcome`](../../Sources/Backend/Mailbox/RetainedReceiptRecovery.swift). Journal a receipt key only for a command whose one submission is its whole durable effect and whose receipt alone shows how it ended; every other command stays locked.
   - Preserve **read-only status/snapshot inspection** (`#1038`, `#1046`) while locked so current game telemetry, diagnostics, and read-only Save inspection continue working transparently.
   - Only durable desired settings (toggles, locks, time scale) may re-apply on reconnect, and only after runtime readiness is verified ([`TrainerConnectionPolicy.swift`](../../Sources/Core/Host/TrainerConnectionPolicy.swift)). DAVE THE DIVER's numeric value locks re-apply only within the same loaded save (§6.9).

2. **Observed State Never Pretends Desired State (Hard Rule #6)** `[Hard review rule]`
   - Always render what the target process actually reports back. Dispatching or queueing a request may only enter `.pending` while in flight; never mark a cheat active merely because the user requested it.
   - A module that lets the player queue desired edits keeps each value in [`TrainerDesiredIntents`](../../Sources/Core/Runtime/TrainerDesiredIntents.swift): the control shows the newest queued value, else the acknowledged one, and a request that settles or is refused removes only its own entry. Drop the value once nothing is pending, and when the backend stops or restarts (the requests it held are gone). A desired edit skips the module's request lane so it can queue behind requests in flight; the reference template's toggle shows the pattern.

3. **Sparse-Reply Catalog Preservation (`#720`, `#760`)** `[Hard review rule]`
   - When status refreshes omit optional catalog fields or return sparse partial payloads, preserve previously populated catalog/option metadata rather than erasing UI selection lists on partial polls.

4. **Semantic Rejections Preserve Connection & Action Receipts (`#925`, `#926`)** `[Hard review rule]`
   - A clean business/validation refusal returned over a live transport keeps the session healthy and connected (do NOT treat clean rejections as crashes or unknown outcomes) and emits clear feedback receipts cleanly.

5. **Direct Replacement With Undo (`#1035`, `#1048`)** `[Hard review rule]`
   - Replacing an active staged hook/lease `A` directly with `B` MUST confirm `B` is verified/active before releasing `A`, maintaining deterministic Cancel/Undo recovery if `B` fails.

6. **Reply Observation Provenance** `[Hard review rule]`
   - The backend declares which target observation its reply describes. Preserve the reported PID before compressing state into a sparse patch; tag a detached status as observation-scoped, and only pure offline/profile/static metadata as independent. Core routes the exact receipt. Modules keep game-owned stale-payload reconciliation for independently committed intent, metadata and action receipts.

7. **Command Admission Comes From the Contract** `[Regression-tested]`
   - Declare `requiresTrustedTarget`, `supportsOfflineIntent` and `requiresTargetOwnership` in the module’s `commands.json` (offline intent still needs target ownership) and send it with [`TrainerBackendSession.send(_:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift). A control, its shortcut and its search result read [`TrainerBackendStatus.admissionIssue(for:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift) for the same reason, then add the module's own request lane and game readiness. A module that keeps controls off request churn stores `TrainerBackendStatus.admission` (`TrainerBackendAdmission`) and asks it `issue(for:connected:)`, as Hades II does; never copy ownership, trust or protocol flags into a module type.

8. **Idle Refresh & State Ownership (`#1186`, `#1187`, `#1189`)** `[Hard review rule]`
   - A connected, idle module sends no periodic status requests. User-requested refreshes and relevant game lifecycle changes update visible state without redundant requests or older observations replacing newer ones.
   - Check availability against the state each control actually needs. Save-owned resources remain usable where available without a live combat actor. Active-run and scene controls follow the current owner and discard stale observations on transitions.

9. **Disconnect Turns Cheats Off; Settings Come Back at the Next Connect (owner decision, `#2119`)** `[Hard review rule]`
   - **Disconnect button (the game keeps running):** before closing the session, turn off every active cheat in the game: toggles, locks, multipliers and game speed. Keep the player's desired settings. The same rule applies to every module.
   - A runtime write lock or unknown earlier outcome still takes precedence (guarantee 1): do not send a reset or any other write to that process. Release the local session without claiming its effects were turned off; retain the restart-required state.
   - **Game closed (the process exits):** keep the player's desired settings as they were.
   - **Next connect, in both cases:** reapply the kept settings automatically, including locks and game speed, once runtime readiness is verified (§6.1, guarantee 1). The player does not switch them on again.
   - **Exception, DAVE THE DIVER's numeric value locks (owner decision, Dec 26, 2026):** they come back only while the same save stays loaded in the same game process, as after Disconnect and Connect. Closing the game, returning to the title screen or loading another save ends them, and the player locks values again. After a restart the trainer cannot tell which save is loaded, so a returning lock could overwrite another save's progress. DAVE's switches, money and item gain, and game speed follow the rule above. A locked damage multiplier is a numeric value lock and ends with the others. See [native-direct.md](../../Modules/dave_the_diver/evidence/native-direct.md).
   - An explicit Disconnect still suppresses automatic reconnection for that game lifetime ([`TrainerConnectionPolicy.swift`](../../Sources/Core/Host/TrainerConnectionPolicy.swift)), so the reapply happens when the player connects again or the game restarts.
   - While disconnected the module shows the detached state: live values cleared to `—`, desired settings kept, and no control shown as active without a fresh observation (§6.2).
   - Quitting the App is different: the quit path still resets effects as it does today, and in Hades I, Hades II and DAVE THE DIVER it also clears desired settings.

---

## 7. Process Discovery, Log Watching & Multi-Instance Target Ownership

1. **Process Discovery & Ownership (`TrainerTargetProcessMonitor.swift`, `TrainerTargetOwnership.swift`)**
   - Discover processes solely via `module.json` `targetApplication` rules and verify binary ownership via [`BackendTargetProbe.swift`](../../Sources/Backend/State/BackendTargetProbe.swift).
   - Coordinate multi-module / multi-instance ownership strictly through [`TrainerTargetOwnership.swift`](../../Sources/Core/Host/TrainerTargetOwnership.swift) so modules never attach to a sibling game or wrong launch instance.
   - Open the game only through [`WorkerSteamLaunch`](../../Sources/Backend/WorkerSteamLaunch.swift) in the worker and `TrainerModuleServices.launchGame` in the model. The worker refuses while the game runs and does not check its build; the Host sends one launch until the game appears.
   - Let `BackendTargetError` reach the router, or use its `workerFailure`: two running copies read the same in every module.

2. **Asynchronous Game Log Watching (`BackendLogTail.swift`)** `[Regression-tested]`
   - Tail game logs exclusively through [`BackendLogTail`](../../Sources/Backend/State/BackendLogTail.swift) rather than re-implementing file polling or ad-hoc offset readers in modules.
   - The selected Worker owns the game-specific parser and offers lifecycle event version 1 in its verified hello. Core updates a bounded atomic target-generation record in the existing private IPC session independently of outstanding business requests; only ordered typed lifecycle hints (never raw log text or paths) cross JSONL. These hints withdraw stale readback and schedule existing readiness/refresh gates, never grant write authority. Unsupported/absent watchers retain normal manual connection.

---

## 8. Wire Protocol, Command Contracts, Sidecars & Recovery Journal

1. **JSONL Framing, Protocol & Operation Profiles (`Sources/Core/Runtime/`)** `[Regression-tested]`
   - The Swift Host and Swift workers share [`BackendWire.swift`](../../Sources/Core/Runtime/BackendWire.swift) and exchange JSONL messages. Keep request identity, bounded timeouts and outcome classification intact.

2. **Sidecars & Resident Lua Identity (`Sources/Backend/State/`)** `[Regression-tested]` `[Hard review rule]`
   - Resident Lua identity is automatically derived from the SHA-256 of the shipped Lua source loaded at runtime (`module.json` `buildRequirements.luaScripts`) — no manual hash constants or manual bump integers.
   - Persist runtime injection leases and recover/inspect injected state via [`RuntimeRecovery.swift`](../../Sources/Backend/State/RuntimeRecovery.swift).

3. **Main-Thread Command Mailbox Split (`Native/CommandMailbox/`)** `[Regression-tested]` `[Hard review rule]`
   - The [Reference C fixture](../../ContractFixtures/reference_module/native/CommandMailbox.c) demonstrates the protocol with an owned synthetic target, not a real game. The [macOS mailbox fixture](../../tests/test_mailbox_rendezvous_macos.py) checks the boundary.
   - **Core owns** the mailbox protocol and bounded receipt handling. A module owns its command semantics and must not treat a missing receipt as a known refusal.
   - **Each module owns** its runtime-specific state and command payloads.
   - **Mailbox version ownership (`#2112`, F11):** `Native/CommandMailbox` is shared build-time source, not an independently installed or negotiated SDK. Each pack builds and ships its Worker and in-game libraries together; the Host does not speak the mailbox protocol. Do not add a separate mailbox SDK version or compatibility range to the pack manifest. The Host–Worker protocol/capability contract and the pack version remain distinct from the Worker–resident-library wire contract.
   - The canonical wire versions are `MGT_MAILBOX_ABI` in [`MailboxProtocol.h`](../../Native/CommandMailbox/MailboxProtocol.h), and `MGT_RDV_VERSION` / `MGT_RDV_RETAINED_VERSION` in [`MailboxRendezvousProtocol.h`](../../Native/CommandMailbox/MailboxRendezvousProtocol.h). Keep them stable for compatible changes; bump the affected version(s) for incompatible layout or wire-meaning changes, and rebuild both endpoints together. The [owned slot fixture](../../tests/test_owned_mailbox_receipts.py) and [macOS rendezvous fixture](../../tests/test_mailbox_rendezvous_macos.py) cover refusal of older and newer wire versions. Do not reinterpret a mismatched slot or retained receipt, downgrade a connection, or infer that a lost mutating receipt proves the command never ran. Preserve the unknown-outcome fence and never retry an unresolved write (§6.1).
   - A shared header fix reaches a game only when that pack is rebuilt and updated. Rebuild and republish every affected pack if the fix is common to its native code; no change to the Host or to unrelated packs is needed merely to change shared mailbox source. Pack file hashes must cover packaged bytes; the Worker also checks the target architecture's resident library UUID and game/process identity. The [native builder](../../Tools/BuildSupport/NativeLibraries.swift) uses source-derived install names (`#2160`) to avoid temporary build paths changing library identity. Require byte-identical unchanged native libraries with identical build inputs, and never relax identity checks merely to allow reconnection after an update.
   - For [#2077 stage 3](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077), stage a new pack version without displacing an active or pinned version. If native resident code changes and cannot be replaced in place, the earlier supported version stays pinned until that game exits, even while the trainer is disconnected. A matching wire version alone does not authorize a changed library. A verified compatible Worker-only update with unchanged resident-library bytes need not restart the game. These rules do not implement hot activation: moving the Hades II TimeWarp helper and its license into its own pack while preserving the UUID binding is tracked in [#2111 F7](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2111). Per-pack resident-version pinning/replacement remains stage 3 acceptance. [#2162](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2162) covers matching-library reuse across paths on arm64 with owned stand-in evidence; equivalent reuse from another pack path for the Rosetta games (Hades and Dead Cells) still requires stage 3 evidence.

4. **Two-Primitive Core Direct Injection Cap (`Sources/Backend/Direct/`, `#1718`, `#1720`)** `[Hard review rule]`
   - Core Direct under [`Sources/Backend/Direct/`](../../Sources/Backend/Direct) is capped at two platform-specific primitives with one game-agnostic contract.
     - `RosettaDirectBootstrap` for Rosetta games.
     - `Arm64MachBootstrap` for native arm64 games.
   - **No third Core Direct injector** may be added without explicit architectural review. `Sources/Backend/Direct/` must stay strictly free of game names, auxiliary helper paths, or VM/Lua concepts.
   - **Thin-C + in-engine runtime:** module-specific mechanics stay in the mailbox and the in-engine runtime, not in Core. Hades I and II use Lua; Dead Cells uses HashLink.

---

## 9. Global Hotkeys & Shortcut Persistence

1. **Immutable Global Panic Chord (`#607`, `#749`, `#752`)** `[Regression-tested]` `[Hard review rule]`
   - [`TrainerHotkeyLayout.disableAllChord`](../../Sources/Core/Input/HotkeyChord.swift) (`keyCode: 51`, `controlModifier | optionModifier`, displayed as `⌃⌥⌫`) is reserved system-wide inside [`GlobalHotkeys.swift`](../../Sources/Core/Input/GlobalHotkeys.swift).
   - Keep it non-editable in [`TrainerShortcutSettingsView`](../../Sources/Core/UI/Components/TrainerShortcutSettingsView.swift), never bind `"Disable All"` with `.keyboardShortcut(...)`, and never display its chord badge inside row action buttons.

2. **Visible-Order Digit Allocation, Physical QWERTY Mapping & Dedicated Chords (`HotkeyChord.swift`)** `[Regression-tested]` `[Hard review rule]`
   - Hotkeys use physical ANSI QWERTY keycodes (`HotkeyChord.defaultKeys`) across 4 canonical modifier layers in [`HotkeyChord.swift`](../../Sources/Core/Input/HotkeyChord.swift#L47-L120) so shortcuts stay layout-stable even when a CJK IME is active.
   - `TrainerHotkeyLayout.defaultLayout(orderedActions:dedicated:)` assigns non-dedicated actions in visible top-to-bottom order starting with the easiest-to-remember digit layer (**`⌃⌥1`–`⌃⌥9`, `⌃⌥0`**), followed by physical QWERTY letters (`Q`–`M`) — which is why `common` (`常用功能` / `Common Controls`) places the game's most frequently used toggle cheats immediately after `values`.
   - Whenever a module includes Game Speed (`decreaseGameSpeed` / `increaseGameSpeed`), register them in `dedicated:` with fixed chords **`⌃⌥−`** (`keyCode: 27`, `keyLabel: "−"`) and **`⌃⌥+`** (`keyCode: 24`, `keyLabel: "+"`) alongside `.disableAll` (`⌃⌥⌫`), matching [`Hades2ShortcutStore.swift`](../../Modules/hades2/frontend/Services/Hades2ShortcutStore.swift#L92-L102) and [`HadesTypes.swift`](../../Modules/hades/frontend/HadesTypes.swift#L498-L508).

3. **Versioned Persistence & `canWrite` Guard (`TrainerShortcutStore.swift`, `#841`)** `[Regression-tested]`
   - Configure module hotkeys through [`TrainerShortcutStorage`](../../Sources/Core/Input/TrainerShortcutStore.swift) with `<id>.` `UserDefaults` keys. The default initializer marks unversioned bindings in place and checks `<id>.shortcut.layoutVersion` on reads and writes. Profile `_layoutVersion` is separate. Modules with historical layouts supply their own migrations and matching `canRead` and `canWrite` guards. Parse markers with `TrainerHotkeyLayout.storedLayoutVersion` and check the supported version before migration.
   - When `canWrite` is false, Core's `set`, `reset` and `applyProfile` change nothing: `set` and `applyProfile` report `storageUnavailable`, and `reset` returns `false`. Return `.rejected(messageKey: "host.hotkeys.layoutUnavailable")` from the assignment, show the same key as the Profile warning, and pass it as the settings view's `editingUnavailableReason`.

---

## 10. Persistence, Schema Evolution & Core Save Transactions

1. **Schema Versioning & Fail-Closed Future Protection (Hard Rule #3, `#998`, `#1019`)** `[Regression-tested]` `[Hard review rule]`
   - Every profile (`TrainerProfileSelection.swift`), preference file, shortcut map, data directory, and save snapshot carries an explicit schema version (`Sources/Backend/State/`).
   - Ship explicit migrations from the previous schema version with automated migration tests.
   - **Fail closed on newer OR unreadable schemas (`#998`, `#1019`)**: If version metadata is newer than supported or cannot be parsed cleanly, refuse writes/loads immediately (`Entry.isNewer` / error feedback) — NEVER overwrite, truncate, or treat unreadable version metadata as version `0`/`1`. Always write new data cleanly before removing old files.
   - **Fail closed on invalid current-schema payloads:** Lenient field recovery and bounds clamping apply strictly to historical migrations (`< current` `schemaVersion`). At the current supported `schemaVersion`, invalid fields, types, shapes, or out-of-range values fail closed without overwriting or quarantining the file.

2. **Unicode-Exact UTF-8 Identity (`#952`)** `[Regression-tested]`
   - Compare and key persisted profile/slot identities by exact UTF-8 byte sequences (`utf8.elementsEqual`) paired with backend canonical `id` rather than NFD/NFC-folding filesystem heuristics.

3. **Core Save Transactions, Metadata Preservation, `NaN` Round-Tripping & Rollback (`#906`, `#924`, `#928`, `#937`, `#951`, `#970`, `#979`, `#999`, `#1003`, `#1030`, `#1042`)** `[Regression-tested]` `[Hard review rule]`
   - Execute Save backups, restores, and writes through shared [Swift Save transactions](../../Sources/Backend/Save) and the [WorkerSave boundary](swift-save-worker.md).
     1. Verified pre-write recovery copy. It is never restored automatically. It is never deleted automatically, except by Core Save retention, which may remove only confirmed, unprotected `automaticPreEdit` copies within its budget ([automatic-backup-retention.md](../reference/core/automatic-backup-retention.md)). Manual, pre-restore, unclassified and protected copies stay until the player deletes them.
        - A staged restore (queued to run after the game exits) always preserves the current save first; the player cannot opt out of that copy, because nobody is there to confirm the result (`#2115`).
     2. Atomic file replacement.
     3. Post-write verification.
     4. Rollback on failure — rolling back **only mutated targets** (`#906`, `#924`) rather than touching innocent files.
   - **Save Editor foundation:** Core owns transaction safety and the shared editor UI; the module owns its codec, data rules, and any game-specific editor fields. Use the [Reference codec](../../ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift) as the offline example.
   - Preserve POSIX permissions, mtimes, xattrs, and **Finder tags** across writes/restores via descriptor-bound `copy_save_metadata` (`#928`, `#937`, `#970`, `#1003`).
   - Preserve raw IEEE-754 `NaN` payloads and unedited deep structures bit-for-bit across codec round-trips while keeping UI slider bounds strictly finite (`#951`, `#979`, `#999`).
   - Default save-capable manifests to `hotBackup: true`, `restorePolicy: "hotPreferred"`, `stagedRestore: true` (`#1030`, `#1042`). See [`docs/reference/core/automatic-backup-retention.md`](../reference/core/automatic-backup-retention.md) and [`docs/reference/core/management-workflows.md`](../reference/core/management-workflows.md).
   - Prefix all module `UserDefaults` keys with `<id>.`.

---

## 11. Test Harness & CI Tribal Knowledge

1. **Automated test isolation** `[CI-enforced]`
   - Run automated tests on fixtures. [`Tools/run_linux_checks.sh`](../../Tools/run_linux_checks.sh) and [`Tools/run_macos_checks.sh`](../../Tools/run_macos_checks.sh) set temporary roots. Local App smoke tests and acceptance follow [AGENTS.md](../../AGENTS.md#what-agents-can-do); they are separate from the fixture lanes.

2. **`git ls-files` Discovery, Per-Game Ownership & Platform Split** `[CI-enforced]`
   - Put module-owned tests, fixtures, helpers, and budgets under `Modules/<id>/tests/`; keep Core/shared contracts cleanly isolated under root `tests/`. Both check runners collect tests via **`git ls-files`** — newly written untracked test files (`Modules/<id>/tests/test_*.py` or shared `tests/test_*.py`) are **skipped silently** until staged/tracked in Git (`git add`)!
   - Build and exercise the [offline Swift Reference worker](../../ContractFixtures/reference_module/README.md). Keep Foundation-only tests in the default Linux lane. Mark tests that require AppKit, signing, or a native macOS runtime with `# mgt-test: macos` on the first line after an optional shebang; use `# mgt-test: both` for both lanes.

3. **Behavior Contracts Over Implementation Pinning (`#1187`, `#1193`)** `[Hard review rule]`
   - Write executable behavior-contract tests (state transitions, command/receipt semantics, save round-trips, capability gates, observation boundaries) rather than source-text regex pins, duplicated constant assertions, or brittle offscreen AppKit/rasterized UI geometry harnesses.
   - Frontend verification splits cleanly into automated headless Swift/Python model & context contract tests (`Modules/<id>/tests/test_<id>_model_flow.py`; DAVE THE DIVER retains [its existing model entry](../../Modules/dave_the_diver/tests/test_dave_the_diver_model.py)) plus live rendered-App acceptance by the owner.

4. **Required Checks & Per-Game CI Workflow** `[CI-enforced]` `[Hard review rule]`
   - For static and contract verification, run `bash Tools/validate_game_module.sh --all`, `python3 Tools/supported_build.py` and `python3 Tools/python_static_checks.py`, for active build/test tooling and remaining migration fixtures. CI verifies generated Swift bindings through the parity test in §2.2.
   - Build & runtime lanes: `bash Tools/run_linux_checks.sh [--scope core|<id>]`, `./build.sh --typecheck --all`, `./build.sh <id>`, `./build.sh`, and `bash Tools/run_macos_checks.sh [--scope core|<id>]`. `Tools/ci_scope.sh` scopes tests on single-module PRs to the changed module. Build inputs owned only by a module in `app.json` select its diagnostic App; build inputs owned by a standalone module outside `app.json` select the full product App build plan. macOS Swift tests cache compiled artifacts per scope.
   - Follow the [review and merge guidance](../../AGENTS.md#verify-and-merge) and verify required checks on the exact head. Record any unverified real-game or real-App steps separately.

5. **Run the numeric checks for the edited scope.**
   - Run `bash Tools/generate_module_commands.sh --check --scope <id|core|all>` without building the App. The portable contract runner also passes `--require-portable-numeric --portable-plan <scheduled Linux entrypoints>` for each selected scope: a changed module selects that module even when absent from `app.json`; Core checks Reference separately. The scoped pass rejects missing classifications, mismatched pairs, invalid bounds or steps, and stale generated Host bindings. `python3 tests/test_numeric_contract_gate.py` demonstrates the numeric scope and rejection paths in synthetic repositories without running hosted CI. The CI router’s module and Core scope selection is tested in `tests/test_ci_scope.py`.
   - Set `commandContract.portableNumericTest` to the filename of an existing portable test in the same module scope (Core's `tests/` for Reference). The Linux runner requires it for generated numeric controls and verifies that every declared test is tracked and selected for Linux. Hand-built catalogs also register their scoped fixture. If it is missing, CI checks parsed references to the shared percent, number-field, time-warp and metric-card types, including in a first unbundled module. Comments and labels do not count. Bespoke UI outside these shared types still needs independent inventory review. A genuinely numeric-free module declares `"portableNumericTest": null`; it needs no portable numeric test. Omitting the classification entirely fails the scoped gate.
   - For authored uses of shared numeric types, maintain `commandContract.sharedNumericEditorInventory` alongside the scoped fixture. Keys are frontend-relative Swift paths; each value counts the named, parsed references to shared numeric fields, metric cards, sliders, percentage settings, or the published `TrainerCheatMultiplierCard`/`TrainerCheatMultiplierRow` in that file. A new renderer must enter the inventory even when it reuses an existing field. The required portable gate checks this even when the module already has a fixture. For every added or removed reference, reconcile the field IDs, units and encoded readback in the independent fixture before changing the inventory. The source inventory does not replace field-level assertions or detect arbitrary Swift text inputs; novel editor types still need independent review.
   - Register required native numeric coverage in a tracked macOS or dual-platform test by appending the journey and completion marker to its header (`# mgt-test: macos journey marker` or `# mgt-test: both journey marker`). The portable gate checks selection in every tested scope. For each registered test, the macOS runner requires a successful test exit, a successful watchdog line for the named journey with its exact completion marker verified in that same fixture child's captured output. Registration, an empty test or a completion line alone is not evidence.
   - Stage the scoped behavior tests so the normal runners discover them. In the PR, report which portable and macOS model checks ran, the exact encoded values, native versus 0%, and any macOS or effective-property checks not run. For a custom editor, compare the independently enumerated editable settings/rows with the Host definitions, tested inputs and encoded or stored values. Include actual Worker/Save readback, not just display labels. Cover percent and factor edits at 150%, rejection of a 150% whole-factor edit, native versus 0%, and a normal count. Include paired toggles, untouched values and no-write paths as applicable. A passing static check does not verify effective game behavior.
   - The three `test_<id>_workbench_percent.py` fixtures compare the compiled Host catalog to declared percentages and independently classified counts, time, rates and native probabilities. Hades I and Dead Cells also enumerate the real Worker preference keys; Hades II compares the generated feature bindings to the Worker defaults and tests the stat-lock encoding. Missing fields on either side fail by ID. Dead Cells separately compares all 36 Workshop metadata rows and the full Save settings inventory, including both Assist domains. For new hand-built editors outside those catalogs, add an equivalent scoped fixture; an existing fixture's pass is not evidence for an unlisted editor.

---

## 12. Reference Scope for New Modules

For a declared pack, Core (`Sources/Core/`) owns the native presentation and interaction, including admission, drafts, search, shortcuts, and management windows. The pack declares controls, localization, commands, and capabilities; its Worker owns game rules, observed state, availability, and save adapters. Shared Worker mechanisms ([`Sources/Backend/`](../../Sources/Backend)) are compiled into each pack's own Worker, not loaded as a separately versioned shared runtime. Reuse [`WorkerAdapter`](../../Sources/Backend/WorkerAdapter.swift), [`ProfileCommands`](../../Sources/Backend/State/ProfileCommands.swift), and the [shared Save service](swift-save-worker.md) as applicable. Prefer the existing contract; if a shared capability is missing, coordinate and test the smallest game-agnostic addition first. Do not add game-specific Core branches, module-owned Host SwiftUI, conditions or an expression language to pack declarations.

For existing bundled frontend code retained as a parity witness, the following table identifies the shared implementation owners. A declared pack uses the equivalent Core behavior through its workbench, Worker reports, and command contract; do not reimplement the Host side in the pack:

| Need | Use | Rule |
| --- | --- | --- |
| Send a command with the right timeout, trust and ownership | Declare the timeout and admission flags in the module’s `commands.json`; send with `TrainerBackendSession.send(_:connected:)` | [§2.2](#2-architecture-module-boundaries--core-purity), [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Say whether a control, its shortcut and its search result can run now, and why not | `TrainerBackendStatus.admissionIssue(for:connected:)`; store `TrainerBackendAdmission` to keep controls off request churn | [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Handle a lost reply or timeout | `TrainerBackendSession` refuses further changes to that game process until it restarts and keeps read-only status; never retry | [§6.1](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Reconnect after the game or backend restarts | Core decides when to reconnect; the module re-applies only durable settings (toggles, locks, speed) once its runtime reports ready. DAVE THE DIVER's numeric value locks end with the game process | [§6.1](#6-target-identity-connection-modes-stale-replies--unknown-outcomes), [§6.9](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Show desired versus observed state for a durable feature | `TrainerFeaturePresentation` | [§6.2](#6-target-identity-connection-modes-stale-replies--unknown-outcomes), [UI §6](hard-ui-specification.md#6-action-buttons-semantic-icons-7-phase-features--shared-controls) |
| Queue desired edits while requests are in flight | `TrainerDesiredIntents` | [§6.2](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Decide whether a reply is current or stale | The backend reply declares the observation it describes; Core routes the exact receipt | [§6.6](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Find the game and keep a second App instance out | Declare `targetApplication` in `module.json`; Core watches the process and holds target ownership | [§7.1](#7-process-discovery-log-watching--multi-instance-target-ownership) |
| Follow the game's log | `BackendLogTail` | [§7.2](#7-process-discovery-log-watching--multi-instance-target-ownership) |
| Declare cheats and their labels | `commands.json`, `Sources/Core/Cheats/` | [§5.2](#5-localization--declarative-cheat-catalog-contract-828-841) |
| Global shortcuts and their storage | `GlobalHotkeys`, `TrainerShortcutStore` | [§9](#9-global-hotkeys--shortcut-persistence) |
| Text drafts that survive background updates and retire on resets | `TrainerTextField` / `TrainerNumberField` with `TrainerObservedDrafts` and `trainerDraftGeneration`; `TrainerSheetLifetime` for sheet callbacks | [UI §8](hard-ui-specification.md#8-text-input-ime-focus-click-away-appkit-bridges--sheets) |
| Workbench search | `TrainerWorkbenchSearchCatalog`, reading the same reason as the control | [UI §10.2](hard-ui-specification.md#10-feedback-current-issues-workbench-search-management--tool-windows) |
| Profiles, backups and a Save Editor | `Sources/Backend/State/`, `Sources/Backend/Save/`, `WorkerSave`, `TrainerSaveEditorModel.makeWindow` | [§10](#10-persistence-schema-evolution--core-save-transactions) |
| Diagnostics report and export | `TrainerDiagnosticsService` | [UI §10](hard-ui-specification.md#10-feedback-current-issues-workbench-search-management--tool-windows) |
| Run commands on the game's main thread | `Native/CommandMailbox/`, starting from the template's `native/CommandMailbox.c` | [§8.3](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |
| Direct first-connection injection into a running game | Core Direct under `Sources/Backend/Direct/`: `RosettaDirectBootstrap` (`x86_64`/Rosetta) or `Arm64MachBootstrap` (`arm64`), wrapped by a thin `<Game>Direct.swift` | [§8.4](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |

When another game needs a mechanism, share it at its owner: Host behavior in Core, Worker behavior in `Sources/Backend/`. Game meaning (commands, names, rules, and save fields) stays in the module.

[Reference Grade #1232](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1232) records the Hades I / II cleanup and verification evidence. Follow the [UI specification](hard-ui-specification.md) and its verification matrix for changes to player-facing controls.

---

## 13. New Module End-to-End Checklist

1. **Design the first player journey.** Record the supported game build and one complete route a player can verify before adding more features. Choose controls from the [declared workbench contract](game-pack-workbench.md#declare-a-workbench) and [Host shell and Core component map](hard-ui-specification.md#0-host-shell-blueprint-ownership-boundaries--core-component-map). Use shipped games as behavioral examples, not templates to clone.
2. **Scaffold the standalone module.** The pack-only production layout under `Modules/<id>/` is the target after #2077's Stage 6 build and gate transition. Today the [Reference pack](../../ContractFixtures/reference_pack) demonstrates the independent builder from a fixture or prototype directory; it is not a replacement for the current production module gates. For the independent layout, declare stable game/control/action IDs, a unique localization prefix, `packVersion`, commands, resources and capabilities. The fixture has no supported game image, so it intentionally omits `steamAppId`, `supportedBuild` and `nativeLibraries`; a real game declares its verified image and applicable packaged libraries (§4). Declare non-replaceable in-game resources that the builder does not already list in [`hostCapabilities.residentResources`](game-pack-workbench.md#install-update-and-remove), opt in to `recoversLostOutcomes` only after exact kept-receipt recovery is tested (§6.1), and declare `quitResetSettingsPaths` where required (§6.9). Replace the fixture identity, supply a module sidebar icon before shipping, and stage the new files. Until the production gates change, every entry under `Modules/` still has to satisfy its current frontend manifest, layout and generated binding checks (§2–3; [module loader](../../Tools/BuildSupport/Manifest.swift), [numeric gate](../../Tools/BindingGenerator/NumericGate.swift)). Keep the existing frontend and [legacy Reference fixture](../../ContractFixtures/reference_module) for required bundled parity; do not add a dummy frontend or bypass a required gate to claim pack-only readiness.
3. **Run the first journey before expanding.** Build the [Core-only App](../../README.md#build) (`./build.sh --core-only`) and independently build the declared pack using the [pack build command](game-pack-workbench.md#try-a-pack) with its own module directory and output. Before the Stage 6 gate transition, exercise pack-only prototypes through the separate directory builder rather than assuming a new no-frontend entry in `Modules/` passes the production gates. Run `verify-pack <pack-dir>` with the same build tool to check the directory, then install it into the unchanged Core App and exercise an actual Worker command and observed readback. This excludes a same-ID bundled module from satisfying the test. Use the existing module-scoped checks (§11), including English/Simplified Chinese and no-write behavior. Declare numeric edits and exercise their exact boundaries in scoped portable and required native contract tests (§5.5, §11.5), including on the first standalone PR outside the bundled product. Reuse the shared [Save Editor contract](swift-save-worker.md#save-editor-contract) for editable saves. During the transition, the existing bundled model-flow tests and `./build.sh <id>` diagnostic App still verify retained frontend behavior; neither substitutes for the independent pack journey.
4. **Integrate and verify the product.** Use the existing [pack manifest](../../tests/test_pack_manifest_contract.py) and [pack runtime/lifecycle](../../tests/test_pack_root_resolution_macos.py) contract journeys as the shared acceptance boundary. Verify compatible replacement, version holds for active sessions/drafts/resident code, rejection/rollback, and that a different pack and Core remain unaffected; keep the [UI verification matrix](hard-ui-specification.md#12-ui-verification-matrix) and real-App/game evidence separate from fixture results. Do not add an independently installed pack to [`app.json`](../../app.json) merely to make it appear in Core. Bundled parity and the existing unified/diagnostic builds and release checks remain in force until the production migration and independent release path are accepted. Follow [AGENTS.md](../../AGENTS.md#before-a-release) for release validation; directory verification does not establish publisher trust or clean-Mac download/install support.
