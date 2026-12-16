# Game Module Engineering Standard & Platform Tribal Knowledge

This standard defines the mandatory architecture, naming, file layout, manifest, localization, cheat-catalog, runtime-safety, hotkey, persistence, Save-transaction, and verification contracts for every game module in `MacGamingTrainer`. Read it alongside the [Hard UI Specification](hard-ui-specification.md), the [Supported Game Build Update Runbook](supported-game-build-update.md), and [AGENTS.md](../../AGENTS.md) before designing or implementing a new module.

Rules are tagged by how they are enforced:

- **`[CI-enforced]`** — fails automatically in CI build, static, or contract scripts.
- **`[Regression-tested]`** — guarded by portable or macOS behavior/contract tests.
- **`[Hard review rule]`** — mandatory review gate across all new modules and platform PRs.

> **Start from the clean template:** Copy [`ContractFixtures/reference_module/`](../../ContractFixtures/reference_module) rather than cloning `Hades` or `Hades2`. See [§12](#12-reference-scope-for-new-modules) for the Core types that already implement shared behavior and which parts of the shipped games to use as examples. The [page](../../ContractFixtures/reference_module/frontend/ReferenceFixtureView.swift) links the [numeric editor](../../ContractFixtures/reference_module/frontend/Views/ReferenceFixtureValuesSection.swift), [preset picker and toggle](../../ContractFixtures/reference_module/frontend/Views/ReferenceFixtureCommonControlsSection.swift) and Management views. The [model](../../ContractFixtures/reference_module/frontend/ReferenceFixtureModel.swift) owns the requests and observations. Its [Save Editor example](../../ContractFixtures/reference_module/backend/save_editor.py) uses a versioned JSON save and a one-field catalog without changing Core. For a fixture run, put `{"formatVersion":1,"gold":12}` in `ReferenceFixture/Saves/Slot1.json` under a temporary home; replace that root when adapting the template to a real game.

---

## 1. Product & Safety Philosophy (Owner Decisions)

1. **Warn Instead of Refusing; Separate Current-Run Force Actions (`#832`, `#834`, `#1033`, `#1034`, `#1050`, `#1051`)** `[Hard review rule]`
   - Prefer surfacing contextual warnings and letting the player proceed over hard-blocking controls based on speculative game-rule pre-conditions.
   - Where a game offers both standard progression mechanics and an immediate current-run override (for example, forcing an immediate drop/spawn despite normal progression rules), expose the current-run **Force** action cleanly as a separate explicit flow rather than overloading or silently blocking normal acquisition.
   - Hard-refuse ONLY when execution violates real platform/binary safety invariants (e.g., mismatched game build identity, active unknown-outcome lock, missing mandatory target handle).

2. **Editable-by-Default, Direct & Recoverable Saves (`#1028`, `#1030`, `#1041`, `#1042`, `#1043`, `#1047`)** `[Hard review rule]`
   - Every save field that the module codec can cleanly round-trip stays editable; ambiguous or game-internal semantics receive a non-blocking warning rather than an artificial lock (`AGENTS.md`).
   - Hot Save Editor Apply commits directly through Core Save transactions without requiring a second confirmation prompt, confirming the durable disk write.
   - Save-capable modules (`saveManagement`) default to recoverable live-editing policies: `hotBackup: true`, `restorePolicy: "hotPreferred"`, `stagedRestore: true`.

3. **Narrow Failure Scoping (`#1036`, `#1038`, `#1039`, `#1040`, `#1045`, `#1046`, `#1049`, `#1052`)** `[Hard review rule]`
   - Scope every error strictly to the affected image, save target, or command. Never wedge unrelated workbench capabilities or discard valid state because an optional subsystem failed or returned partial telemetry.

---

## 2. Architecture, Module Boundaries & Core Purity

1. **Strict Module Import Graph (`Tools/product_support.py`)** `[CI-enforced]`
   - Game nouns, offsets, memory/Lua hooks, save codecs, and UI copy stay in the module (`Modules/<id>/frontend/`, `Modules/<id>/backend/`).
   - Core (`Sources/Core/**`, `Backend/core/**`) extracts shared mechanisms once two modules require them, and **Core never imports or names game-specific mechanics**.
   - Core MUST NOT import any game Swift module, and game modules MUST NOT import each other (`Tools/product_support.py` validates the Swift dependency graph at build time).
   - [`Sources/App.swift`](../../Sources/App.swift) sees only generated game bindings — adding a normal game module requires zero edits to Core or `Sources/App.swift`.

2. **Typed Command Contract & Generated Swift Bindings (`Backend/core/command_contract.py`, `Tools/generate_module_commands.py`)** `[CI-enforced]`
   - Every shipping game module includes `commandContract` in `module.json` and keeps ordered command names, timeouts, admission flags, and optional generated controls in sibling `commands.json`. This JSON is build-only: generating Host and Swift worker bindings neither stages nor imports the legacy Python backend.
   - The Python fallback retains its runtime payload validators and routing contracts. While it exists, keep both declarations aligned; the per-module and Reference contract tests compare them without making code generation depend on Python adapters.
   - Regenerate typed Swift bindings via `python3 Tools/generate_module_commands.py --all`. Run `--check` locally; in CI, each shipped module's `Modules/<id>/tests/test_<id>_module_contracts.py` (`check_command_contract_codegen`) verifies its own generated command bindings on single-module PRs, [`tests/test_module_command_contracts.py`](../../tests/test_module_command_contracts.py) verifies the generic generator and reference fixture, and [`tests/test_core_module_packaging_contract.py`](../../tests/test_core_module_packaging_contract.py) validates the reference module contracts.
   - Integrate the Swift module into Host Core cleanly through [`TrainerGameModule`](../../Sources/Core/Host/TrainerGameModule.swift) and [`TrainerGameContext`](../../Sources/Core/Host/TrainerGameContext.swift).

3. **`@Observable` Model Read by Section Views (`#1112`)** `[Regression-tested]` `[Hard review rule]`
   - Declare the module model `@Observable`. Don't use `@Published` or `objectWillChange` in it. Both Hades workbenches use section-scoped observation (`#1104`, `#1305`).
   - Core tracks only the `TrainerHostModel` requirements of an `@Observable` model. State that only the page shows never reaches the Host.
   - `TrainerModuleServices.backendStatus` is not tracked by Observation. Keep observable status in the model and update it from the session or the services status transitions. Track backend access independently of busy state when offline controls stay available during requests.
   - In `workbenchSearch` and `makeManagementCatalog`, read the model inside the closures you return, not while building the catalog. A read while building makes the Host redraw for that state.
   - Mark stored properties that no view shows `@ObservationIgnored`, such as observer tokens, counters and `lazy` services.
   - [`tests/test_reference_module_section_observation.py`](../../tests/test_reference_module_section_observation.py) counts each template section's redraws.

---

## 3. Naming, File Layout & Identifier Conventions

1. **Cross-Layer Module Naming (`module.json`, Swift, Localization)** `[Hard review rule]`
   - What is checked automatically:
     - Manifest validation rejects an `id` outside `^[a-z][a-z0-9_]{0,63}$`.
     - [`Tools/module_inventory.py`](../../Tools/module_inventory.py) discovers each buildable `module.json` directly under `Modules/<id>/`, with a folder name matching the manifest `id`.
     - [`Tools/module_support.py`](../../Tools/module_support.py) validates `frontend.sourceDirectory` inside `Modules/<id>/` (with explicit `frontend.swiftModule`, module-relative `appResources`/`entitlements`, and `backend.sourceDirectory`). The Swift module name must be a valid, nonreserved Swift identifier distinct from `frontend.moduleType`.
     - [`Tools/package_app.py`](../../Tools/package_app.py) (`stage-runtime`) stages the runtime backend and resources from the normalized build selection. The App keeps each module's shape in `Contents/Resources/Modules/<id>/`: `module.json`, the backend package without entitlements plists or `__pycache__`, built libraries in `native/`, and each `appResources` file at its destination. Inside a module's `backend/` package, prefer relative imports (`from .foo import bar`) to keep imports within the package.
     - [`tests/test_localization_completeness.py`](../../tests/test_localization_completeness.py) requires each `Modules/*/frontend/Presentation/Localization/` table to use one key namespace, with the same keys and `{n}` placeholders in both languages.
     - [`tests/test_cross_game_isolation.py`](../../tests/test_cross_game_isolation.py) requires every `TrainerShortcutStorage` to take the manifest `id` (or `<ModuleType>.descriptor.id`) and bans `@AppStorage` in module frontends.
     - At runtime, `TrainerLocalizationStore.registerModulePresentation` refuses a `presentationKeyPrefix` that does not end in `.` or that overlaps `host.` or another module's prefix.

     The rest of this section is a review rule.
   - A module has two key prefixes, and they differ only for a multi-word `id`. `UserDefaults` keys start with the `id` (`dead_cells.`); [`TrainerShortcutStorage`](../../Sources/Core/Input/TrainerShortcutStore.swift) builds shortcut keys from it. Localization keys, accessibility identifiers and operation names start with the `presentationKeyPrefix` (`deadCells.`). For `hades2` both are `hades2.`.

| Artifact | Convention | Valid Examples | Avoid |
| --- | --- | --- | --- |
| `module.json` `id` | Lowercase `snake_case` (single word where natural) | `hades`, `hades2`, `dead_cells`, `astral_ascent` | Hyphens (`dead-cells`), spaces, uppercase |
| Swift module & folder | `Modules/<id>/frontend/` | `Modules/hades/frontend/`, `Modules/hades2/frontend/`, `Modules/dead_cells/frontend/` | `Sources/dead_cells/`, monolithic single file |
| `presentationKeyPrefix` | `<lowerCamelCase>.` (dot-terminated, disjoint from `host.` & siblings) | `hades2.`, `deadCells.`, `astralAscent.` | `dead_cells.`, shared prefixes |
| Localization tables | `Presentation/Localization/<id>.{en,zh-CN}.json` | `dead_cells.en.json`, `dead_cells.zh-CN.json` | Scattered ad-hoc JSON paths |

2. **Canonical Directory & File Decomposition** `[Hard review rule]`
   - Never collapse an entire production module into one monolithic `<Game>Module.swift`. Decompose responsibilities cleanly across matching Swift & Python layers:
     - **Swift frontend (`Modules/<id>/frontend/`)**:
       - `Generated/` (`<Prefix>Command.generated.swift`, generated descriptors/feature specs)
       - `<Prefix>Module.swift` (`TrainerGameModule` conformance & catalog/search/management wiring), `<Prefix>Model.swift`, `<Prefix>View.swift` (or `<Prefix>TrainerView.swift`), `<Prefix>Cheats.swift`, `<Prefix>Types.swift`, `<Prefix>CurrentIssues.swift`
       - `Presentation/<Prefix>Presentation.swift` + `Presentation/Localization/<id>.{en,zh-CN}.json` + `Presentation/SidebarIcon.icns` (wired via `TrainerGamePresentation(moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns")` and declared in `appResources`)
       - `Services/` (`ShortcutStore`, `WorkbenchNavigation`, `ManagementActions`, log watcher/refresh gate)
       - `Views/` (one view per workbench section, its sub-panels, and `<Prefix>ManagementViews.swift`). `<Prefix>View.swift` only stacks the sections and presents sheets; see [hard UI specification §9.3](hard-ui-specification.md#9-motion--page-visibility-isolation)
     - **Python backend (`Modules/<id>/backend/`)**:
       - Keep `__init__.py` lightweight and put the composition entry points (normally `adapter.py` and `command_contract.py`) at the package root. Small independent files such as `cheats.py`, `config.py`, `diagnostics.py`, `preferences.py` and `schema.py` can stay there when needed; these names are examples, not a required file inventory.
       - Group a cohesive domain in a lowercase `snake_case` subpackage with an `__init__.py` when it grows to roughly three or four related implementation files, or earlier when it has an independent boundary worth expressing. This is a review heuristic, not a file-count gate. For example, a larger Save domain could use `save/codec.py`, `save/catalog.py` and `save/provider.py`; a larger runtime domain could use `runtime/`. Keep the Reference fixture's small `save_editor.py` flat; split your copy as its responsibilities grow. Do not create empty subpackages, generic helper layers or shared Core abstractions merely to satisfy the layout.
       - Use relative imports within the game package: `from .save.provider import SaveProvider` at the root, `from .codec import SaveCodec` within `save/`, and `from ..config import settings` from a nested subpackage. Use normal absolute imports for shared Core and other declared dependencies. Keep root entry points focused on composition; avoid cycles and imports from another game or a checkout-specific `Modules.*` path.
       - The manifest remains the owner of import targets. For a hypothetical module `example_game` with `backend.sourceDirectory: "backend"`, a declared `saveManagement.provider` may point to `games.example_game.save.provider:SaveProvider`, and an adapter implemented in `runtime/adapter.py` may use `backend.adapter: "games.example_game.runtime.adapter:ExampleAdapter"`. The suffix after `games.<id>.` follows the resolved Python package hierarchy, independent of the backend directory's filesystem depth. Update the corresponding manifest target when moving a declared entry point (including legacy `commandContract.metadata` if moved); no resolver bridge, new registration in Core or change to `backend.sourceDirectory` is needed merely to introduce a domain subpackage.
       - From a nested module such as `save/provider.py`, import `module_manifest_path` from `core.module_manifest` and call `module_manifest_path(__package__)` to obtain the selected manifest; use its `.parent` for the module root, in a checkout or the App (see §3.5). Use package-local paths for internal files and the declared resource accessor in §4 for `appResources`. Never infer the module or checkout root by counting parents of `__file__` or modifying `sys.path`.
       - Keep game-owned tests, fixtures and helpers in `Modules/<id>/tests/` and game-specific evidence in `Modules/<id>/evidence/`. Shared and cross-game contracts and inputs remain in root `tests/`. When adopting the convention, verify source and staged imports; see the existing [source module import contract](../../tests/test_source_module_import.py) and [resource packaging contract](../../tests/test_module_resource_packaging.py). This convention applies prospectively to new modules; existing Hades backends and shared Core do not need layout-only migrations.
     - **Native code (`Modules/<id>/native/`)**: C sources declared in `nativeLibraries` and the generated `SupportedBuildIdentity.h`. The build places each library at `Contents/Resources/Modules/<id>/native/<filename>` in the App.
     - **Tests (`Modules/<id>/tests/`)**: game-owned behavior tests (`test_<id>_*.py`), fixtures, helpers, and watchdog budgets (`MGT_PLATFORM = "macos"` when macOS-only). Root `tests/` keeps only shared and cross-game contracts.
     - **Tools (`Modules/<id>/tools/`)**: optional game-specific offline catalog, Save-ID, or terminology generators.
     - **Evidence (`Modules/<id>/evidence/`)**: everything recorded about this one game: source research, coverage and audit data, incident write-ups and supported-build snapshots. A record tied to one game build goes in that build's snapshot directory (`supportedBuild.referenceDirectory` while it is the supported build), and tests read it from there. Evidence ships only through a declared `appResources` entry. `docs/` keeps only shared platform material and records that span games or Core.

3. **Identifier Formats Across Swift, Wire & Persistence** `[Hard review rule]`

| Identifier | Required Format | Valid Example | Invalid Drift |
| --- | --- | --- | --- |
| `TrainerWorkbenchSectionItem.id` | `<id>-workbench-<section>` (kebab-case) | `hades2-workbench-values` | Localization dot-key (`deadCells.section.vitals`) |
| `TrainerToolWindows` ID | `<id>-<tool>` (kebab-case) | `hades2-save-editor` | Unprefixed `"save-editor"` |
| `accessibilityIdentifier` | `<prefix><area>.<control>` (`camelCase`) | `hades2.numericDisclosure`, `hades2.worldActions.apply` | Unprefixed IDs |
| `cheat.id` & `shortcutID` | `camelCase` | `damageMultiplier`, `decreaseGameSpeed`, `increaseGameSpeed` | `snake_case` or space-separated IDs |
| Wire JSONL commands | `snake_case` (Core Save `core.save.*`) | `set_desired`, `set_stat`, `save_editor_open` | `camelCase` command names |
| `UserDefaults` keys | `<id>.<key>` (`<key>` segment `camelCase` or dot-grouped `camelCase`) | `hades.shortcut.decreaseGameSpeed`, `hades2.shortcut.action.decreaseGameSpeed`, `dead_cells.shortcut.increaseGameSpeed` | Unprefixed keys, the `presentationKeyPrefix` (`deadCells.`), or `snake_case` `<key>` segments |

4. **Localization Key Namespaces & Shared Copy** `[Hard review rule]`
   - Group keys strictly under standard namespaces inside `<prefix>`: `.section.*`, `.vital.*`, `.metric.*`, `.stat.*`, `.feature.*`, `.shortcut.*`, `.status.*`, `.manage.*`, `.profile.*`, `.diagnostics.*`, `.saveEditor.*`, `.workbench.*`, `.error.*`, `.warning.*`.
   - Reuse `host.*` keys wherever Core already provides the wording rather than duplicating them under `<prefix>`.
   - Follow player-facing copy, punctuation, and jargon bans defined in [`hard-ui-specification.md` §3](hard-ui-specification.md#3-workbench-information-architecture-copy--player-facing-naming).

5. **Single-Folder Checkout, Staging & Layout Validation** `[CI-enforced]`
   - Follow §13 to create the module. `backend.sourceDirectory` defaults to `backend` and must resolve to a Python package containing `__init__.py`. A checkout and the App both resolve `games.<id>` through the manifest in `Modules/<id>/`, including relative imports within the module. Do not add per-game bridges under `Backend/games/`. A backend that needs the manifest during import uses `core.module_manifest.module_manifest_path(__package__)` (or `__name__` in the package initializer), which returns the manifest selected by the resolver. Derive module-root paths from its parent; the Python package can be nested at any depth.
   - `appResources.source`, `buildRequirements.entitlements`, `supportedBuild.referenceDirectory` and `nativeLibraries.source` start at the module root. `buildRequirements.luaScripts` starts at the backend package. `appResources.destination` is the resource name in the App and the runtime lookup key in both environments. A checkout reads the declared source and the App reads the declared destination, even when both paths exist. The staged backend declares the packaged layout explicitly in `Backend/MODULE_LAYOUT`; source checkout directory names do not determine runtime resource resolution. The build plan rejects duplicate or file/directory-overlapping destinations, case/Unicode-conflicting directory prefixes, backend directory aliases and reserved cleanup paths across the module manifest, backend files, native library outputs and app resources. The generated UUID header goes under `native/`.
   - Use `python3 Tools/product_support.py <id>` to get the build selection. `Tools/package_app.py stage-runtime` takes that selection, the checkout root and a fresh `Contents/Resources` directory. The App build and the command generator use this layout so a staged backend loads `games.<id>` and its declared resources from the same tree. In Git checkouts implicit backend, Swift and asset-catalog files come from the index; stage new files before building. A selected diagnostic validates its own inputs and compares declared App identities, while `validate_game_module.py --all` retains strict full-inventory validation.

---

## 4. Manifest (`module.json`), `Info.plist`, Build & Packaging Invariants

1. **Single Owner per Version, Identity & Build Image (`app.json`, `Info.plist`, `module.json`)** `[CI-enforced]`
   - **Product version** (`CFBundleShortVersionString` / `CFBundleVersion`): lives ONLY in [`Info.plist`](../../Info.plist) and changes ONLY in release PRs (`AGENTS.md`).
   - **Product manifest**: product name, bundle ID, minimum macOS, host architectures, and bundled `modules` live in [`app.json`](../../app.json).
   - **Supported game build**: exact verified game build identity lives ONLY under `supportedBuild` in the module's `module.json` (`architecture`, `uuid`, `originalExecutableSHA256`, `referenceDirectory`, optional `nativeUUIDHeader`, `steamBuildID` whenever `steamAppId` is declared, and **exactly one** of `bundleVersion`, `contentBuildInfo`, or `buildVersion` — use `buildVersion` for non-Steam builds, matching [`Tools/supported_build.py`](../../Tools/supported_build.py)).
   - Never hardcode or duplicate versions, build IDs, UUIDs, or SHA-256 hashes in Python/Swift code, workflows, or docs — read them from their owner.
   - Verify native images fail-closed against `supportedBuild` using [`Backend/core/macho.py`](../../Backend/core/macho.py) (`AGENTS.md` Hard Rule #4).

2. **Manifest Blocks & Packaged Resources (`Backend/core/module_manifest.py`)** `[CI-enforced]`
   - Validate all manifests with `python3 Tools/validate_game_module.py --all` and `python3 Tools/supported_build.py`.
   - Required blocks: `targetApplication` (`processName` plus at least one of `bundleIdentifier` or `executablePathSuffix`) and `commandContract`.
   - Capability blocks as applicable: `steamAppId`, `supportedBuild`, `nativeLibraries`, `saveManagement`, `buildRequirements` (LLDB Python, debugger entitlement, `processTimeWarp`, build-verified `luaScripts`), and `appResources` (including `SidebarIcon.icns`).
   - Access packaged data exclusively via `GameAdapterContext.module_resource_path(destination)` in Python and [`TrainerModuleResources.swift`](../../Sources/Core/Host/TrainerModuleResources.swift) in Swift using the same resource destination in development staging and the packaged `.app`.

3. **Architecture Separation & Atomic `.app` Publication (`#938`)** `[Hard review rule]`
   - Host architecture is governed by `app.json`; target game architecture and any injected C libraries belong in `supportedBuild` (`arm64` Host App can drive an `x86_64` game via Rosetta + LLDB).
   - Build outputs publish atomically so a failed link, resource check, or `codesign --verify` never clobbers a previously working `.app` artifact in `dist/` until the new bundle is verified.

---

## 5. Localization & Declarative Cheat Catalog Contract (`#828`, `#841`)

1. **Strict Active-Language Localization & Canonical Game Terms (`TrainerLocalization.swift`, `tests/test_localization_completeness.py`)** `[Regression-tested]` `[Hard review rule]`
   - All trainer-owned strings MUST exist in both English (`en`) and Simplified Chinese (`zh-CN`) under the module's declared localization prefix, with identical keys and format placeholders ([`TrainerLocalization.swift`](../../Sources/Core/Host/TrainerLocalization.swift), [`tests/test_localization_completeness.py`](../../tests/test_localization_completeness.py)).
   - Render all trainer labels and catalog options strictly in the active App UI language — **never synthesize `"CN · EN"` / `"EN · CN"` bilingual strings or proactively append translations** (preserve foreign terms only where the game's own active-language catalog naturally uses them).
   - Source official game terms (items, characters, stats, slots) from the game's own localization/data catalog rather than ad-hoc machine translations.
   - For non-Steam builds, set `target.gameVersion` equal to `supportedBuild.buildVersion` so terminology and installed-source hash snapshots stay aligned.

2. **Declarative Cheat Catalog (`Backend/core/cheats.py` & `Sources/Core/Cheats/`)** `[Regression-tested]` `[Hard review rule]`
   - Declare standard toggles, value multipliers, locks, and one-shot triggers once using Core's declarative schema: [`CheatCatalog`](../../Backend/core/cheats.py), `CheatDefinition`, `CheatKind`, `CheatLabel`, and `CheatBackendAction` on Python side paired 1:1 with [`TrainerCheatCatalog`](../../Sources/Core/Cheats/TrainerCheatDefinition.swift), `TrainerCheatDefinition`, `TrainerCheatKind` (`.toggle`, `.value`, `.lock`, `.oneShot`), and `TrainerCheatLabel` in Swift, rendered through [`TrainerCheatRenderer.swift`](../../Sources/Core/Cheats/TrainerCheatRenderer.swift).
   - Extend the same catalog on every slice. Derive rendered groups, search and feature shortcuts from its entries. A game-specific picker may supply arguments to a catalog action. Observations and game-specific editors can have separate navigation metadata. Keep unimplemented ideas in issues.
   - Check coverage independently. Compare durable actions with the runtime preference fields, accounting for native field names. In the macOS model journey use [the shared catalog contract](../../tests/cheat_catalog_contract.py) as in [the reference journey](../../tests/test_reference_fixture_session_integration.py). It compares backend definitions to compiled Swift, registered shortcuts and actual search results. Pass only non-feature bindings (such as Disable All and speed step keys) as auxiliary shortcuts. Exercise missing selections and changes of run as well as the ready state.
   - **Contract Validation & ID Migration**: Validate every declared backend action against `commandContract` with `validate_commands`; track deprecated IDs via `retired_ids`; apply canonical-wins alias migration through `migrate_identity_map` and `migrate_shortcut_payload`.

3. **Separate Catalogs, Live State, and Action Receipts** `[Hard review rule]`
   - Fetch browseable definitions and display metadata independently from connect, status, and mutating commands. Use shipped build-specific data when sufficient; discover runtime-only definitions from the game when needed. Do not require a live connection for definitions the module already has.
   - Status owns current values, capabilities, and context-dependent choices such as room exit targets. A cached definition is not evidence that its action is currently available.
   - A catalog refresh must not decide whether the game is connected or a previous action succeeded. Keep the current valid view through sparse replies. Scope live-derived caches to the build and runtime generation they describe; do not present an incomplete or stale revision as the current snapshot.
   - When a runtime catalog may exceed the transport's result limit, read a single consistent snapshot in byte-bounded pages. Exercise initial connection, generation replacement, and an interrupted oversized catalog read independently from action receipts.

4. **Official Descriptions in Catalog Selectors (`#1132`)** `[Hard review rule]`
   - Resolve player-facing official descriptions from each game’s supported-build localization by stable content/text ID. Follow description-field inheritance independently of title inheritance. Keep the game’s paragraphs, units, and verified literal numbers; do not guess a rarity/level value or show raw game markup. Document missing source text and unresolved contextual substitutions per language (see [`official-picker-description-audit.md`](official-picker-description-audit.md) for the Hades I / II coverage audit example).
   - Resolve/cache descriptions with the catalog or localization source, never on hover. Keep offline browsing, action availability, and manual selections unchanged. Core receives optional plain text and does not resolve game IDs or parse game formatting.
   - Set the leaf’s `toolTip` (including disabled leaves) or supply the shared grouped/resource picker’s `itemDescription`. The closed control derives accessibility help from the selected leaf. Verify real open-menu hover and consider nested, missing, and multiline entries. No inline effect description in item titles.

---

## 6. Target Identity, Connection Modes, Stale Replies & Unknown Outcomes

1. **Unknown Outcomes Block Mutations Only & Keep Read-Only Status (`#1038`, `#1046`, Hard Rule #2)** `[Regression-tested]` `[Hard review rule]`
   - When a command in [`TrainerBackendSession`](../../Sources/Core/Runtime/TrainerBackendSession.swift) / [`BackendClient`](../../Sources/Core/Runtime/BackendClient.swift) times out or loses its reply, its effect on the game is unknown. **Never replay it automatically.**
   - Lock further mutating requests against that target process until the **game process restarts** (a restarted Python backend against the same live game PID is NOT a new game process).
   - Preserve **read-only status/snapshot inspection** (`#1038`, `#1046`) while locked so current game telemetry, diagnostics, and read-only Save inspection continue working transparently.
   - Only durable desired settings (toggles, locks, time scale) may re-apply on reconnect, and only after runtime readiness is verified ([`TrainerConnectionPolicy.swift`](../../Sources/Core/Host/TrainerConnectionPolicy.swift)).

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
   - Declare what a command needs in `command_contract.py` (`trusted`, `offline`, `owner`; an offline intent always needs target ownership) and send it with [`TrainerBackendSession.send(_:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift). A control, its shortcut and its search result read [`TrainerBackendStatus.admissionIssue(for:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift) for the same reason, then add the module's own request lane and game readiness. A module that keeps controls off request churn stores `TrainerBackendStatus.admission` (`TrainerBackendAdmission`) and asks it `issue(for:connected:)`, as Hades II does; never copy ownership, trust or protocol flags into a module type.

8. **Idle Refresh & State Ownership (`#1186`, `#1187`, `#1189`)** `[Hard review rule]`
   - A connected, idle module sends no periodic status requests. User-requested refreshes and relevant game lifecycle changes update visible state without redundant requests or older observations replacing newer ones.
   - Check availability against the state each control actually needs. Save-owned resources remain usable where available without a live combat actor. Active-run and scene controls follow the current owner and discard stale observations on transitions.

---

## 7. Process Discovery, Log Watching & Multi-Instance Target Ownership

1. **Process Discovery & Ownership (`TrainerTargetProcessMonitor.swift`, `TrainerTargetOwnership.swift`, `Backend/core/target_probe.py`)** `[Regression-tested]`
   - Discover processes solely via `module.json` `targetApplication` rules and verify binary ownership via [`Backend/core/target_probe.py`](../../Backend/core/target_probe.py).
   - Coordinate multi-module / multi-instance ownership strictly through [`TrainerTargetOwnership.swift`](../../Sources/Core/Host/TrainerTargetOwnership.swift) (guarded by [`tests/test_host_target_ownership.py`](../../tests/test_host_target_ownership.py)) so modules never attach to a sibling game or wrong launch instance.

2. **Asynchronous Game Log Watching (`TrainerFileLogWatcher.swift`)** `[Regression-tested]`
   - Tail game logs exclusively through [`TrainerFileLogWatcher`](../../Sources/Core/Runtime/TrainerFileLogWatcher.swift) rather than re-implementing file polling or ad-hoc offset readers in modules.

---

## 8. Wire Protocol, Command Contracts, Sidecars & Recovery Journal

1. **JSONL Framing, Protocol & Operation Profiles (`Backend/core/`)** `[Regression-tested]`
   - Communicate between Host Swift and Python backend over [`Backend/core/framing.py`](../../Backend/core/framing.py) and [`Backend/core/protocol.py`](../../Backend/core/protocol.py), scheduling cancellation and bounded command timeouts via [`Backend/core/operation_profile.py`](../../Backend/core/operation_profile.py) and [`Backend/core/command_contract.py`](../../Backend/core/command_contract.py).

2. **Sidecars & Resident Lua Identity (`Backend/core/sidecar.py`, `Backend/core/runtime_recovery.py`)** `[Regression-tested]` `[Hard review rule]`
   - Resident Lua identity is automatically derived from the SHA-256 of the shipped Lua source loaded at runtime (`module.json` `buildRequirements.luaScripts`) — no manual hash constants or manual bump integers.
   - Persist runtime injection leases and recover/inspect injected state via [`Backend/core/runtime_recovery.py`](../../Backend/core/runtime_recovery.py) and [`Backend/core/sidecar.py`](../../Backend/core/sidecar.py).

3. **Main-Thread Command Mailbox Split (`Native/CommandMailbox/`, `Backend/core/command_mailbox.py`)** `[Regression-tested]` `[Hard review rule]`
   - For commands that must run on the game's main thread, start from [`ContractFixtures/reference_module/native/CommandMailbox.c`](../../ContractFixtures/reference_module/native/CommandMailbox.c) and [`ContractFixtures/reference_module/backend/mailbox.py`](../../ContractFixtures/reference_module/backend/mailbox.py) (exercised end-to-end in [`tests/test_reference_module_mailbox_macos.py`](../../tests/test_reference_module_mailbox_macos.py)).
   - **Core owns** the mailbox protocol (`Native/CommandMailbox/`), pump, install steps, `check_install_status` mapping, and every receipt transition (`Backend/core/command_mailbox.py`); LLDB injection loads the library via [`load_native_image`](../../Backend/debugger/native_image.py#L37).
   - **Each module owns** its lease, exact-image check (`SupportedBuildIdentity.h`), game update hook, command payload, and `_classify_error` verdict separating a known business `Refusal` from an `UnknownOutcome`.

4. **Two-Primitive Core Direct Injection Cap (`Sources/Backend/Direct/`, `#1718`, `#1720`)** `[Hard review rule]`
   - Core Direct under [`Sources/Backend/Direct/`](../../Sources/Backend/Direct) is capped at **exactly two** OS-level injection primitives sharing one narrow, game-agnostic wire and refusal contract ([`DirectBootstrap.swift`](../../Sources/Backend/Direct/DirectBootstrap.swift)): **verify supported image `LC_UUID` (and optional code prefixes) → load packaged module dylib → invoke its entry symbol with opaque arguments**, reporting uniform refusal codes (`incompatible`, `not_connected`, `attach_denied`, `runtime_not_ready`, `debugger_start`, `debugger_lost`, `outcome_unknown`):
     - [`RosettaDirectBootstrap`](../../Sources/Backend/Direct/RosettaDirectBootstrap.swift) (with [`RosettaDebugserver`](../../Sources/Backend/Direct/RosettaDebugserver.swift)) — for `x86_64` games running under Rosetta 2 via `/Library/Apple/usr/libexec/oah/debugserver`.
     - [`Arm64MachBootstrap`](../../Sources/Backend/Direct/Arm64MachBootstrap.swift) — for native `arm64` games via `csops` modifiable-code preflight, `task_for_pid`, `dyld_all_image_infos` inspection, and an anonymous Mach loader thread running `dlopen` + `dlsym(entrySymbol)(opaqueArguments)`.
   - **No third Core Direct injector** may be added without explicit architectural review. `Sources/Backend/Direct/` must stay strictly free of game names, auxiliary helper paths, or VM/Lua concepts.
   - **Thin-C + in-engine runtime pattern**: each module wraps one of the two Core primitives in a thin `<Game>Direct.swift` adapter (`HadesDirect.swift`, `Hades2Direct.swift`, `DeadCellsDirect.swift`) and keeps all game-specific hooking, auxiliary library loading, and VM bridging inside its injected `CommandMailbox.c` and in-engine runtime (for example, Lua VM for Hades I / Hades II, or in-process HashLink JIT for Dead Cells) rather than adding per-game attachers or thick engine logic in Core.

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
   - Every profile (`TrainerProfileSelection.swift`), preference file, shortcut map, data directory, and save snapshot carries an explicit schema version (`Backend/core/persistence.py`).
   - Ship explicit migrations from the previous schema version with automated migration tests.
   - **Fail closed on newer OR unreadable schemas (`#998`, `#1019`)**: If version metadata is newer than supported or cannot be parsed cleanly, refuse writes/loads immediately (`Entry.isNewer` / error feedback) — NEVER overwrite, truncate, or treat unreadable version metadata as version `0`/`1`. Always write new data cleanly before removing old files.

2. **Unicode-Exact UTF-8 Identity (`#952`)** `[Regression-tested]`
   - Compare and key persisted profile/slot identities by exact UTF-8 byte sequences (`utf8.elementsEqual`) paired with backend canonical `id` rather than NFD/NFC-folding filesystem heuristics.

3. **Core Save Transactions, Metadata Preservation, `NaN` Round-Tripping & Rollback (`#906`, `#924`, `#928`, `#937`, `#951`, `#970`, `#979`, `#999`, `#1003`, `#1030`, `#1042`)** `[Regression-tested]` `[Hard review rule]`
   - Execute ALL Save backups, restores, and Save Editor writes exclusively through Core Save (`Backend/core/save_service.py`, `save_editor.py`, `save_restore.py`, `save_snapshots.py`, `structured_save_edit.py` + Swift [`TrainerSaveEditorModel`](../../Sources/Core/Save/TrainerSaveEditorModel.swift)):
     1. Verified pre-write recovery copy (never auto-deleted or auto-restored).
     2. Atomic file replacement.
     3. Post-write verification.
     4. Rollback on failure — rolling back **only mutated targets** (`#906`, `#924`) rather than touching innocent files.
   - **Save Editor Foundation vs Per-Game Customization**: Because save structures vary deeply across games, **every game module's Save Editor is expected to be customized per game**, with Core acting strictly as the **shared foundation layer** (`Backend/core/save_*` atomic/recovery transactions, `SaveEditorWorkspaceRegistry`, [`TrainerStructuredSaveEditorClient`](../../Sources/Core/Save/TrainerStructuredSaveEditorClient.swift), `.trainerSaveEditorWindow()`, and reusable [`TrainerSaveEditorShell`](../../Sources/Core/UI/Components/TrainerSaveEditorShell.swift) headers/banners/workbench bar/workspace/review header). Use Core's catalog-driven turnkey stack (`SaveEditorSpec`, `CatalogSaveWorkspace`, [`TrainerSaveEditorModel.makeWindow`](../../Sources/Core/Save/TrainerSaveEditorModel.swift)) when schema-driven tables suffice (see the [reference module example](../../ContractFixtures/reference_module/backend/save_editor.py)), or build a custom Save Editor on top of Core's transaction + `TrainerSaveEditorShell` primitives without re-inventing transaction safety or window/review chrome; raise `SaveEditorRequestError` / `completion.rejected(message:)` for inline validation messages.
   - Preserve POSIX permissions, mtimes, xattrs, and **Finder tags** across writes/restores via descriptor-bound `copy_save_metadata` (`#928`, `#937`, `#970`, `#1003`).
   - Preserve raw IEEE-754 `NaN` payloads and unedited deep structures bit-for-bit across codec round-trips while keeping UI slider bounds strictly finite (`#951`, `#979`, `#999`).
   - Default save-capable manifests to `hotBackup: true`, `restorePolicy: "hotPreferred"`, `stagedRestore: true` (`#1030`, `#1042`). See [`docs/reference/core/automatic-backup-retention.md`](../reference/core/automatic-backup-retention.md) and [`docs/reference/core/management-workflows.md`](../reference/core/management-workflows.md).
   - Prefix all module `UserDefaults` keys with `<id>.`.

---

## 11. Test Harness & CI Tribal Knowledge

1. **Test Isolation (Hard Rule #1)** `[CI-enforced]`
   - Tests, local scripts, and smoke launches MUST NEVER touch real game save directories or `~/Library/Application Support/MacGamingTrainer`.
   - Always run standalone Python scripts with temporary `HOME` and `TMPDIR`; [`Tools/run_linux_checks.sh`](../../Tools/run_linux_checks.sh) and [`Tools/run_macos_checks.sh`](../../Tools/run_macos_checks.sh) set isolated temporary roots automatically.
   - A temporary `HOME` does not isolate the built App: run App smoke checks as [`AGENTS.md`](../../AGENTS.md) hard rule 1 describes, with a temporary `TMPDIR`.

2. **`git ls-files` Discovery, Per-Game Ownership & Platform Split** `[CI-enforced]`
   - Put module-owned tests, fixtures, helpers, and budgets under `Modules/<id>/tests/`; keep Core/shared contracts cleanly isolated under root `tests/`. Both check runners collect tests via **`git ls-files`** — newly written untracked test files (`Modules/<id>/tests/test_*.py` or shared `tests/test_*.py`) are **skipped silently** until staged/tracked in Git (`git add`)!
   - Build and exercise the [offline Reference worker](../../ContractFixtures/reference_module/README.md) with `python3 tests/test_reference_swift_worker.py`. Use `MGT_PLATFORM = "both"` for the same worker journey on Linux and macOS. Tag macOS-only tests with `MGT_PLATFORM = "macos"` at module top level; keep all pure backend/codec/manifest/contract tests portable so Linux CI (`backend-contracts`) executes them. Native macOS fixture journeys inherit watchdog protection from [`tests/macos_fixture_policy.py`](../../tests/macos_fixture_policy.py).

3. **Behavior Contracts Over Implementation Pinning (`#1187`, `#1193`)** `[Hard review rule]`
   - Write executable behavior-contract tests (state transitions, command/receipt semantics, save round-trips, capability gates, observation boundaries) rather than source-text regex pins, duplicated constant assertions, or brittle offscreen AppKit/rasterized UI geometry harnesses.
   - Frontend verification splits cleanly into automated headless Swift/Python model & context contract tests (`Modules/<id>/tests/test_<id>_model_flow.py`) plus live rendered-App acceptance by the owner.

4. **Required Checks & Per-Game CI Workflow** `[CI-enforced]` `[Hard review rule]`
   - For static and contract verification, run `python3 Tools/validate_game_module.py --all`, `python3 Tools/supported_build.py` and `python3 Tools/python_static_checks.py`, which covers the module's backend package and declared Save provider from its manifest. CI verifies generated Swift bindings through the parity test in §2.2.
   - Build & runtime lanes: `bash Tools/run_linux_checks.sh [--scope core|<id>]`, `./build.sh --typecheck --all`, `./build.sh <id>`, `./build.sh`, and `bash Tools/run_macos_checks.sh [--scope core|<id>]`. `Tools/ci_scope.py` scopes tests on single-module PRs to the changed module. Build inputs owned only by a module in `app.json` select its diagnostic App; build inputs owned by a standalone module outside `app.json` select the full product App build plan. Linux and macOS Swift tests cache compiled artifacts per scope.
   - Obtain independent review approval on the exact head SHA before squash-merging with `gh pr merge <n> --squash --match-head-commit <sha>`, and record any unverified real-game/real-App steps in the PR description (`AGENTS.md`).

---

## 12. Reference Scope for New Modules

Start from [the reference fixture](../../ContractFixtures/reference_module). Use Core as the implementation reference for shared behavior, including command admission, queued desired intents, reply routing, diagnostics, and Save transactions. Use Hades II to choose the equivalent player interaction, not as a module to copy wholesale. Keep native mechanics, vocabulary, and save formats in the game module.

Before writing any of these in a module, use the Core piece:

| Need | Use | Rule |
| --- | --- | --- |
| Send a command with the right timeout, trust and ownership | Declare `trusted`, `offline` and `owner` in `command_contract.py`; send with `TrainerBackendSession.send(_:connected:)` | [§2.2](#2-architecture-module-boundaries--core-purity), [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Say whether a control, its shortcut and its search result can run now, and why not | `TrainerBackendStatus.admissionIssue(for:connected:)`; store `TrainerBackendAdmission` to keep controls off request churn | [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Handle a lost reply or timeout | `TrainerBackendSession` refuses further changes to that game process until it restarts and keeps read-only status; never retry | [§6.1](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Reconnect after the game or backend restarts | Core decides when to reconnect; the module re-applies only durable settings (toggles, locks, speed) once its runtime reports ready | [§6.1](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Show desired versus observed state for a durable feature | `TrainerFeaturePresentation` | [§6.2](#6-target-identity-connection-modes-stale-replies--unknown-outcomes), [UI §6](hard-ui-specification.md#6-action-buttons-semantic-icons-7-phase-features--shared-controls) |
| Queue desired edits while requests are in flight | `TrainerDesiredIntents` | [§6.2](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Decide whether a reply is current or stale | The backend reply declares the observation it describes; Core routes the exact receipt | [§6.6](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Find the game and keep a second App instance out | Declare `targetApplication` in `module.json`; Core watches the process and holds target ownership | [§7.1](#7-process-discovery-log-watching--multi-instance-target-ownership) |
| Follow the game's log | `TrainerFileLogWatcher` | [§7.2](#7-process-discovery-log-watching--multi-instance-target-ownership) |
| Declare cheats and their labels | `Backend/core/cheats.py`, `Sources/Core/Cheats/` | [§5.2](#5-localization--declarative-cheat-catalog-contract-828-841) |
| Global shortcuts and their storage | `GlobalHotkeys`, `TrainerShortcutStore` | [§9](#9-global-hotkeys--shortcut-persistence) |
| Text drafts that survive background updates and retire on resets | `TrainerTextField` / `TrainerNumberField` with `TrainerObservedDrafts` and `trainerDraftGeneration`; `TrainerSheetLifetime` for sheet callbacks | [UI §8](hard-ui-specification.md#8-text-input-ime-focus-click-away-appkit-bridges--sheets) |
| Workbench search | `TrainerWorkbenchSearchCatalog`, reading the same reason as the control | [UI §10.2](hard-ui-specification.md#10-feedback-current-issues-workbench-search-management--tool-windows) |
| Profiles, backups and a Save Editor | Profiles: `Backend/core/persistence.py`. Backups, restores and writes: Core Save (`Backend/core/save_service.py`). Editor: `SaveEditorSpec` and `CatalogSaveWorkspace` in `Backend/core/save_editor.py`, `TrainerSaveEditorModel.makeWindow` | [§10](#10-persistence-schema-evolution--core-save-transactions) |
| Diagnostics report and export | `TrainerDiagnosticsService` | [UI §10](hard-ui-specification.md#10-feedback-current-issues-workbench-search-management--tool-windows) |
| Run commands on the game's main thread | `Native/CommandMailbox/` and `Backend/core/command_mailbox.py`, starting from the template's `native/CommandMailbox.c` | [§8.3](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |
| Direct first-connection injection into a running game | Core Direct under `Sources/Backend/Direct/`: `RosettaDirectBootstrap` (`x86_64`/Rosetta) or `Arm64MachBootstrap` (`arm64`), wrapped by a thin `<Game>Direct.swift` | [§8.4](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |

When a new module needs shared behavior that is not listed and another game already has it, move it into Core first and use it from both. The module writes only game meaning: commands, names, rules and save fields.

[Reference Grade #1232](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1232) records the Hades I / II cleanup and verification evidence. Follow the [UI specification](hard-ui-specification.md) and its verification matrix for changes to player-facing controls.

---

## 13. New Module End-to-End Checklist

1. **Design the first player journey.** Record the supported game build and one complete route a player can verify before adding more features. Use the [Host shell and Core component map](hard-ui-specification.md#0-host-shell-blueprint-ownership-boundaries--core-component-map) to choose controls and Hades II for the closest player interaction.
2. **Scaffold the standalone module.** Copy [`ContractFixtures/reference_module/`](../../ContractFixtures/reference_module) to `Modules/<id>/`. Rename the fixture's `reference_fixture`, `ReferenceFixture`, and `referenceFixture` identifiers and files. Give `frontend.swiftModule` a unique PascalCase name and follow the layout in §3. Declare required manifest blocks and the capabilities the journey uses (§4). Stage the new files and generate the typed bindings (§2.2). Keep the module out of `app.json` during this slice.
3. **Run the first journey before expanding.** Wire presentation (including the packaged sidebar icon), sections, search, and management using Core (§12). Use section-scoped observation (§2.3), the same availability and reason for controls, shortcuts, and search (§6.7), English and Simplified Chinese labels (§5), and `<id>.`-prefixed preferences. Cover the journey in the module's macOS model-flow test; verify generated bindings in its portable contract test (§2.2, §11). Run the applicable module-scoped checks from §11, build with `./build.sh <id>`, and smoke-test the standalone App with isolated data. Expand after this journey works.
4. **Integrate and verify the product.** Add the ID to `modules` in [`app.json`](../../app.json). Verify standalone and unified builds through the existing build and CI lanes (§11). Apply the [UI verification matrix](hard-ui-specification.md#12-ui-verification-matrix) to the rendered App and record real-App or game acceptance separately from fixture results. For release validation, follow [`AGENTS.md`](../../AGENTS.md#before-a-release-owner-about-15-minutes).
