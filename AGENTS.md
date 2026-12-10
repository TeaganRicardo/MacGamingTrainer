# Working on MacGamingTrainer

MacGamingTrainer is a macOS trainer platform: one Swift Host App, one Python backend, and one module per game (today Hades II and Hades). Each game gets live cheats and a Save Editor. This is the only development guide. Each game keeps its own research, coverage data, incident records and supported-build evidence in its module's `evidence/` folder; `docs/` holds only shared platform documentation.

## Where things live

| Path | Owns |
| --- | --- |
| `app.json` | Product name, bundle ID, Host architectures, minimum macOS, bundled game list |
| `Info.plist` | Product version (`CFBundleShortVersionString`) and build number (`CFBundleVersion`) |
| `Sources/App.swift` | App entry point. It sees only the generated game bindings |
| `Sources/Core/**` | Shared Host: game contexts, backend sessions, process monitoring, hotkeys, UI primitives, Save tools |
| `Modules/<id>/**` | Source of a new or migrated game module: `module.json`, `backend/`, `frontend/`, `tests/`, and optional `native/` and `evidence/`. The App keeps the same shape in `Contents/Resources/Modules/<id>/`, with built `native/` libraries and each resource at its `appResources` destination |
| `Backend/core/**` | Shared backend: JSONL protocol, module loading, sidecars, Save transactions, versioned stores |
| `Backend/games/__init__.py` | Resolver for `games.<id>` packages, using `Modules/<id>/module.json` and `backend.sourceDirectory`, in a checkout and in the App; no per-game bridge files |
| `ContractFixtures/reference_module/` | A minimal module that never ships. New modules use its frontend and backend as the starting template |
| `Native/` | Shared native helpers, such as Process Time Warp, and the command mailbox protocol (`Native/CommandMailbox/`) that game modules include |
| `Tools/` | Shared build, packaging and validation scripts. Game-specific generators live with their module under `Modules/<id>/tools/` |
| `tests/` | Shared and cross-game behavior tests, named `test_<subject>.py`, and the helpers and fixtures that game tests share |
| `docs/` | Shared platform standards, the supported-build runbook, Core references, and records that span games or Core. A record about one game belongs in that module's `evidence/` |

Game meaning stays in the game's module: commands, names, rules and save fields. Core gets a mechanism once two games need it, and it never learns game words such as "boon". Core cannot import a game, and games cannot import each other; the Swift module graph (`Tools/product_support.py`) enforces both.

## Build

You need the macOS version in `app.json`, the full Xcode (for LLDB Python), and Rosetta for the Intel Hades build.

```bash
./build.sh                                       # unified App, written to dist/
./build.sh --typecheck --all                     # fast Swift typecheck; no link or sign
./build.sh <game-id>                             # diagnostic App with one module
MGT_BUILD_OUTPUT_DIR=/absolute/local/path ./build.sh   # use when the repo is in a cloud-synced folder
```

In a Git checkout, implicit backend, Swift and asset-catalog directory inputs come from the Git index, using current working-tree contents. Stage new source files with `git add` before building. A standalone source export uses its actual directory contents; explicitly declared manifest resources remain explicit inputs.

## Test

```bash
bash Tools/run_linux_checks.sh                   # every portable test (Linux or macOS)
bash Tools/run_macos_checks.sh                   # every macOS test
python3 Tools/validate_game_module.py --all
python3 Tools/supported_build.py
```

