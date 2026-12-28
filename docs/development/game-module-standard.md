# Game Module Engineering Standard & Platform Tribal Knowledge

This standard defines the mandatory architecture, naming, file layout, manifest, localization, cheat-catalog, runtime-safety, hotkey, persistence, Save-transaction, and verification contracts for every game module in `MacGamingTrainer`. Read it alongside the [Hard UI Specification](hard-ui-specification.md), the [Supported Game Build Update Runbook](supported-game-build-update.md), and [AGENTS.md](../../AGENTS.md) before designing or implementing a new module.

Rules are tagged by how they are enforced:

- **`[CI-enforced]`** — fails automatically in CI build, static, or contract scripts.
- **`[Regression-tested]`** — guarded by portable or macOS behavior/contract tests.
- **`[Hard review rule]`** — mandatory review gate across all new modules and platform PRs.

> **Start from the declared pack example:** For a production game pack, use [`ContractFixtures/reference_pack/`](../../ContractFixtures/reference_pack) and the [declared workbench contract](game-pack-workbench.md), not a copy of a shipped game's frontend. The former full SwiftUI Reference was retired under [#2192](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2192). Keep [`ContractFixtures/reference_module/`](../../ContractFixtures/reference_module) only for offline Worker, Save and native protocol tests. The production App is Core-only; each shipping module is a separately verified declarative pack. See [§12](#12-reference-scope-for-new-modules) and [§13](#13-new-module-end-to-end-checklist) for the authoring path.

---

## 1. Product & Safety Philosophy (Owner Decisions)

1. **Warn Instead of Refusing; Separate Current-Run Force Actions (`#832`, `#834`, `#1033`, `#1034`, `#1050`, `#1051`)** `[Hard review rule]`
   - Prefer surfacing contextual warnings and letting the player proceed over hard-blocking controls based on speculative game-rule pre-conditions.
   - Where a game offers both standard progression mechanics and an immediate current-run override (for example, forcing an immediate drop/spawn despite normal progression rules), expose the current-run **Force** action cleanly as a separate explicit flow rather than overloading or silently blocking normal acquisition.
   - Hard-refuse ONLY when execution violates real platform/binary safety invariants (e.g., mismatched game build identity, an unresolved effect or unavailable route that makes this operation inadmissible, missing mandatory target handle).

2. **Editable-by-Default, Direct & Recoverable Saves (`#1028`, `#1030`, `#1041`, `#1042`, `#1043`, `#1047`)** `[Hard review rule]`
   - Every save field that the module codec can cleanly round-trip stays editable; ambiguous or game-internal semantics receive a non-blocking warning rather than an artificial lock (`AGENTS.md`).
   - Hot Save Editor Apply commits directly through Core Save transactions without requiring a second confirmation prompt, confirming the durable disk write. Apply writes the chosen draft even if the slot has changed or the game is running; a hot Apply confirms only the write to disk.
   - Save-capable modules (`saveManagement`) default to recoverable live-editing policies: `hotBackup: true`, `restorePolicy: "hotPreferred"`, `stagedRestore: true`.

3. **Narrow Failure Scoping (`#1036`, `#1038`, `#1039`, `#1040`, `#1045`, `#1046`, `#1049`, `#1052`)** `[Hard review rule]`
   - Scope every error strictly to the affected image, save target, or command. Never wedge unrelated workbench capabilities or discard valid state because an optional subsystem failed or returned partial telemetry.

---

## 2. Architecture, Module Boundaries & Core Purity

