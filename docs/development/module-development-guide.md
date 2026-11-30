# Universal Game Module Development Guide

This guide defines the architecture, naming conventions, backend/frontend contracts, Core reuse catalog, and verification gates for every MacGamingTrainer game module. Start new modules from [`ContractFixtures/reference_module/`](../../ContractFixtures/reference_module) and validate every contract automatically through the repository checks.

## 1. Architecture & Platform Boundaries

MacGamingTrainer is a single host platform with isolated per-game modules:

- **Host App & Swift Core (`Sources/Core/**`, `Sources/App.swift`)**: Owns window chrome, sidebar sections, workbench search UI, operation feedback overlays, global hotkeys chrome, Save Management shell, Generic Save Editor UI, diagnostics/profile sheets, localization switching, and backend subprocess supervision.
- **Shared Python Core (`Backend/core/**`)**: Owns the JSONL host protocol (`HOST_PROTOCOL_VERSION`), adapter lifecycle (`GameAdapter`, `GameAdapterContext`), atomic Save transactions (`CoreSaveService`), Generic Save Editor (`SaveEditorSpec`, `CatalogSaveWorkspace`, `SaveEditorWorkspaceRegistry`), Mach-O UUID inspection, Steam installation discovery, diagnostics reporting, and bounded subprocess probes.
- **Game Modules (`Backend/games/<id>/` and `Sources/<Game>/`)**: Own game-specific memory/save semantics, offsets, codecs, catalogs, native libraries, resident Lua scripts, commands, game UI panels, and game-owned localization tables.

### Strict Isolation Rules

- `Sources/Core` **never** imports any game module or contains game terminology (enforced by `Tools/product_support.py` and `tests/test_module_contract_round13.py`).
- Game modules **never** import each other. Cross-game shared mechanisms belong in `Sources/Core` or `Backend/core` only after two modules genuinely share the mechanism.
- Game Swift files `import TrainerCore` and use only its `package` API.

### Hard Rules Mapped to Core Mechanisms

| Hard Rule | Core Enforcement Owner | Module Responsibility |
| --- | --- | --- |
| 1. Tests never touch real saves or user data | Test runners isolate `HOME`/`TMPDIR`; `GameAdapterContext` scopes paths via `home` | Never hardcode real user home or real save paths in code or tests |
| 2. Unknown outcomes are never replayed | `TrainerBackendSession` locks target trust until process restart (`requiresTargetRestart`) | Pass accurate `requiresTrustedTarget(connected:)` via generated `<Game>Command`; declare `.process`/`.lifetime`/`.independent` in `backendPayloadTarget` |
| 3. Persisted-format changes migrate safely | Persisted JSON stores carry `schemaVersion` | Reject newer versions; migrate sequentially from previous versions with tests |
| 4. Supported-build identity comes from `module.json` | `Tools/supported_build.py` + `@supportedBuild/` resources + generated `SupportedBuildIdentity.h` | Bind offsets/symbols/injected code only to the exact verified image; fail closed on mismatch |
| 5. Save writes are recoverable | `CoreSaveService` + `CatalogSaveWorkspace` + `TrainerStructuredSaveEditorClient` | Provide `SaveManagementSpec` / `StructuredSaveCodec` / `SaveEditorSpec`; never add a raw-byte save overwrite API |
| 6. Desired is not observed | `TrainerHostModel` separates commands from payload observation (`applyBackendPayload`) | Update UI toggle/metric state only from backend replies, never locally on tap |

### Connection Lifecycle Modes (`TrainerHostConnectionMode`)

Every `TrainerHostModel` declares `connectionMode` (default `.attachable`) and optional `primaryConnectionAction` (default `nil`):

| Mode / Override | Auto-Reconnect & Exit Refresh | Sidebar Card Behavior (`TrainerConnectionStatusCard`) | Typical Use Case |
| --- | --- | --- | --- |
| `.attachable` | Auto-recovers backend and performs one-shot launch connect when `targetJustLaunched` | Shows Launch / Connect / Disconnect (`onLaunch` when stopped if supplied) | Process-attaching trainers (e.g. LLDB/injection) |
| `.launchOwned` | Recovers backend and refreshes after exit, **never** auto-attaches on launch | Uses `primaryConnectionAction` or standard Connect/Disconnect when enabled | External helper / custom launch handshake |
| `.offlineOnly` | Suppresses both auto-recovery restart and auto-attach (`TrainerConnectionPolicy` returns `.none`) | Hides primary button when `backendAvailable && primaryConnectionAction == nil` | Pure Save-Editor or offline-only modules |