- Both runners give tests a temporary `HOME` and `TMPDIR`. They find tests with `git ls-files`, so untracked copies never run.
- Python lint and types: `pip install -r Tools/python_static_requirements.txt`, then run `python3 Tools/python_static_checks.py` (`--format` applies formatting). It takes the shared Backend packages, module backends and declared Save providers from the manifests, and also compiles them with the Python version Xcode's LLDB runs: `xcrun python3` on macOS, otherwise the interpreter named by `MGT_LLDB_PYTHON` (`bash Tools/ci_prerequisites/lldb_python.sh` installs one on Linux and prints its path). The portable lane needs the same setup.
- A test's folder decides which game owns it. Put game-owned test entrypoints, fixtures, helpers and watchdog budgets under `Modules/<id>/tests/`. Keep shared and cross-game contracts and their inputs under `tests/`. Check every consumer, including tools and profiling scripts, before moving a resource. Module tests can import their sibling helpers directly and add the root `tests/` folder to `sys.path` for shared helpers.
- PRs confined to one module (`Modules/<id>/`) run only that module's portable static checks (`python_static_checks.py --scope <id>`), portable tests (including manifest, unified product frontend-identity, production-isolation, and test-isolation checks), and macOS tests (`--scope <id>`), without Core or sibling-game work. PRs touching only top-level test files (`tests/test_*.py`) run only `core` checks; changes to shared helpers or fixtures under `tests/` run all scopes (`core` and every module). A diff with only owned paths runs the affected test scopes. Shared or ambiguous changes, PRs labeled `full-ci`, pushes to `main`, and manual dispatch (`MGT_CI_FULL=1`) run all scopes (`core` and every module). App builds follow build inputs. Unpackaged tests, fixtures and non-build documentation skip App builds. Files declared in `appResources` remain build inputs under a module's tests directory. Build inputs inside one module build only its diagnostic App (`diagnostics`). Shared, mixed or uncertain build inputs and full runs build the unified App (`app`) and every declared product diagnostic App. Within each macOS scope, `Tools/ci_scope.py` keeps ≤ 4 tests or ≤ 360 estimated hosted seconds in a single `1/1` job and splits larger scopes across two `--shard K/2` jobs.
- Resident Lua tests need Lua 5.2 (`bash Tools/ci_prerequisites/lua52.sh`). `MGT_LUA52` can name the executable.
- A test with `MGT_PLATFORM = "macos"` at top level runs only on macOS. Every other test runs in the portable lane.
- A native macOS fixture journey gets one watchdog from `tests/macos_fixture_policy.py`. Pass the owning test's budget table to the shared watchdog helper.

## CI

Every PR needs two checks, and both always run:

- `backend-contracts` (`.github/workflows/linux-contracts.yml`): `scope` plans `core` / `<module-id>` / all matrix jobs via `Tools/ci_scope.py`; each `checks` job runs `Tools/python_static_checks.py --scope <scope>`, installs Lua 5.2, restores/caches Linux Swift test artifacts (`mgt-linux-swift-v1-*`), and runs `Tools/run_linux_checks.sh --scope <scope>`; the required `backend-contracts` gate requires `scope` (and `checks` unless docs-only) to succeed.
- `build` (`.github/workflows/build2-macos.yml`): passes when `scope`, planned `app` / `diagnostics` App builds, and planned `tests` jobs succeed. On shared/mixed/full runs, `app` runs `./build.sh --all` plus each diagnostic build, verifies a fresh extraction of the unified ZIP, and uploads it, while `diagnostics` is skipped; on single-module build PRs, `diagnostics` builds and strictly verifies only that module's diagnostic App while `app` is skipped. Each planned `tests` job runs `Tools/run_macos_checks.sh --scope <scope> --shard K/N` one test at a time with scoped `swift-test-cache` caching.