Every production pack follows the shared [declared workbench contract](game-pack-workbench.md) and [§13](#13-new-module-end-to-end-checklist), not a new SwiftUI game module. All shared ownership and safety guarantees still apply.

1. **Strict Module Import Graph (`Tools/BuildSupport/Manifest.swift`)** `[CI-enforced]`
   - Game nouns, offsets, memory/Lua hooks, save codecs, and UI copy stay in the module (declared workbench, `worker/`, `native/` and module-owned resources).
   - Core (`Sources/Core/**`, `Sources/Backend/**`) extracts shared mechanisms once two modules require them, and **Core never imports or names game-specific mechanics**.
   - Core MUST NOT import any game Swift module, and game modules MUST NOT import each other (`Tools/BuildSupport/Manifest.swift` validates the Swift dependency graph at build time).
   - [`Sources/App.swift`](../../Sources/App.swift) starts Core and the shared pack library for installed packs. Adding a compatible pack requires zero edits to Core or `Sources/App.swift`.

2. **Typed Command Contract & Generated Swift Bindings (`commands.json`, `Tools/generate_module_commands.sh`)** `[CI-enforced]`
   - Every shipping game module includes `commandContract` in `module.json` and keeps ordered command names, timeouts, admission flags, and optional generated controls in sibling `commands.json`. This is declarative input for the generators and host tools. Each Worker uses its typed generated command bindings. The pack builder projects `commands.json` into the verified runtime manifest; Core derives admission from that contract. No game-specific Host binding is compiled into the production App.
   - The Swift worker validates runtime payloads. Retained Python compatibility tests are migration evidence, not another implementation to add to a new module.
   - Regenerate and check declared Worker command bindings with `bash Tools/generate_module_commands.sh --all` and `--check`; in CI, each shipped module's `Modules/<id>/tests/test_<id>_module_contracts.py` (`check_command_contract_codegen`) verifies its own generated command bindings on single-module PRs (DAVE THE DIVER retains [its established contract entry](../../Modules/dave_the_diver/tests/test_dave_the_diver_contract.py)), and the existing scoped Core command check validates the portable Reference Worker contract.
   - The static Host mechanisms remain shared Core internals; the mounted declared pack exercises [`TrainerGameContext`](../../Sources/Core/Host/TrainerGameContext.swift).

3. **Core-Owned Observation & Native Page Rendering (`#1112`)** `[Regression-tested]` `[Hard review rule]`
   - The declared workbench is rendered by Core. Its shared [`TrainerPackModel`](../../Sources/Core/Pack/TrainerPackModel.swift) owns observable page state; a game pack does not add a Swift model or view to the App.
   - Report current game readings and availability through the typed Worker contract. Keep editable drafts and request state in Core, independent from game-specific state.
   - Changes to shared Core models keep observation local to the consuming controls. Mark nonvisual observer tokens, counters and caches `@ObservationIgnored` where appropriate.

---

## 3. Naming, File Layout & Identifier Conventions

1. **Cross-Layer Module Naming (`module.json`, Swift, Localization)** `[Hard review rule]`
   - What is checked automatically:
     - Manifest validation rejects an `id` outside `^[a-z][a-z0-9_]{0,63}$`.
     - [`Tools/BuildSupport/Manifest.swift`](../../Tools/BuildSupport/Manifest.swift) discovers each buildable `module.json` directly under `Modules/<id>/`, with a folder name matching the manifest `id`.
     - [`Tools/validate_game_module.sh`](../../Tools/validate_game_module.sh) validates source manifests and command contracts with the native build tooling. Resource and entitlements source paths are module-relative; standalone packs declare Worker platform and a workbench, not a Swift frontend.
     - [PackBuilder](../../Tools/BuildSupport/PackBuilder.swift) puts each module manifest, declared data and resources into its pack. The compiled worker ships there as `worker/<id>-worker`, not as source files.
     - Each shipping module’s contract entry ([Hades](../../Modules/hades/tests/test_hades_module_contracts.py), [Hades II](../../Modules/hades2/tests/test_hades2_module_contracts.py), [Dead Cells](../../Modules/deadcells/tests/test_deadcells_module_contracts.py), [DAVE THE DIVER](../../Modules/dave_the_diver/tests/test_dave_the_diver_contract.py)) calls [the shared localization checks](../../tests/module_contract_helpers.py). Its English and Chinese tables must use `{ "schemaVersion": 1, "entries": { ... } }`, with the declared namespace, matching keys and matching placeholders. The runtime also reads original headerless v1 tables for compatibility; new shipping tables declare the version explicitly. [The repository localization entry](../../tests/test_localization_completeness.py) covers Core and the Reference fixture.
     - Core scopes shortcut storage and preferences by the manifest `id`. [The cross-game isolation checks](../../tests/test_cross_game_isolation.py) prevent game-specific Core imports and cross-game storage access.
     - At runtime, `TrainerLocalizationStore.registerModulePresentation` refuses a `presentationKeyPrefix` that does not end in `.` or that overlaps `host.` or another module's prefix.

     The rest of this section is a review rule.
   - [`TrainerShortcutStorage`](../../Sources/Core/Input/TrainerShortcutStore.swift) starts persisted shortcut keys with the manifest `id`. Localization keys, accessibility identifiers and operation names use `presentationKeyPrefix`. The shipped [Dead Cells manifest](../../Modules/deadcells/module.json) uses `deadcells` and `deadcells.`; do not rename existing stored keys. For a hypothetical multi-word module, `astral_ascent` and `astralAscent.` illustrate the distinction.

| Artifact | Convention | Valid Examples | Avoid |
| --- | --- | --- | --- |
| `module.json` `id` | Lowercase `snake_case` (single word where natural) | `hades`, `hades2`, `deadcells`, `astral_ascent` | Hyphens (`dead-cells`), spaces, uppercase |
| Module folder | `Modules/<id>/` with `workbench.json`, `presentation/`, `worker/` | `Modules/hades/`, `Modules/hades2/`, `Modules/deadcells/` | `Sources/deadcells/`, a SwiftUI `frontend/` |
| `presentationKeyPrefix` | `<lowerCamelCase>.` (dot-terminated, disjoint from `host.` & siblings) | `hades2.`, `deadcells.`, `astralAscent.` | `astral_ascent.`, shared prefixes |
| Localization tables | `presentation/Localization/<id>.{en,zh-CN}.json` | `deadcells.en.json`, `deadcells.zh-CN.json` | Scattered ad-hoc JSON paths |

2. **Canonical Directory & File Decomposition** `[Hard review rule]`
   - Never collapse an entire production module into one file. The page is declared, not programmed; decompose the rest across focused Worker files:
     - **Declared page (`Modules/<id>/workbench.json`)**: sections, controls, tools and session rules in the [declared workbench contract](game-pack-workbench.md). Core renders it; a production module has no Swift frontend. Use the [declared Reference pack](../../ContractFixtures/reference_pack) for synthetic presentation and lifecycle tests.
     - **Presentation (`Modules/<id>/presentation/`)**: `Localization/<id>.{en,zh-CN}.json` and `SidebarIcon.icns`, declared in `appResources`. Dead Cells keeps the same files under `data/`.
     - **File names**: use the full module prefix for canonical root and ownership files (`DaveTheDiver*`, `Hades2*`). Within a uniquely named Swift module, existing shorter internal domain types/helpers such as `DaveItem` and `worker/Live/Dave*.swift` are not pack identifiers. Keep these paths and evidence links stable; do not introduce another root naming convention.
     - **Swift worker (`Modules/<id>/worker/`)**: Keep the adapter entrypoint focused on composition. Put Save codecs, session state, and game-specific command policy in focused files. Keep runtime assets module-owned, with packaged destinations declared in the manifest. Keep game-owned tests, fixtures and helpers in `Modules/<id>/tests/`; shared and cross-game contracts stay under root `tests/`.
     - **Native code (`Modules/<id>/native/`)**: C sources declared in `nativeLibraries` and the generated `SupportedBuildIdentity.h`. The build places each library at `native/<filename>` in the pack.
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
| Wire JSONL commands | `snake_case` (Core Save `core.save.*`) | `pack_set_desired`, `pack_action`, `save_editor_open` | `camelCase` command names |
| `UserDefaults` keys | `<id>.<key>` (`<key>` segment `camelCase` or dot-grouped `camelCase`) | `hades.shortcut.decreaseGameSpeed`, `hades2.shortcut.action.decreaseGameSpeed`, `deadcells.shortcut.increaseGameSpeed` | Unprefixed keys, a different presentation prefix (e.g. `astralAscent.` for `astral_ascent`), or `snake_case` `<key>` segments |

4. **Localization Key Namespaces & Shared Copy** `[Hard review rule]`
   - Group keys strictly under standard namespaces inside `<prefix>`: `.section.*`, `.vital.*`, `.metric.*`, `.stat.*`, `.feature.*`, `.shortcut.*`, `.status.*`, `.manage.*`, `.profile.*`, `.diagnostics.*`, `.saveEditor.*`, `.workbench.*`, `.error.*`, `.warning.*`.
   - Reuse `host.*` keys wherever Core already provides the wording rather than duplicating them under `<prefix>`.
   - Follow player-facing copy, punctuation, and jargon bans defined in [`hard-ui-specification.md` §3](hard-ui-specification.md#3-workbench-information-architecture-copy--player-facing-naming).

5. **Single-Folder Checkout, Staging & Layout Validation** `[CI-enforced]`
   - Follow §13. Declare `buildRequirements.swiftWorker: true` and the module’s `commands.json`. A shipping manifest has no Python adapter, backend source directory or Python Save provider. The Swift worker owns its Save provider.
   - A standalone source pack does not have a `frontend` declaration. Its Worker platform belongs to `buildRequirements.minimumMacOS` (default 26.0) and `buildRequirements.architectures` (empty or omitted means the build host). Pack building, manifest emission, source verification and Worker development use the same platform declaration. A pure pack cannot be selected as a bundled single-game App.
   - Map every packaged file with `appResources.source` and `appResources.destination`. Sources are relative to the module, except that `@supportedBuild/` resolves within `supportedBuild.referenceDirectory`. Entitlements and native-library sources are module-relative as well. Each `buildRequirements.luaScripts` entry must match a declared **destination**, not a checkout path. For example, Hades maps `runtime/hades.lua` to `backend/runtime.lua`; Hades II maps the same module-relative source name to `backend/runtime/hades.lua`. Neither destination implies a Python package.
   - Treat packaged destinations and native library filenames as manifest-owned compatibility identities, not names to derive from Swift types. Preserve the Hades and Hades II resources at their declared `backend/runtime.lua` / `backend/runtime/hades.lua` and applicable `backend/symbols.json` destinations. The native mailbox currently ships as `libMGTHadesCommandMailbox.dylib` (Hades), `libMGTDeadCellsCommandMailbox.dylib` (Dead Cells), or `libMGTCommandMailbox.dylib` (Hades II and DAVE THE DIVER) in each module's own `native/` directory. Preserve these names and byte-identical unchanged library payloads across pack replacement; do not force a game restart merely to regularize filenames. The manifest, not this documentation, is the machine-readable owner of the exact paths.
   - The Reference packages both its sidebar icon and declared `commands.json` resource. A declarative command resource needed for Host admission is product data, not a Python adapter or a second runtime command implementation.
   - A pack holds its manifest `pack.json`, the compiled Worker, the native libraries and the resources at their declared destinations. The packager reads each declared source from the checkout. The worker receives the verified pack folder and resolves the packaged destination. No Python layout marker is needed. The Core-only App contains no game Worker or frontend.
   - Build a game with `build-pack` and check it with `verify-pack` ([Try a pack](game-pack-workbench.md#try-a-pack)). In Git checkouts stage added and removed inputs before a local build. The `product-selection` and `stage-runtime` commands belong to the App build: they serve the Core App and refuse a standalone pack.

---

## 4. Manifest (`module.json`), `Info.plist`, Build & Packaging Invariants

1. **Single Owner per Version, Identity & Build Image (`app.json`, `Info.plist`, `module.json`)** `[CI-enforced]`
   - **Product version** (`CFBundleShortVersionString` / `CFBundleVersion`): lives ONLY in [`Info.plist`](../../Info.plist) and changes ONLY in release PRs (`AGENTS.md`).
   - **Pack version**: `packVersion` (`MAJOR.MINOR.PATCH`) in the game's `module.json` is the version its Worker reports; it is independent of the product version.
   - **Product manifest**: product name, bundle ID, minimum macOS, host architectures, and an empty bundled `modules` array live in [`app.json`](../../app.json).
   - **Supported game build**: exact verified game build identity lives ONLY under `supportedBuild` in the module's `module.json` (`architecture`, `uuid`, `originalExecutableSHA256`, `referenceDirectory`, optional `nativeUUIDHeader`, `steamBuildID` whenever `steamAppId` is declared, and **exactly one** of `bundleVersion`, `contentBuildInfo`, or `buildVersion` — use `buildVersion` for non-Steam builds, matching [`Tools/supported_build.py`](../../Tools/supported_build.py)).
   - Never hardcode or duplicate versions, build IDs, UUIDs, or SHA-256 hashes in Python/Swift code, workflows, or docs — read them from their owner.
   - Use the module's supported-build identity and the existing Swift Direct boundary; do not duplicate the build identity in module code.

2. **Manifest Blocks & Packaged Resources (`Tools/BuildSupport/ModuleManifestContract.swift`)** `[CI-enforced]`
   - Validate all manifests with `bash Tools/validate_game_module.sh --all` and `python3 Tools/supported_build.py`.
   - Required blocks: `targetApplication` (`processName` plus at least one of `bundleIdentifier` or `executablePathSuffix`) and `commandContract`.
   - Declare capabilities as applicable: `steamAppId`, `supportedBuild`, `nativeLibraries`, `saveManagement`, `buildRequirements` and `appResources` (including `SidebarIcon.icns`). The signed Core App build requires full Xcode including the asset compiler. Development toolchains are build prerequisites only, not runtime requirements.
   - Use [`TrainerModuleResources.swift`](../../Sources/Core/Host/TrainerModuleResources.swift) for Host-side module resources, with the manifest destination as the lookup key.

3. **Architecture Separation & Atomic `.app` Publication (`#938`)** `[Hard review rule]`
   - Host architecture is governed by `app.json`; each Worker floor/architecture belongs in the module's `buildRequirements`, and target game architecture and injected library identity remain in the verified supported-build/native-library declarations.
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

2. **Declarative Cheat Catalog (`workbench.json`)** `[Regression-tested]` `[Hard review rule]`
   - Declare standard toggles, value multipliers, locks, and one-shot triggers in the pack's [declared workbench contract](game-pack-workbench.md). Core renders the catalog, search and feature shortcuts; game-specific selectors and observed values use the same typed action/receipt contract.
   - Derive the rendered groups and action IDs from that declaration. Keep unimplemented ideas in issues.
   - Check coverage independently against the runtime preference fields and actual Worker receipts, accounting for native field names. Verify the mounted [pack journey](../../tests/test_pack_root_resolution_macos.py), including registered shortcuts, search results, missing choices and changes of run.
   - **Contract Validation & ID Migration**: Keep generated actions in `commands.json`; validate declared workbench actions against the module's command contract. Record released shortcut migrations in `workbench.json` under `shortcuts.aliases` and `shortcuts.retired`. A canonical persisted key wins over a legacy alias.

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

1. **Unknown Outcomes Preserve Availability Without Blind Replay (`#1038`, `#1046`, `#2285`, Guarantee 1)** `[Hard review rule]`
   - Keep outcome, admission and transport availability separate. Distinguish definite non-submission or refusal, confirmed outcome, genuinely unresolved submitted mutation, a refusal referring to an earlier action, and failed observation/communication. A failed read does not open a new mutation record. A confirmed outcome with a failed transport acknowledgement does not become a new unknown write.
   - Preserve the original outstanding action identity and evidence across Worker and App replacement. Never assign an earlier outcome to the ID of the request reporting it, or blindly replay the action. Reconcile using authoritative evidence of that original action; a healthy later read alone is not proof. For exact retained receipts (`#1647`), a module opts in with `recoversLostOutcomes`, filters definite receipts with `MGT_MAILBOX_RETAINS_RECEIPT`, and implements [`RuntimeRecoveryJournal.recoverOutcome`](../../Sources/Backend/Mailbox/RetainedReceiptRecovery.swift). Preserve the same process lifetime, mailbox lease generation and sequence journaled before submission, and exact request ID bytes. Register a kept receipt only where it settles the action's actual effect.
   - Preserve read-only status/snapshot inspection, diagnostics, independently safe offline operations and unaffected live controls. Admit each operation according to its actual owner, verified build, affected state and available transport; only deny it where these prerequisites fail. An unavailable shared route may genuinely block more than one operation. Do not present stale or unavailable observations as current, or erase unresolved evidence just to reconnect.
   - Worker or App replacement does not establish a new game lifetime. Genuine target replacement retires stale authority, never authorizes replay. Reapply only durable settings (toggles, locks, time scale) when verified ready and independently admissible ([`TrainerConnectionPolicy.swift`](../../Sources/Core/Host/TrainerConnectionPolicy.swift)); DAVE THE DIVER's numeric value locks remain scoped to the same loaded save (§6.9).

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
   - Declare `requiresTrustedTarget`, `supportsOfflineIntent` and `requiresTargetOwnership` in the module’s `commands.json` (offline intent still needs target ownership) and send it with [`TrainerBackendSession.send(_:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift). A control, its shortcut and its search result read [`TrainerBackendStatus.admissionIssue(for:connected:)`](../../Sources/Core/Runtime/TrainerBackendSession.swift) for the same reason, then add the module's own request lane and game readiness. A module that keeps controls off request churn stores `TrainerBackendStatus.admission` (`TrainerBackendAdmission`) and asks it `issue(for:connected:)`, as Hades II does; never copy ownership, trust or protocol flags into a module type. Trusted-target admission is not by itself evidence that a request mutates the game, or that an unrelated unresolved action invalidates this command; use the shared outcome and availability contract (§6.1).
   - Classify every command that only observes as `pureObservation: true` according to its actual implementation, not its name. Declare the applicable passive observation and local-release routes in each live-capable pack; see the [required declaration and admission contract](game-pack-workbench.md#connect-and-stay-current). Retain the original, verified ownership and durable-intent rules; pure observation does not mean unconditionally admitted.

8. **Idle Refresh & State Ownership (`#1186`, `#1187`, `#1189`)** `[Hard review rule]`
   - A connected, idle module sends no periodic status requests. User-requested refreshes and relevant game lifecycle changes update visible state without redundant requests or older observations replacing newer ones.
   - Check availability against the state each control actually needs. Save-owned resources remain usable where available without a live combat actor. Active-run and scene controls follow the current owner and discard stale observations on transitions.

9. **Disconnect, Disable All & Reconnect (owner decisions, `#2119`, `#2285`)** `[Hard review rule]`
   - **Disconnect button (the game keeps running):** always release the local session. Turn off active toggles, locks, multipliers and game speed where game-side cleanup is admissible; keep the player's desired settings within their documented lifetime. Do not claim that effects were removed if cleanup could not be confirmed. Applicable local fallback commands are required by the declaration contract (§6.7); they must not depend on a usable native route.
   - **Disable All:** clear future and durable enable intent even when live cleanup cannot run. Attempt only admissible game-side cleanup; distinguish cleared intent, confirmed removal and effects that remain unconfirmed. Neither action resubmits an unresolved mutation.
   - **Game closed (the process exits):** keep the player's desired settings as they were.
   - **Next connect, in both cases:** reapply the kept settings automatically, including locks and game speed, once runtime readiness is verified (§6.1, guarantee 1). The player does not switch them on again, except where their intent was cleared (for example, Disable All) or the documented owner lifetime ended.
   - **Exception, DAVE THE DIVER's numeric value locks (owner decision, Dec 26, 2026):** they come back only while the same save stays loaded in the same game process, as after Disconnect and Connect. Closing the game, returning to the title screen or loading another save ends them, and the player locks values again. After a restart the trainer cannot tell which save is loaded, so a returning lock could overwrite another save's progress. DAVE's switches, money and item gain, and game speed follow the rule above. A locked damage multiplier is a numeric value lock and ends with the others. See [native-direct.md](../../Modules/dave_the_diver/evidence/native-direct.md).
   - An explicit Disconnect still suppresses automatic reconnection for that game lifetime ([`TrainerConnectionPolicy.swift`](../../Sources/Core/Host/TrainerConnectionPolicy.swift)), so the reapply happens when the player connects again or the game restarts.
   - While disconnected the module shows the detached state: live values cleared to `—`, desired settings kept, and no control shown as active without a fresh observation (§6.2).
   - Quitting the App always releases the local session. Its cleanup follows the game's contract: the quit path resets effects where admissible, and in Hades I, Hades II and DAVE THE DIVER it also clears desired settings. Report unconfirmed game-side cleanup truthfully.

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
   - The [macOS mailbox fixture](../../tests/test_mailbox_rendezvous_macos.py) checks the shared [native mailbox](../../Native/CommandMailbox/) with an owned synthetic target, not a real game.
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
   - Whenever a module includes Game Speed (`decreaseGameSpeed` / `increaseGameSpeed`), register them in `dedicated:` with fixed chords **`⌃⌥−`** (`keyCode: 27`, `keyLabel: "−"`) and **`⌃⌥+`** (`keyCode: 24`, `keyLabel: "+"`) alongside `.disableAll` (`⌃⌥⌫`), as [`TrainerPackShortcuts.swift`](../../Sources/Core/Pack/TrainerPackShortcuts.swift) does for every declared pack.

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
   - A pack's page is verified by headless tests of what its Worker reports for `workbench.json`, by the mounted journey in `Modules/<id>/tests/pack_parity/` ([how it runs](../../tests/fixtures/swift/pack_parity/README.md)) and by live rendered-App acceptance by the owner.

4. **Required Checks & Per-Game CI Workflow** `[CI-enforced]` `[Hard review rule]`
   - For static and contract verification, run `bash Tools/validate_game_module.sh --all`, `python3 Tools/supported_build.py` and `python3 Tools/python_static_checks.py`, for active build/test tooling and remaining migration fixtures. CI verifies generated Swift bindings through the parity test in §2.2.
   - Build & runtime lanes: `bash Tools/run_linux_checks.sh [--scope core|<id>]`, `./build.sh --typecheck` and `./build.sh` for the Core App, `bash Tools/build_swift_worker.sh <id> --typecheck` and the [pack builder](game-pack-workbench.md#try-a-pack) for a game, and `bash Tools/run_macos_checks.sh [--scope core|<id>]`. `Tools/ci_scope.sh` scopes ordinary PRs and main pushes to the tested Git range. A module-only change selects its own tests and independent pack when its build inputs change. Core App-only inputs select Core tests and the Core App; shared Worker build inputs select the affected compatibility checks and all packs, not the Core App. Shared inputs that affect both products, or inputs whose ownership cannot be established, retain broad verification. Manual and full-ci runs retain full coverage. macOS Swift tests cache compiled artifacts per scope.
   - Follow the [review and merge guidance](../../AGENTS.md#verify-and-merge) and verify required checks on the exact head. Record any unverified real-game or real-App steps separately.

5. **Run the numeric checks for the edited scope.**
   - Run `bash Tools/generate_module_commands.sh --check --scope <id|core|all>` without building the App. The portable contract runner also passes `--require-portable-numeric --portable-plan <scheduled Linux entrypoints>` for each selected scope: a changed module selects that module even when absent from `app.json`; Core checks Reference separately. The scoped pass rejects missing classifications, mismatched pairs, invalid bounds or steps, and stale generated Host bindings. `python3 tests/test_numeric_contract_gate.py` demonstrates the numeric scope and rejection paths in synthetic repositories without running hosted CI. The CI router’s module and Core scope selection is tested in `tests/test_ci_scope.py`.
   - Set `commandContract.portableNumericTest` to the filename of an existing portable test in the same module scope (Core's `tests/` for Reference). The Linux runner requires it for generated numeric controls and verifies that every declared test is tracked and selected for Linux. Hand-built catalogs also register their scoped fixture. If it is missing, CI checks parsed references to the shared percent, number-field, time-warp and metric-card types, including in a first unbundled module. Comments and labels do not count. Bespoke UI outside these shared types still needs independent inventory review. A genuinely numeric-free module declares `"portableNumericTest": null`; it needs no portable numeric test. Omitting the classification entirely fails the scoped gate.
   - A standalone pack generates Worker bindings directly; there is no frontend binding or source inventory to maintain. A declared workbench still names its tracked Linux-selectable `portableNumericTest`, including when generic commands leave no generated numeric value rows. Its fixture checks actual declared field domains, precision, encoded readback and admission. A pack without a workbench or numeric command controls may explicitly declare a null portable test. The native mounted journey remains independent Mac evidence.
   - Register required native numeric coverage in a tracked macOS or dual-platform test by appending the journey and completion marker to its header (`# mgt-test: macos journey marker` or `# mgt-test: both journey marker`). The portable gate checks selection in every tested scope. For each registered test, the macOS runner requires a successful test exit, a successful watchdog line for the named journey with its exact completion marker verified in that same fixture child's captured output. Registration, an empty test or a completion line alone is not evidence.
   - Stage the scoped behavior tests so the normal runners discover them. In the PR, report which portable and macOS model checks ran, the exact encoded values, native versus 0%, and any macOS or effective-property checks not run. For a custom editor, compare the independently enumerated editable settings/rows with the Host definitions, tested inputs and encoded or stored values. Include actual Worker/Save readback, not just display labels. Cover percent and factor edits at 150%, rejection of a 150% whole-factor edit, native versus 0%, and a normal count. Include paired toggles, untouched values and no-write paths as applicable. A passing static check does not verify effective game behavior.
   - The three `test_<id>_workbench_percent.py` fixtures compare the compiled Host catalog to declared percentages and independently classified counts, time, rates and native probabilities. Hades I and Dead Cells also enumerate the real Worker preference keys; Hades II compares the generated feature bindings to the Worker defaults and tests the stat-lock encoding. Missing fields on either side fail by ID. Dead Cells separately compares all 36 Workshop metadata rows and the full Save settings inventory, including both Assist domains. For new hand-built editors outside those catalogs, add an equivalent scoped fixture; an existing fixture's pass is not evidence for an unlisted editor.

---

## 12. Reference Scope for New Modules

For a declared pack, Core (`Sources/Core/`) owns the native presentation and interaction, including admission, drafts, search, shortcuts, and management windows. The pack declares controls, localization, commands, and capabilities; its Worker owns game rules, observed state, availability, and save adapters. Shared Worker mechanisms ([`Sources/Backend/`](../../Sources/Backend)) are compiled into each pack's own Worker, not loaded as a separately versioned shared runtime. Reuse [`WorkerAdapter`](../../Sources/Backend/WorkerAdapter.swift), [`ProfileCommands`](../../Sources/Backend/State/ProfileCommands.swift), and the [shared Save service](swift-save-worker.md) as applicable. Prefer the existing contract; if a shared capability is missing, coordinate and test the smallest game-agnostic addition first. Do not add game-specific Core branches, module-owned Host SwiftUI, conditions or an expression language to pack declarations.

The following table identifies the shared Core implementation owners. A declared pack uses the equivalent Core behavior through its workbench, Worker reports, and command contract; do not reimplement the Host side in the pack:

| Need | Use | Rule |
| --- | --- | --- |
| Send a command with the right timeout, trust and ownership | Declare the timeout and admission flags in the module’s `commands.json`; send with `TrainerBackendSession.send(_:connected:)` | [§2.2](#2-architecture-module-boundaries--core-purity), [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Say whether a control, its shortcut and its search result can run now, and why not | `TrainerBackendStatus.admissionIssue(for:connected:)`; store `TrainerBackendAdmission` to keep controls off request churn | [§6.7](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
| Handle a lost reply or timeout | Use the shared outcome and availability contract: preserve the original evidence, admit unaffected operations, and never blindly replay the unresolved mutation | [§6.1](#6-target-identity-connection-modes-stale-replies--unknown-outcomes) |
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
| Run commands on the game's main thread | `Native/CommandMailbox/` and the owned-target mailbox fixture | [§8.3](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |
| Direct first-connection injection into a running game | Core Direct under `Sources/Backend/Direct/`: `RosettaDirectBootstrap` (`x86_64`/Rosetta) or `Arm64MachBootstrap` (`arm64`), wrapped by a thin `<Game>Direct.swift` | [§8.4](#8-wire-protocol-command-contracts-sidecars--recovery-journal) |

When another game needs a mechanism, share it at its owner: Host behavior in Core, Worker behavior in `Sources/Backend/`. Game meaning (commands, names, rules, and save fields) stays in the module.

[Reference Grade #1232](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1232) records the Hades I / II cleanup and verification evidence. Follow the [UI specification](hard-ui-specification.md) and its verification matrix for changes to player-facing controls.

---

## 13. New Module End-to-End Checklist

Applies to new standalone game packs and to adding a new capability type to an existing pack. **Prove one complete vertical player journey first, then expand by semantic difference; verify every distinct behavioral semantic with a near-neighbor counterexample that would falsify a broken implementation.** A green build, an enabled toggle, or a successful command receipt is not proof of actual in-game effect.

### 13.1 Existing Owners & Sources of Truth

| Question | Single Owner & Reference |
| --- | --- |
| What players need and whether it conflicts with existing semantics | Product owner; [AGENTS.md](../../AGENTS.md), decisions in open/closed issues, [§1](#1-product--safety-philosophy-owner-decisions) |
| Target build, effect semantics, state ownership, native settlement, save format | Pack; [§4](#4-manifest-modulejson-infoplist-build--packaging-invariants)–[§10](#10-persistence-schema-evolution--core-save-transactions), [Supported-build runbook](supported-game-build-update.md), module `evidence/` |
| Shared components, declared workbench, drafts, search, shortcuts, feedback, admission | Core; [Hard UI](hard-ui-specification.md), [Pack Workbench](game-pack-workbench.md), [§6](#6-target-identity-connection-modes-stale-replies--unknown-outcomes), [§8](#8-wire-protocol-command-contracts-sidecars--recovery-journal)–[§10](#10-persistence-schema-evolution--core-save-transactions) |
| Shared Worker/Save/Pack transactions, build tooling, and release | Shared mechanism owner; [Save contract](swift-save-worker.md), [§11](#11-test-harness--ci-tribal-knowledge)–[§12](#12-reference-scope-for-new-modules), [README](../../README.md#build), [Release checklist](release-checklist.md) |

Keep game-domain behavior in the owning pack; Core never imports or names game-specific mechanics. Use shipped games as behavioral references rather than templates to clone. Use existing shared mechanisms directly, and extract a new shared mechanism to Core or `Sources/Backend/` as soon as a second game needs it. When a spec conflicts with a newer product decision or verified game fact, mark the conflict and update the single source of truth once. Unmerged implementations do not establish standards; an explicit owner-approved target, such as [#2279](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2279), guides new work even while its rollout is pending.

### 13.2 Four-Step Delivery Flow

| Stage | Owner / Inputs | Minimum Work & Output | Exit Criteria |
| --- | --- | --- | --- |
| 1. Define outcomes & gather evidence | Pack lead / user goal, installed game, current `main` | Track delivery in one issue. Audit merged and unmerged PRs, local branches, and handoff patches; record base SHA, game build/channel, inherited facts, and open hypotheses. Fill initial semantic feature cards (§13.3). | Player-visible outcomes and explicit non-goals are clear; escalate to the owner only on ambiguities that change product behavior. |
| 2. Prove one vertical journey | Pack author (Core owner fixes only real shared gaps) / feature cards | Scaffold an independent pack from `ContractFixtures/reference_pack/` and run the most discriminating first action plus its counterexample through real Core -> real Worker. Observe actual game effect when authorized; otherwise label fixture stand-ins. Offline editors verify real file transactions directly. | End-to-end production path distinguishes intent, receipt, and observed effect. Fix any shared Core gap exposed by the first journey before adding more controls. |
| 3. Expand by semantic difference & review | Capability owners, reviewer / working first journey | Reuse verified mechanisms; add a new case only when target object, settlement, numeric type, lifetime, or entry point differs. Verify per §13.4 through real consumers; review against the counterexamples most likely to produce false greens. | Planned capabilities are implemented with explicit evidence boundaries and in-scope defects resolved. |
| 4. Integrate, verify & stop | Single integration owner / reviewed candidate | Build, verify, and mount the real pack, run applicable scoped checks, and pass required checks on the exact head per [AGENTS.md](../../AGENTS.md#verify-and-merge). Record exact artifacts, verified actions, and remaining live-game items. Release follows the release checklist separately. | Software delivery stops cleanly with an explicit handoff of any unverified live-game or release steps. Never cite another build or candidate as evidence. |

**Parallel & Branch Discipline:** Multiple experiments may run independently, but each pack delivery has one integration owner and one final integration head. Start from current `main`; account for intervening changes when they affect a capability or its evidence. Resolve common Core/Worker/Save gaps at their shared owner rather than adding per-pack workarounds. When closing a superseded PR, record what was incorporated or abandoned. Remove temporary branches and worktrees once their useful evidence is preserved and no active work needs them.

### 13.3 Semantic Feature Cards & Falsification Counterexamples

Record one compact row per distinct behavioral semantic in the tracking issue or `Modules/<id>/evidence/` (linking existing facts rather than adding parallel config schemas or meta-governance frameworks):

| Feature / Stable ID | Player Action -> Observed Result; Not Equivalent To | Actual Owner, Invalidation Boundary & Offline Semantics | Evidence / Counterexample & Unverified Scope |
| --- | --- | --- | --- |
| Example: non-consuming currency | Spending below max completes without deducting balance while natural gains still add; not freezing balance or refilling to max | Active game resource owner; drop stale observation on save switch; restore intent only per feature contract | Spend + same-action game outcome, natural gain, and spend after disabling. Record build, candidate SHA, verified and unverified scope. |

Select the applicable semantic class and verify its near-neighbor counterexample:

| Semantic Class | Decide First & Near-Neighbor Counterexample |
| --- | --- |
| Read-only / instant numeric edit | Separate live observation, saved setting, and suggested value; missing reading is unavailable (`—`), never `0`. Declare unit, encoding, bounds, precision, and unchanged-no-write. Bind edits to the observed target/save instance. |
| Durable preference / sustained toggle | Offline saved intent is not active in-game effect. Define ready, disconnect, quit, and owner-replacement rules explicitly; never fake completion. |
| Fixed-value lock | Define locked owner/value, lifetime, and whether saved intent restores across reconnect or save switch. Follow the unified metric-card lock and unobserved pre-entry/pre-arming target in [#2279](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2279): writable metric cards get one genuine lock or linked feature lock, read-only telemetry stays read-only, and reset is secondary. Allow local pre-entry and lock pre-arming before observation unless the declared control or session trust disallows it. Consume the staged intent once for an admissible current owner; display gray for idle, orange for waiting, and purple only for confirmed effect. Editability alone is not proof that a lock works. |
| Non-consuming / penalty prevention | Prefer native hooks and debit interception when they directly preserve the intended game behavior; do not substitute pre-funding, replenishment, or refunds for a non-consuming effect. Verify that the original action still succeeds without deducting, normal gains still apply, and unrelated capacities remain untouched. Where life protection is promised, distinguish preventing loss from restoring health afterward. Native maintenance for an explicit fixed-value lock or periodic effect is a separate contract. |
| Multiplier / continuous rate | Distinguish additive delta vs. multiplicative factor; prevent self-compounding on repeated ticks; restore baseline on disable. For a held step action, verify two steps against effective readback at the appropriate precision and stop when effect confirmation is missing; independent offline clicks may still save supported intent. |
| One-shot / multi-target action | Target object, settlement, and receipt are distinct facts; selection/preview/confirm is not execution. Action for target A must never land on B; verify cancellation or partial writes where applicable. |

All entries for the same capability (Values cards, Quick Controls, shortcuts, workbench search) share one control/action semantic and one admission gate without double-executing a single user action. Follow [AGENTS Guarantee 1](../../AGENTS.md#keep-these-guarantees) and [§6.1 / §6.9](#6-target-identity-connection-modes-stale-replies--unknown-outcomes): never blindly replay an unresolved mutation, preserve the original action identity and evidence, and keep independently admissible operations and local release available. Do not mistake saved intent, local release or a later observation for confirmed removal or settlement.

### 13.4 Build & Verification: Run Checks That Separate Bugs

Create `Modules/<id>/` from [`ContractFixtures/reference_pack/`](../../ContractFixtures/reference_pack). Declare stable module/control/action IDs, unique localization prefix, `packVersion`, Worker build requirements, commands, resources, and capabilities in `module.json`, `commands.json`, and `workbench.json`, with complete bilingual tables and a sidebar icon. Apply §6.7's pure-observation and local-release declaration contract before the first mount. Real games declare verified `supportedBuild` identity and native libraries (§4); declare `residentResources`, `recoversLostOutcomes`, and `quitResetSettingsPaths` only with matching evidence (§6, §8). Do not add module-owned SwiftUI frontends, Core `app.json` entries, hardcoded player-facing UI text instead of localization keys, or game-specific shortcut aliases in Core. Legacy `reference_module` stays an internal narrow fixture only.

Stage new source/fixture files before building so Git-indexed discovery includes them. Use the prerequisites and toolchain in the [README](../../README.md#build), and reuse matching Core artifacts when Core inputs are unchanged:

```sh
./build.sh  # when a matching Core artifact is absent (requires full Xcode)
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir "Modules/<id>" --output "/tmp/<id>.mgtpack"
"$tool" verify-pack "/tmp/<id>.mgtpack"
```

**Choose counterexamples by change type rather than full Cartesian matrices.** Exercise the real consumer path against an independent oracle (game script/log, on-disk file, prior artifact, or live product behavior) rather than regenerating a second copy of the same declared table:

| Change Area | Required Verification & Counterexamples |
| --- | --- |
| Connection, readiness & lifecycle events | Normal launch -> attach -> first real action; where applicable, verify menu-to-run and mid-run attach. Test loading, owner changes and recovery from a missed readiness signal according to the verified game's lifecycle. Zero periodic status requests from a connected idle Host (§6.8); prefer native hooks/events where they improve correctness or cost, without prohibiting necessary in-game maintenance or command pumping. |
| Readback, numeric values & toggles | Start from non-full / non-default values; verify readback, natural change, and post-disable behavior while confirming the underlying game action still succeeds. Test `0`, precision boundaries, and unchanged no-write where applicable. |
| Sustained features, owner switch & unknown outcomes | Verify same-owner restore vs. owner replacement from distinct initial values, and no stale-owner write. Reuse the shared §6.1/§6.9 Core/Worker regression: one unresolved mutation, repeated reads, independent work, Disable All and local release, same-lifetime Worker/App replacement, and genuine target replacement. Assert one original submission and identity, no new unknown for an interrupted pure observation or definitely not-sent operation, truthful cleanup and settlement, and availability of unaffected work. Reuse the existing pack-validator rejection cases for missing or unsafe applicable routes and the actual Core/Worker fault-injection witness for passive reads and local release. Verify both settled and genuinely unresolved outcomes, including retained evidence where supported. Add pack-specific cases only for differing owners, effects or routes. |
| Input, pickers, shortcuts & UI parity | Real Core handles default -> edit -> action and repeated triggers on the same target. Test the #2279 pre-entry/pre-arming target without bypassing admission or claiming an active effect before confirmation, and preserve legal independent offline clicks; automatic held speed steps require a current effective receipt. Check metric-card lock accessories and bilingual/narrow layouts for new control shapes. |
| Persisted formats, Save ownership & upgrades | Verify actual on-disk transaction results, independent readback, and migration where a persisted format changes; refuse unsupported newer or unreadable schemas without overwriting, per §10. Where readings and edits belong to a loaded save, require its confirmed identity, retire stale drafts/locks as specified, and test same-save versus different-save behavior. Separately, preserve the pack-version hold and accessible Save Management after an unknown save-write outcome according to the existing Pack/Save contract. Exercise read-after-load, quit and recovery-copy handling where the changed path uses them. |
| Shared Core / protocol / install / update | Mount one or more real packaged representatives to verify coexistence and isolation; shared protocol changes use the existing all-pack path. |

For a **new pack's first integration**, run the existing [pack manifest](../../tests/test_pack_manifest_contract.py), [pack runtime/lifecycle](../../tests/test_pack_root_resolution_macos.py), and mounted parity owner fixtures to verify hold/pin, compatible replacement, rejection/rollback, cross-pack isolation, §11 numeric checks, and the shared Save contract where applicable. Run the cheapest scoped checks first (`bash Tools/run_linux_checks.sh --scope <scope>`, `bash Tools/run_macos_checks.sh --scope <scope>`, and mounted Worker acceptance), then run required CI once on the reviewed, stable head. Do not use repeated CI retries for exploration, skip required checks, or introduce a second build/CI path.

### 13.5 Handoff, Evidence Layers & Rule Feedback

Every artifact handoff uses one complete identity line (record only applicable fields if no pack or Core artifact has been built yet): `base/head (plus replayable patch or tree digest if dirty) | game build/channel & environment | Core version | Pack SHA-256 | verified actions/evidence & remaining unverified items with owner`. A matching ZIP filename, version number, or `HEAD` alone never identifies a dirty-tree artifact.

| Evidence Layer | Proves Only |
| --- | --- |
| Source / target binary evidence | Mechanism, symbol/hook offsets, and ownership boundaries have static basis. |
| Portable / native fixture | Behavior under stated stand-in and counterexample conditions; not live commercial game behavior. |
| Real Core / Worker / signed Pack build, verify & mount | Production packaging and Core<->Worker interaction path; scripted targets are not the live game. |
| Live game | Specific player actions and observed outcomes on that exact artifact + game build (connecting, receiving a toggle receipt, or observing already-full HP does not prove all features work); verify save reload when persistence matters. |
| Release | Actual published download/install artifact per the release checklist; CI ZIPs are not releases. |

Merging does not require full commercial live-game acceptance when hardware or owner testing is deferred; finish independent software work cleanly without shrinking scope, and record exact pending live-game actions and artifacts for follow-up. Stop exploration that no longer advances player outcomes or has been falsified by evidence.

Feed lessons back only where they prevent recurrence: unfollowed existing rules -> harden the real consumer, Core type, `verify-pack` check, or `reference_pack` example; repeated cross-game misjudgments -> add one behavior contract and discriminating fixture at the shared owner; new game facts -> module `evidence/`; new product decisions -> the single owning spec. Retire redundant checks whose meaningful behavior remains covered at its owner.