- **`primaryConnectionAction` (`TrainerHostPrimaryActionState`)**: Use `.action(title:enabled:help:)` + `performPrimaryConnectionActionFromHost()` or `.unavailable(title:reason:)` when a module needs a custom primary button state or explicit disabled explanation below the button.
- **Host Restart Precedence**: Whenever `!backendAvailable`, `TrainerConnectionStatusCard` **always** overrides both `connectionMode == .offlineOnly` and `primaryConnectionAction` to present `"host.restartBackend"` so backend recovery stays reachable.

---

## 2. Canonical Naming & File Layout

Choose a short lowercase snake-case ID (`<id>`) and its PascalCase Swift module name (`<Game>`, derived from `frontend.sourceDirectory` basename in `module.json`). Prefix every module-owned symbol, UserDefaults key (`<id>.*`), command identifier, and localization key (`<prefix>.*`) consistently from day one.

### Canonical Directory & File Layout

```text
app.json                                        # Register "<id>" in "modules"
docs/reference/<id>/<build>/                    # Frozen research snapshot, SHA-256 manifest, optional @supportedBuild data
Backend/games/<id>/
  ├── __init__.py
  ├── module.json                               # Single manifest for identity, builds, requirements, resources, commands
  ├── adapter.py                                # <Game>Adapter(GameAdapter) + Jsonl command dispatch
  ├── command_contract.py                       # Declarative CommandSpec tuple + command_metadata + Dispatch table
  ├── diagnostics.py                            # DiagnosticReportBuilder checks
  ├── config.py                                 # Path / Steam / Mach-O helpers using core.steam_install & core.macho
  ├── save_codec.py                             # StructuredSaveCodec implementation (if saveManagement enabled)
  ├── save_catalog.py                           # SaveDomainSpec / SaveFieldCatalog / SaveEditorSpec (if structured Save Editor)
  ├── native/                                   # Optional C injected code + generated SupportedBuildIdentity.h
  ├── symbols.json                              # Optional offsets/RVAs only (never duplicate uuid/buildVersion/steamBuildID)
  └── runtime/                                  # Optional resident Lua scripts declared in buildRequirements.luaScripts
Sources/<Game>/
  ├── Generated/<Game>Command.generated.swift   # Generated by Tools/generate_module_commands.py (never hand-edit)
  ├── <Game>Module.swift                        # <Game>GameModule: TrainerGameModule + <Game>Presentation
  ├── <Game>Model.swift                         # <Game>Model: TrainerHostModel + request helpers
  ├── <Game>View.swift                          # Main SwiftUI sections registered via workbenchSections
  ├── <Game>Management.swift                    # Optional management catalog, profiles/diagnostics/shortcuts sheets
  ├── Views/                                    # Focused sub-panels & rows
  └── Localization/
      ├── <id>.en.json                          # Authoritative English string table ("schemaVersion": 1)
      └── <id>.zh-CN.json                       # Authoritative Simplified Chinese string table ("schemaVersion": 1)
tests/
  ├── test_<id>_module.py                       # Portable backend/codec/contract tests
  └── test_<id>_model_flow.py                   # MGT_PLATFORM = "macos" Host + session + SwiftUI/AX tests
```

### Naming Conventions

- **Wire Commands -> Swift Enum**: Backend command names use `snake_case` (`set_feature`, `save_editor_open`); `Tools/generate_module_commands.py` maps them cleanly to `lowerCamelCase` cases on `<Game>Command` (`setFeature`, `saveEditorOpen`). Never alias one wire command under multiple names.
- **`UserDefaults` Keys**: Every module-owned preference must begin with `<id>.` (e.g., `TrainerShortcutStorage` automatically prefixes with `descriptor.id`).
- **Localization Keys (`TrainerModuleStringTable`)**:
  - Pick one dot-terminated `presentationKeyPrefix` on `<Game>GameModule` that does not overlap `"host."` or another module (`"<prefix>."`, ideally `"<id>."` or camelCase form like `"myGame."`).
  - Keep `<id>.en.json` and `<id>.zh-CN.json` in exact **1:1 key parity** and exact **`{0}`, `{1}` placeholder parity** (`tests/test_localization_completeness.py` enforces both, and forbids raw CJK literals in Swift outside legacy exempt paths).
  - Never invent in-game terminology; extract native game names from verified game localization assets under `docs/reference/<id>/`. Put trainer-owned UI labels in `<id>.{en,zh-CN}.json`.