A PR that changes only known non-build documentation (`README.md`, `AGENTS.md`, Markdown under `docs/`, or unpackaged Markdown under `Modules/<id>/evidence/` normalized via the packager's `appResources` parser) skips the work in both checks unless `full-ci` is set. Packaged module Markdown (including `./evidence/...` or `@supportedBuild/...` resources) and unresolved resource declarations always run CI. A changed tracked symbolic link runs all scopes and App builds because it can redirect a packaged resource. Both workflows run all scopes on every push to `main` and on manual dispatch. There is no scheduled full run. Runner logs and `$GITHUB_STEP_SUMMARY` report planned scopes, scheduled versus executed and passed/failed test counts per lane/scope, build/test durations, and Linux/macOS Swift cache restore status. `--shard` balances two-part scopes with the hosted seconds in `Tools/test_platform.py`; refresh them from the per-test times the runner prints when the halves drift apart. The manual `Release` workflow builds `main`, tags it from `Info.plist` and publishes the zip with its SHA-256. Workflows pin third-party Actions to commit SHAs; the macOS runner and Xcode version live in the workflows.

## Add a game

Read the [hard UI specification](docs/development/hard-ui-specification.md) and [game module standard](docs/development/game-module-standard.md) before adding a game or changing a module's workbench, UI, connection, commands or Save workflow. Use Hades II to choose the equivalent interaction and show one working player journey before expanding the module.

1. Copy `ContractFixtures/reference_module/` to `Modules/<id>/`. Give `frontend.swiftModule` a unique PascalCase name. Keep the runtime adapter import under `games.<id>.`. Rename the fixture's `reference_fixture`, `ReferenceFixture` and `referenceFixture` identifiers and files, then run `python3 Tools/generate_module_commands.py --all`.
   - Keep small backend entry points and independent files at the package root. Grow cohesive domains into lowercase `snake_case` subpackages with `__init__.py` when about three or four related implementation files accumulate, or an independent boundary warrants it earlier. This is a review heuristic; do not create empty packages or reorganize legacy modules for symmetry. Use relative imports within the game package, declare nested entry points under `games.<id>.` in the manifest, and keep game-specific tests/evidence in the module. Follow the [backend decomposition convention](docs/development/game-module-standard.md#3-naming-file-layout--identifier-conventions) for details.
2. Fill in `Modules/<id>/module.json`. Keep `native/` and `evidence/` under the module root when needed; source paths in the manifest are module-relative. Add optional blocks only when needed.

| Block | Use it when |
| --- | --- |
| `targetApplication` | Always. Declare `processName` and at least one of `bundleIdentifier` or `executablePathSuffix` |
| `steamAppId` | The App launches the game through Steam. A module with `supportedBuild` also declares `steamBuildID` |
| `supportedBuild` | Code depends on one exact game image for offsets, symbols or injected code. Use `buildVersion` for non-Steam builds |
| `nativeLibraries` | The module builds C code that loads into the game |
| `saveManagement` | The module offers backups and a Save Editor |
| `commandContract` | Always for shipped modules. Regenerate the typed Swift commands with `python3 Tools/generate_module_commands.py --all` |
| `buildRequirements` | The module needs LLDB Python, a debugger entitlement, Process Time Warp (`processTimeWarp`), or build-time verification of shipped Lua files (`luaScripts`) |
| `appResources` | The App bundles module data. `@supportedBuild/<file>` resolves to the reference directory |

3. Add the ID to `modules` in `app.json`. The build generates the catalog and bindings. A normal game needs no change in Core, `Backend/games/`, `Sources/App.swift` or `build.sh`.
4. Split the template’s compact test file into the [production frontend layout](docs/development/game-module-standard.md#3-naming-file-layout--identifier-conventions) as you implement the module. Import `TrainerCore` and use its `package` API. Register sections with `workbenchSections` and use the corresponding control's availability and reason in `workbenchSearch`. Prefix each `UserDefaults` key with `<id>.`.
5. Write trainer-owned labels in English and Simplified Chinese string tables under the module's declared localization prefix. Keep the keys and placeholders aligned. Get native names from the game's own localization.
6. Add a macOS behavior test `Modules/<id>/tests/test_<id>_model_flow.py` with `MGT_PLATFORM = "macos"`. Run `python3 Tools/validate_game_module.py --all`, `python3 Tools/supported_build.py`, `./build.sh <id>` and `./build.sh`.

When a game package needs its own manifest during import, use `from core.module_manifest import module_manifest_path` and `module_manifest_path(__package__)` (or `__name__` in the package initializer). The resolver supplies the selected manifest; `backend.sourceDirectory` can be nested. Derive module-root paths from that manifest and package-local paths from the package itself.

Backend code reads a declared App resource with `GameAdapterContext.module_resource_path(destination)`, using its `appResources.destination` as the lookup key in both the checkout and the built App. Core resolves the declared source in a checkout and the destination in the App; an extra or missing file never changes that choice. The staged backend declares its layout in `Backend/MODULE_LAYOUT`; discovery, imports and resource lookup share the module root and explicit layout. Build validation rejects overlapping output file paths, ambiguous directory spellings, backend aliases and reserved cleanup paths among the module manifest, backend, native libraries and app resources. For a non-Steam build, put the same `buildVersion` in a source-backed catalog and in `target.gameVersion` for terminology and installed-source hash snapshots.

For a structured Save Editor, start with a module-owned codec and catalog. `SaveEditorSpec`, `CatalogSaveWorkspace` and `SaveEditorWorkspaceRegistry` plug into the shared transactions. Use `SaveEditorRequestError` in `validate_candidate` to show a localized validation message in Review while the player adjusts staged edits. Open the frontend with `TrainerSaveEditorModel.makeWindow`.

For commands that must run on the game's main thread, start from the reference module's `native/CommandMailbox.c` and `mailbox.py`. Core (`Native/CommandMailbox/`, `Backend/core/command_mailbox.py`) owns the protocol, the pump, the install steps, the install-status mapping and every receipt transition; the module owns its lease, its exact-image check, its update hook, its payload and whether an error receipt is a known refusal or an unknown outcome. A module that injects the consumer through LLDB loads it with `load_native_image` from `Backend/debugger/`. The portable template does not enable native code. [The native fixture](tests/test_reference_module_mailbox_macos.py) shows the optional manifest declarations and generated header by building the consumer for a stand-in target.

Architectures are separate. The App runs on the `app.json` architectures. The game's architecture belongs in `supportedBuild`, and injected code must match the game. An arm64 App can drive an x86_64 game through Rosetta and LLDB.

## Versions

- **Product version:** only in `Info.plist`, and only a release PR edits it. A new game is a MINOR bump; fixes are PATCH. The manual `Release` workflow tags `vX.Y.Z`, or `vX.Y.Z+bN` for a later build of the same version. Never move or reuse a tag.
- **Supported game build:** only `supportedBuild` in `module.json`. To move to a new game build, follow `docs/development/supported-game-build-update.md`.
- **Other revisions:** a module's `protocolVersion` and each persisted schema version are separate integers. Bump one only when its own contract changes. Resident Lua identity is the SHA-256 of the source loaded by the backend; no manual revision bump is needed.
- Never copy a version, UUID or hash into code, docs or workflows. Read it from its owner.

## Hard rules

These protect players. Don't weaken them without the owner's agreement.

1. **Tests never touch real saves or real user data.** Use temporary directories and fixtures. No test, script or agent run may point at a real game save folder or at `~/Library/Application Support/MacGamingTrainer`. For an App smoke check, copy the built App to a scratch folder, give the copy a throwaway `CFBundleIdentifier` (a temporary home does not isolate preferences), re-sign it with `codesign --force --sign - --preserve-metadata=entitlements`, launch it with a temporary `HOME` and `CFFIXED_USER_HOME`, then `defaults delete` the throwaway ID.
2. **Unknown outcomes are never replayed.** When a request to the game times out or loses its reply, its result is unknown. Never retry it automatically. Tell the player, and block further changes to that game process until the game restarts. A restarted backend is not a new game process. Only durable settings (toggles, locks, speed) are re-applied, and only after the runtime is verified ready.
3. **A persisted-format change needs a migration.** Profiles, preferences, shortcuts, data folders and save snapshots carry a schema version. A change ships a migration from the previous version, with a test. A newer version is refused, never overwritten. Write the new data before you remove the old.
4. **Supported-build identity comes from `module.json`.** Native offsets and injected code run only on the exact verified game image. An unknown build fails closed.
5. **Save writes are recoverable.** Every Save Editor apply and every restore goes through Core Save: a verified pre-write copy, an atomic replace, verification, and rollback on failure. Recovery copies are never deleted or restored automatically. Apply writes the chosen draft even while the game runs or after the original slot changes. A hot Apply confirms the disk write only.
6. **Desired is not observed.** Show what the game reports. Never show a cheat as active just because the player asked for it.

Save Editors favor editability. A field that the codec can round-trip is editable; unknown meaning gets a warning, not a lock.

## Known limitations

- Each module supports one exact game build, declared in its `supportedBuild`.
- Turn macOS Game Mode off; attaching can time out while it is on.
- After an unknown outcome, restart the game before you reconnect.

## Working agreement (owner, 2026-11-23)

This replaces the owner's 2026-11-07 instruction that selected all executable open issues.

Open issues are the work queue, and the owner decides what is open. An agent may develop, review and merge work on any open issue. New features, new games, refactors, and any new gate, process test or governance doc need the owner to ask for them. An agent may open an issue for a defect it has seen.

Agents may build the App, run the tests, and launch the built App as hard rule 1 describes. An agent launches or attaches to a real game only when the owner asks for that run, with an isolated `CFFIXED_USER_HOME` so real saves are out of reach. Real-game and rendered-App acceptance belong to the owner.

Fix a demonstrated defect where it starts. Don't add guards, scans or gates for hypothetical failures. Prefer deleting code to adding it. No version bump or release unless the owner asks.

## Merging

- Branch from current `main`. Keep one change per PR.
- The required checks must be green on the exact head you merge.
- For code changes, someone who didn't write the change approves that head; a fresh subagent counts. Then the author may merge without asking the owner.
- Squash-merge pinned to the head: `gh pr merge <n> --squash --match-head-commit <sha>`.
- In the PR, say what the real App or a real game didn't check. Don't keep an issue open only for acceptance.

## Before a release (owner, about 15 minutes)

1. Build the release head with `./build.sh` and launch it. Resize to minimum width (~760pt) in Chinese and English and check that picker lanes, trailing badges, sliders, and localized labels render without truncation, clipping, or raw keys; switch between games while an input draft or inactive page is open and confirm the hidden page is untouched, search/shortcuts/Save manager/diagnostics render without blank pages or errors, and quit cleanly.
2. Upgrade over the previous release using a copy of real data. Check that profiles, shortcuts and backups survive.
3. For each game, launch it from the App, connect, toggle one setting, exercise IME composition and cancel (`Esc`) or field-blur across a section disclosure without premature writes, load or switch a profile while a draft is open, run one one-shot action, quit and relaunch the game, then check that the App reconnects.
4. Open the Save Editor on a backup copy, apply one edit, and load that copy in the game.
5. Press a global hotkey while the App is in the background, then quit the App while connected.