### Legacy Naming Quirks (Do Not Copy)

`hades` and `hades2` evolved incrementally before this guide existed and contain historical inconsistencies (`Sources/Hades/HadesTrainerView.swift` vs `Sources/Hades2/Hades2View.swift`, `runtime.lua` vs `runtime/hades.lua`, custom Hades Save Editor view vs Core's `TrainerSaveEditorModel.makeWindow`). **Always follow the canonical layout and `ContractFixtures/reference_module/` patterns above rather than copying legacy quirks.**

---

## 3. Backend Engineering Contract & Core Reuse Catalog

### Manifest (`Backend/games/<id>/module.json`)

Every module starts with `schemaVersion: 1`, `id`, `displayName`, `protocolVersion`, `backend.adapter`, `frontend` (`sourceDirectory`, `moduleType`, `architectures`, `minimumMacOS`), and `targetApplication` (`processName` + `bundleIdentifier` and/or `executablePathSuffix`). Add optional blocks only when needed:

- **`steamAppId`**: Numeric Steam app ID when launched via Steam (`steam://run/<id>`). If present and `supportedBuild` is declared, `supportedBuild.steamBuildID` is mandatory.
- **`supportedBuild`**: Required when depending on an exact game image (offsets, native dylibs, resident Lua). Supports Steam installs (`steamBuildID` + one of `bundleVersion` / `contentBuildInfo`) or **non-Steam / GOG / standalone** builds via `buildVersion` (ASCII string <= 64 chars, no `steamBuildID` required). Declaring `nativeUUIDHeader` causes `Tools/supported_build.py --write-native-header <id>` to generate C UUID bytes.
- **`commandContract`**: `metadata` (`games.<id>.command_contract:command_metadata`), `enumName` (`<Game>Command`), `defaultTimeoutSeconds`.
- **`buildRequirements`**: `lldbPython`, `debuggerEntitlement`, optional `entitlements`, `processTimeWarp`, `testPrerequisites` (`Tools/ci_prerequisites/<name>.sh`), and **`luaScripts`** (list of module-relative `.lua` paths verified by `Tools/verify_module_build.py` against Lua 5.2 syntax and SHA-256 package parity).
- **`nativeLibraries`**: C sources built into Universal or per-arch `.dylib`s verified by `Tools/verify_module_build.py`.
- **`saveManagement`**: Save roots, globs, `provider`, `hotBackup`, `restorePolicy`, `stagedRestore`.
- **`appResources`**: Files bundled into the app, using `@supportedBuild/<file>` for frozen reference data (e.g., bundled localization JSONs use `Sources/<Game>/Localization/<id>.<lang>.json` -> destination `<id>.<lang>.json`).

### Python Core Reuse Catalog (`Backend/core/`)

Never reimplement these mechanisms in `Backend/games/<id>/`:

| Module | Reusable Primitives | Purpose |
| --- | --- | --- |
| `core.command_contract` | `CommandSpec`, `command_spec`, `command_metadata`, `command_budget_audit`, `save_editor_command_specs` | Declarative command specs, timeout/inner-budget audit, standard 11 `save_editor_*` specs |
| `core.macho` | `format_uuid`, `macho_slice_uuid`, `macho_uuid_or_none`, `CPU_TYPE_ARM64`, `CPU_TYPE_X86_64`, `MH_DYLIB` | Parse thin and Universal Mach-O `LC_UUID` without spawning `otool` |
| `core.steam_install` | `parse_vdf`, `steam_library_entries`, `read_acf`, `acf_install_dir`, `is_complete_app_bundle`, `steam_manifest_for_bundle`, `resolve_steam_bundle_install`, `launch_steam_app` | Locate Steam libraries/bundles/manifests and launch via `steam://run/<id>` |
| `core.diagnostics` | `DiagnosticReportBuilder` (`add`, `add_protocol_check`, `add_runtime_environment_check`, `build`) | Standardized diagnostic envelopes with localization-argument support & pass/total counts |
| `core.adapter` | `GameAdapter`, `GameAdapterContext.module_resource_path(relative_path)`, `HostPresentationError`, `AdapterError` | Resolve packaged (`Contents/Resources/Modules/<id>/`) or dev module files safely (`..`/absolute paths rejected) |
| `core.errors` | `PresentableError`, `CoreSaveError` | Typed failures mapping `code`, `presentation` key, `arguments`, `recovery_path`, and diagnostic-only detail |
| `core.target_probe` | `bounded_run`, `process_executable_path`, `locate_target`, `target_process_running` | Terminal-safe process discovery and suffix matching |
| `core.lz4_block` | `compress`, `decompress`, `LZ4BlockError` | Pure-Python bounded LZ4 block compression/decompression |
| `core.cheats` | `CheatLabel`, `CheatBackendAction`, `CheatDefinition` | Bilingual cheat descriptor schema |
| `core.runtime_recovery` | `ProcessLifetime`, `process_identity`, recovery journal helpers | Durable request ownership across OS process lifetimes |
| `core.process_time_warp` | `ProcessTimeWarpController`, `ProcessTimeWarpError` | Shared Process Time Warp injection & `host.timeWarp.error.*` errors |

### Turnkey Generic Save Editor (Default Path)

New games with structured saves (JSON, MsgPack, plist, XML, binary-to-dict, Lua tables) **must adopt the turnkey Generic Save Editor by default**:

1. Implement `StructuredSaveCodec[_Document]` (`decode`, `encode`, `load`).
2. Describe categories, curated fields, optional unknown-field discovery (`discover_mapping_fields`), and optional candidate hooks via `SaveFieldCatalog` and `SaveEditorSpec`:
   - `finalize_candidate(doc)` recomputes derived fields/checksums before codec round-trip.
   - `validate_candidate(doc)` rejects invalid cross-field combinations using `SaveEditorRequestError`.
3. Define `StructuredSaveEligibility` (`editor_files`, `is_source`, plus optional `target_files`, `is_source_file`, and `default_source` when write targets or editable sources differ from backup entries).
4. Wire `CatalogSaveWorkspace.registry(lambda: self.save_service, spec)` in your adapter and dispatch `save_editor_*` via `self.dispatch_save_editor(command, params)`. Declare the 11 standard commands with `core.command_contract.save_editor_command_specs(...)`.
5. In Swift `<Game>GameModule.makeManagementCatalog` and `managedBackupEditor`, open the editor window with **`TrainerSaveEditorModel.makeWindow(session:snapshotID:titleKey:allowRunningApply:)`**.

Only build a game-custom Save Editor UI when the save model fundamentally cannot be projected as categorized fields + JSON editing (and even then reuse `TrainerSaveEditorShell` primitives and `TrainerSaveJSONEditorView`).

---

## 4. Frontend Architecture, 5 Non-Negotiable UI Rules & Control Decision Matrix

### 5 Non-Negotiable UI Rules

1. **Desired is never presented as Observed**: Toggle switches, lock states, vitals, and feature indicators bind strictly to values confirmed by `applyBackendPayload`. Never mutate `model.enabled.toggle()` or show optimistic success locally. When disconnected/unknown-outcome, reflect pending/disabled state truthfully (`TrainerFeaturePresentation`).
2. **Single Source of Page Navigation**: Every sidebar section and scroll destination is declared once in `<Game>GameModule.workbenchSections(model:)` using `TrainerWorkbenchSectionItem` and tagged on views with `.trainerSectionTarget(sectionID)`. Never build ad-hoc `Picker`/`TabView` navigation bars inside content views or duplicate Host status/diagnostics/feedback windows.
3. **Strict Availability Gating & Search Parity**: Every item in `<Game>GameModule.workbenchSearch(model:)` (`TrainerWorkbenchSearchCatalog.Result`) must reflect the exact availability of the control it reveals using `isAvailable` and a bilingual localized `unavailableReason`. The Host (`TrainerWorkbenchSearchField`) refuses navigation on unavailable results and shows `unavailableReason` cleanly instead of dropping the player onto a disabled/hidden control.
4. **Stable Structural Visibility & Focus Preservation**: Never remove editable text fields from the hierarchy during collapsible animations or typing, and never overwrite focused drafts during background polls:
   - Collapsible groups use `TrainerDisclosureButton` + `TrainerDisclosure(isExpanded:)`.
   - Editable metrics/multipliers synced with observed backend state use `TrainerObservedDrafts<Field>` + `.trainerObservedDrafts($drafts, observed:focused:)` + `TrainerTextField.editingTracker(...)`.
   - Polling/continuous sliders inside game pages wrap/gate on `TrainerGamePageVisibilityGate` / `TrainerGamePageVisibilityObserver`.
5. **Zero Hardcoded Strings & Complete Bilingual Parity**: Player-facing strings belong exclusively in `<id>.en.json` and `<id>.zh-CN.json` (or `Host.strings` for `host.*` keys). Every key and `{n}` placeholder must match between `en` and `zh-CN`. Swift model state holds `TrainerTextToken`, not pre-localized strings, so runtime language switches re-render without backend round trips.

### Core UI Control Decision Matrix

| UI Need | Canonical Core Component | Notes |
| --- | --- | --- |
| Sidebar connection / launch / restart card | `TrainerConnectionStatusCard` (via Host) | Controlled by `connectionMode` & `primaryConnectionAction` on `TrainerHostModel` |
| Time Warp / Game Speed slider + numeric input + shortcuts | `TrainerTimeWarpRow` | Built-in `TrainerGamePageVisibilityGate`, detents, desired-vs-actual status line |
| Probability / percentage override row (empty = native) | `TrainerPercentageSettingRow` | Built-in `%` unit, `TrainerResetButton`, `TrainerLockSlot`, optional trailing action + shortcut |
| Dual current/max vital card (e.g. HP) | `TrainerVitalMetricCard` | Set `maximumEditable: false` when max is read-only |
| Single lockable resource/stat card | `TrainerAmountMetricCard` / `TrainerStatMetricCard` | Includes `TrainerLockButton` and `.editingTracker` |
| Lockless counter card / Multiplier card | `TrainerCounterMetricCard` / `TrainerMultiplierMetricCard` | Pair with `TrainerMetricGrid` & `TrainerObservedDrafts` |
| Standard cheat rows (toggle / multiplier / one-shot) | `TrainerFeatureToggleRow` / `TrainerFeatureMultiplierRow` / `TrainerCheat*Row` | Consumes `TrainerFeatureControlState` & `TrainerShortcutBadgeSlot` |
| Generic inline row & primitives | `TrainerLabeledControlRow`, `TrainerNumberField`, `TrainerTextField`, `TrainerMappedSlider` | Never construct raw SwiftUI `TextField` directly when commit validation is needed |
| Buttons, reset, lock spacing, banners, cards | `TrainerPrimaryActionButton`, `TrainerSecondaryActionButton`, `TrainerResetButton`, `TrainerLockSlot`, `TrainerInlineNotice`, `TrainerEmptyState`, `TrainerListCard` | Preserves vertical rhythm and column alignment across sibling rows |
| Collapsible inline section | `TrainerDisclosureButton` + `TrainerDisclosure(isExpanded:)` | Retains child drafts and disables hit testing cleanly when collapsed |
| Multi-step acquisition / dual-picker action | `TrainerAcquisitionPanel`, `TrainerDualPickerActionRow`, `TrainerResourceEditor`, `TrainerGroupedOptionPicker` | Uses `TrainerOrderedOptionReconciler` when option sets stabilize |
| Profiles, Shortcuts, Diagnostics | `TrainerProfileManagerView` (`TrainerProfileEntry`), `TrainerShortcutSettingsView`, `TrainerDiagnosticsView` | Pass module labels/actions; Host renders uniform sheet chrome |
| Workbench Search | `TrainerWorkbenchSearchCatalog` + `TrainerWorkbenchSearch` | Wired by Host header search via `workbenchSearch(model:)` |
| Save Editor & JSON editor | `TrainerSaveEditorModel.makeWindow` (`TrainerSaveEditorView`), `TrainerSaveJSONEditorView` | Turnkey paging, review drawer, consent sheet, recovery banner |
| Event-driven target log watching & startup barriers | `TrainerFileLogWatcher`, `TrainerDeferredRefreshGate`, `TrainerLaunchReadinessGate` | Avoid timer polling; handles process lifetime invalidation cleanly |

### Page, Disclosure, Sheet & State Reset Rules

- **Inline `TrainerDisclosure`**: Secondary settings or expanded metric grids that live inside a section.
- **`.sheet` from Management Catalog**: Bounded workflows tied to the game page (Profiles, Shortcuts, Diagnostics, custom pickers). Always reset sheet `isPresented` flags inside `TrainerGamePageVisibilityObserver { if !$0 { ... } }`.
- **Independent Window (`TrainerToolWindowActions`)**: Multi-file Save Management (`host-save-management` owned by Core) and Save Editor windows (`TrainerSaveEditorModel.makeWindow`, including `managedBackupEditor` opened on a verified backup snapshot). Close handlers must guard on busy/pending state and call model `.close()`.
- **Clean Reset**: `backendDidStop()` and `hostTargetLifetimeChanged(observation:)` must clear volatile in-game runtime observations while retaining player-authored shortcuts and preferences.

---

## 5. Four-Stage Delivery Protocol & Verification Gate

Develop every new module strictly in four incremental stages so naming, protocol, localization, and UI mistakes never compound:

### Stage 1: Research, Binary/Save Evidence & Manifest
- Inspect the real game image, bundle/build metadata, save files, and localization sources under a temporary/isolated environment. Store frozen evidence in `docs/reference/<id>/<build>/` (never touch real user saves).
- Author `Backend/games/<id>/module.json`, register `"<id>"` in `app.json` only when ready to build together, or start from `ContractFixtures/reference_module/` on a feature branch.
- Gate: `python3 Tools/validate_game_module.py --all` and `python3 Tools/supported_build.py`.

### Stage 2: Backend Protocol, Codec/Save Editor & Portable Contracts
- Define `Backend/games/<id>/command_contract.py` using `core.command_contract`, and generate `Sources/<Game>/Generated/<Game>Command.generated.swift` with `python3 Tools/generate_module_commands.py --all`.
- Implement `adapter.py`, `diagnostics.py` (`DiagnosticReportBuilder`), and `save_codec.py` / `save_catalog.py` (`CatalogSaveWorkspace`) reusing `Backend/core/`.
- Add portable tests `tests/test_<id>_module.py` covering protocol dispatch, failure envelopes, build fail-closed behavior, and full Save round-trips + recovery lock.
- Gate: `ruff check`, `ruff format --check`, `mypy`, `python3 Tools/generate_module_commands.py --check`, and `bash Tools/run_linux_checks.sh`.

### Stage 3: Swift Frontend, Bilingual Tables, Search & Model-Flow Tests
- Implement `Sources/<Game>/<Game>{Module,Model,View,Management}.swift` using only `TrainerCore` `package` APIs, `TrainerObservedDrafts`, `TrainerWorkbenchSearchCatalog`, and bilingual `.json` tables (`<id>.{en,zh-CN}.json`).
- Add macOS UI/model integration test `tests/test_<id>_model_flow.py` (`MGT_PLATFORM = "macos"`) verifying real backend handshake, `en`/`zh-CN` switching, search navigation & unavailable-reason gating, disclosure focus retention, and Save Editor/Management flows with a temporary `HOME`.
- Gate: `./build.sh --typecheck --all` and `bash Tools/run_macos_checks.sh --skip-foreground`.

### Stage 4: Full Packaging & Real-UI Verification
- Build both single-module diagnostic app (`./build.sh <id>`) and unified app (`MGT_BUILD_OUTPUT_DIR=/tmp/mgt-verify ./build.sh`).
- Launch the built app with an isolated temporary `HOME` (`CFFIXED_USER_HOME` + `HOME`), switch between games and languages (`en` / `zh-CN`), exercise sidebar search (both available and unavailable entries), shortcuts, Save backups, Generic Save Editor, and diagnostics, and confirm clean quit with zero console/log errors.
- **Never claim real-game acceptance unless explicitly observed on a real game.** Every PR must state what real-App or real-game checks remain for the owner.
