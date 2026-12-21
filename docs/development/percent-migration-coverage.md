# Percent migration: production coverage

The audit at `8f1f5591` counted **64 definitions / 67 paths** across three games. The fourth game, Dave the Diver, adds eight definitions and eight paths; it does not replace or reclassify any baseline field. The current four-module inventory is **72 definitions / 75 paths**. The three Assist fields each have two editable domains, which account for the difference between definitions and paths.

| Surface | Definitions / paths | Unit at the existing data boundary | Evidence |
| --- | ---: | --- | --- |
| Hades combat / gains (#1898) | 12 / 12 | factor; 100% = 1 | Per-ID Swift cases cover bounds, non-integers, gain/interval semantics, legacy storage, and explicit 100% restoration without changing blank input or the gain preset. Two pre-existing added-point controls remain points, outside this count. |
| Game speed (#1901) | 3 / 3 | factor | Shared Swift input and production slider mapping/drag state. Hades text 0–1000%, drag 10–500%; Dead Cells text 25–300%, whole points. Tested detents, cancellation, one release, and off-grid decimal shortcuts. Sliders read the model, never an unfinished text draft. |
| Dead Cells workbench (#1900) | 3 / 3 | movement and damage: fractional factor; cells: integer factor | Production UI declarations exercised at bounds, reset, 125%, invalid step, legacy 1.125/2.675. Cell drops reject 150%, accept 200% as integer 2, and use offset 1 in a preference batch. #1960 verified the actual Swift controller against a synthetic peer, including exact integer units, distinct lanes, no write on stale ownership, and a fenced unknown reply. This verifies the command boundary, not which new drops change in a running game. |
| Dead Cells Workshop (#1902) | 28 / 28 | legacy factor; CastleDB operation unchanged | 22 scale, four chance, two discount rules; golden exports and all 28 actual previews versus archive fields; excludes eight other rules. |
| Dead Cells Assist (#1903) | 3 / 6 | original decimal factor | `enemyHealth`, `enemyDamage`, `trapDamage` in `assist` / `assistCurrent`: independent raw baselines, 20%/75%/100% Apply and reopen, source isolation, no-op precision, stale drafts and byte-exact rollback. Boolean and raw inspection remain distinct. |
| Hades II damage/gains/stats (#1899) | 15 / 15 (+2 absolute probabilities) | three factors (100%–10000%), 14 stat percentages | `Hades2WorkbenchPercent` covers 3 factor multipliers and 14 stat percentages (11 relative scales, `enemyProjectileSpeed` coefficient override, and `dodge`/`crit` 0–100% absolute probabilities); `setMultiplier` waits for `applyDesired` confirmation and `completeTextEdit` restores unconfirmed drafts. #1962 drove the production Lua arithmetic with in-memory inputs: the old pair yielded 8000/80; the corrected pairs yield 80/80, 120/120 and 160/160, excluding self/unattributed incoming damage. |
| Dave workbench (after the baseline) | 8 / 8 | seven factors; battery stores percentage | Independent field inventory and shared matrix; also tests Float readback, speed reset, armed minima for battery (0.01%) and stamina (1%). The other 22 editable values are counts or quantities, not percentages. |

The Core/Reference work already on main provides two synthetic, nonproduction numeric controls beside integer Gold: sample scale (factor, 150% → 1.5; base 80 → 120) and sample chance (percent, 150 rejected). The synthetic Save fixture declares an existing speed scalar as a factor. No production save, profile or command schema was migrated to a new unit.

## Audited paths and additions

The [executable matrix](../../tests/fixtures/percent_migration_paths.tsv) records module, surface, field ID, meaning, encoded unit, basis, displayed bounds and step. The first three columns identify a path. A coefficient override is not the same as a relative scale: a 100% override does not restore the native coefficient.

| Scope | Workbench paths | Workshop paths | Assist paths | Factor paths | Percentage paths |
| --- | ---: | ---: | ---: | ---: | ---: |
| Three-game baseline | 33 | 28 | 6 | 55 | 12 |
| Dave added | 8 | 0 | 0 | 7 | 1 |
| Four games | 41 | 28 | 6 | 62 | 13 |

Comparing the three production frontend cheat catalogs, Hades II feature bindings, Workshop rules and Assist field schema at `8f1f5591` and again at `8586387a` yields byte-identical Git blobs. No field was added to these six audited sources. This does **not** rule out an unrelated hand-written editor elsewhere. The matrix deliberately excludes Hades' added points, Hades II's two absolute probabilities, the eight non-percent Workshop operations, Assist booleans, and general-purpose/raw JSON.

All four production workbench fixtures compare the declarations by ID, not just their counts. They check the basis and meaning even for controls with identical units/ranges, min/max and 100%, a legal non-neutral value, both out-of-range values, encoding, step and readback. The Dead Cells entrypoint also checks the two underlying offline catalogs against the 34 Workshop/Assist rows. Those catalog checks do not themselves execute an export, write a save, count requests or prove UI wiring; use the separate Workshop and Save journeys below for those behaviors.

## Numeric gate scope (#1897)

The scoped check is the existing `Tools/generate_module_commands.py --check --scope …`
step in `backend-contracts`. The portable fixtures extend existing scheduled tests,
not the workflow. The synthetic scope regression exercises the actual CLI and
Git-index test discovery:

| PR diff | Portable numeric scope | Scheduled macOS test scope | Isolation witness |
| --- | --- | --- | --- |
| One product module | that module | that module | A new editable count without metadata fails that module; Reference still passes |
| First standalone module, absent from `app.json` | new module | new module | Missing declaration and mismatched manifest ID fail; the same field with its count declaration and generated binding passes |
| Core-only | Core and the Reference fixture | Core | Stale Reference Host range fails Core without changing the product module check |

The Core macOS presentation test type-checks a client against the real Core module:
a count and a field-backed percentage stat compile, as does a typed multiplier.
A free-form `"×"` passed as a unit, the old stat `suffix:` initializer, and a
multiplier `suffix:` argument each have to produce their expected diagnostic.
It does not scan unrelated arithmetic, icons, or historical strings.

The compiled workbench fixtures compare the Host value catalogs (Dead Cells 8,
Hades I 21, Hades II 29) to the typed ratios and independent non-ratio classifications.
They also exercise the existing Worker preference boundaries without starting a
worker process. Examples: restore Dead Cells drop chances from explicit zero
to native `-1`; restore Hades fishing chance from zero to `null`; encode
Hades II's 150% enemy health as `150` but its damage multiplier as `1.5`.
The swapped encodings do not survive as those values. No new waiver is needed
for any of these inventories. These checks do not infer semantics from arbitrary
Swift, do not substitute for a new custom editor's own inventory, and do not
prove native rendering or live effective behavior.

### Fourth module after the baseline

Dave’s 30 authored workbench values include eight matrix entries: game speed, damage, swim speed, breath interval, catch and cargo price, stamina, and battery. Linux and macOS exercise the same Swift production declarations against the matrix. The portable fixture also removes the battery row and swaps its unit to factor in separate disposable copies: both must fail for the named field. A new `DaveValue` must appear in the matrix or the explicit non-percent inventory. Armed minima are state-dependent variants, not extra fields or paths.

The Dave manifest registers this fixture for a module-only change. An unbundled module must register a portable fixture or explicitly declare it has no numeric controls. A generated value or reference to a standard numeric component rejects an empty declaration. #1965 also enforces the shared numeric editor inventory for authored uses of known shared types. Adding a reference in a new or existing file fails even if the module already has a portable fixture. The inventory is checked independently from the field-level matrix; it does not claim to detect arbitrary Swift text editors.

### Hosted CI evidence

Each row names the scoped workflow and the exact evidence layer. A clean aggregate check is not a substitute for the native fixture completion marker.

| Scope | PR | Hosted results |
| --- | --- | --- |
| Hades only | #1958 | [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50647897543) and [native macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50647897516) passed. |
| Hades II only | #1962 | [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50648476793) passed, including the damage/gain arithmetic; the PR changes a portable Lua fixture, so no native view test was selected. |
| Shared matrix / full game coverage | #1957 | [Linux Core and all four games](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50652307363) and [both macOS test groups](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50652307384) passed on the main-based head. |
| Permanent numeric gate | #1965 | [Linux](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50652764349) and [macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50652764278) passed; the unbundled-module and deliberately missing declaration cases run inside the gate's synthetic test checkout. |
| Hades I native preview; shared spoken values | #2018 | [Hosted native preview and VoiceOver](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50705745471/job/156473603565) passed all six preview and 14 speech cases plus the wrong-value/same-hint negative case. [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50705745531) and [macOS build gate](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50705745443) passed at the same head. |
| Hades II module-only passive 0% refresh | #2019 | [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50706161020) and [macOS native Hades II](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50706161025/job/156466097223) passed. The macOS log records `hades2_speed_passive_zero_no_write_ok`. |
| Exact game-speed receipts and existing diagnostics | #2022 | [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50712210778) and [macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50712210785) passed. The [Hades I/Dead Cells job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50712210785/job/156485281454) and [Hades II job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50712210785/job/156485281477) ran bilingual percent receipts and diagnostic assertions. |
| Dead Cells workbench multiplier clear, receipt, and diagnostic acceptance | #2029 | [Linux contracts](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50719332523) verified exact lanes, normalized legacy precision, and command counts. The [macOS Dead Cells job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50719332559/job/156507763452) passed 7/7, including bilingual clear and diagnostic receipts and synthetic live-ready confirmation. The installed-game eligible-drop effect was not measured. |

## Reproduce the offline checks

Run from the repository root with the CI Swift toolchain and Lua 5.2 on PATH (or set `MGT_LUA52` to its executable), and `PYTHONPATH=.:tests`:

```sh
python3 tests/test_core_percent_fields.py
python3 tests/test_numeric_contract_gate.py
python3 Tools/generate_module_commands.py --check --scope all --require-portable-numeric
python3 Tools/test_platform.py macos --scope all --native-numeric-coverage
python3 tests/test_reference_swift_worker.py
python3 tests/test_backend_host_lifecycle.py
MGT_SWIFTPM_MODULES=reference_fixture swift test --filter BackendProcessTests
python3 tests/test_reference_recovery_replay.py
python3 tests/test_core_module_packaging_contract.py
python3 tests/test_reference_save_percent.py
python3 Modules/hades/tests/test_hades_workbench_percent.py
python3 Modules/hades/tests/test_hades_combat_parity.py
python3 Modules/hades/tests/test_hades_projectile_tuning.py
python3 Modules/deadcells/tests/test_deadcells_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_live_commands.py
python3 Modules/deadcells/tests/test_deadcells_workshop_collision.py
python3 Modules/deadcells/tests/test_deadcells_worker_save_provider.py
python3 Modules/hades2/tests/test_hades2_workbench_percent.py
python3 Modules/hades2/tests/test_hades2_scene_owner_availability.py
python3 Modules/hades2/tests/test_hades2_relative_locks.py
python3 Modules/hades2/tests/test_hades2_combat_stats.py
python3 Modules/dave_the_diver/tests/test_dave_the_diver_workbench.py --portable
```

These are local offline results: the compiled synthetic Reference worker, disposable Save and Workshop files, generated module projections, and frontend numeric declarations. The scoped gate checks missing or malformed numeric metadata (including unbundled modules); it does **not** prove classification of every hand-built editor. Workshop checked 49 prior catalog/export answers, 18 archive hashes, all 28 percentage rules, and 28 preview-to-export pairs. Save checked 16 container, 36 slot and 82 settings cases plus 18 endpoint and midpoint Apply/reopen cases on the six Assist paths.

### Native macOS checks

On 2026-12-20 the following fixtures ran against production macOS views and disposable fixtures, **not target games**:

```sh
python3 tests/test_reference_fixture_session_integration.py
python3 tests/test_core_generic_save_editor_macos.py
python3 Modules/hades/tests/test_hades_workbench_availability.py
python3 Modules/hades/tests/test_hades_frontend.py
python3 Modules/hades2/tests/test_hades2_workbench_percent_ui.py
python3 Modules/deadcells/tests/test_deadcells_save_refresh_macos.py
python3 Modules/deadcells/tests/test_deadcells_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_live_lifecycle_macos.py
python3 Modules/dave_the_diver/tests/test_dave_the_diver_workbench.py
```

The Hades narrow workbench and Dave’s English/Chinese grid and edit receipts passed. The Hades II fixture subtracts page padding from the 760 pt minimum pane: at 704 pt, all four columns fit in Chinese and English. Focused `9999.99%` and `10000%` drafts remained fully visible without moving their neighbors or the following row. Cancel restored the prior value without a write; profile reload preserved exact precision. The Dead Cells mounted Save/Workshop fixture checked staged input, source switching, localized accessibility, export, and error paths. The Reference fixture checked native numeric controls, composition, correction, and the worker command ledger. These fixtures inspect AppKit and accessibility state.

Separately, [#1997's real VoiceOver run](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50690315457/job/156415844850) passed 14 cases on GitHub-hosted macOS. In both English and Simplified Chinese, VoiceOver spoke Hades I speed at 800%, Hades II at 0% and 112.5%, Dead Cells at 25%, and Dave at 112.5%. On Hades II's damage editor it spoke 9999.99 and 10000 with the localized percent unit and edit-text role. The artifact includes those actual transcripts. These are mounted production controls driven by synthetic data, not measurements of pronunciation or live gameplay.

[#2006's native tests](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50692070517/job/156421474867) verify Hades II's 1000% typed maximum, localized rejection at 1001%, cancel without a write, and one reset to 100%. With support withdrawn in Hades II or a read-only receipt in Dead Cells, releasing the previously staged drag sends no mutation.

The [#2018 hosted fixture](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50705745471/job/156473603565) adds Hades I to the Hades II and Dead Cells return-to-start preview check from #2010. In both languages the mounted Hades I text field and slider accessibility value move from 200% to 100%, then return to 200% **before pointer-up**. The synthetic worker's reported actual factor stays 2 with no pending speed intent. A subsequent completed status refresh preserves 200%, and the speed command journal contains no write. The separate VoiceOver test still passes all 14 existing utterances and the same-hint negative case. AppKit preview events go only to the hosted fixture; they are not a physical-key or game test.

In [#2019's mounted Hades II test](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50706161025/job/156466097223), the exact speed-write list after the existing 0% commit stays unchanged across one completed passive status refresh. The model remains at factor 0, the native field at `0`, and the slider accessibility value at `0%`.

## #1904 integration acceptance

| Criterion | Engineering evidence | Scope boundary |
| --- | --- | --- |
| 1. Definition and path inventory | #1957 preserves all 64 baseline definitions and 67 paths, including the two separate Assist domains. The executable TSV keeps every independent field identity, unit, basis, bounds, and step. Dave adds eight defined paths; total 72 definitions / 75 paths. | The baseline is 33 workbench + 28 Workshop + 6 Assist paths, not 67 independent definitions. Numeric inventories are enforced per discovered source module. |
| 2. Cleanup and enforcement | The typed Core stat-card path in #1936 rejects old suffix calls. The scoped generator and independent fixtures reject missing classifications, wrong units and step drift. Parsed shared numeric inventory covers authored percentage controls including both typed multiplier renderers, even with a reused field. The registered and first-unbundled negative tests exercise the required runner. No legacy migration waiver is needed for these modules. | The parser recognizes the maintained shared editor entry points. It does not infer the meaning of arbitrary Swift text fields. A novel editor needs an independent scoped inventory and fixture under the developer standard. Units for counts, time, absolute probability, added points, storage and raw views remain distinct. |
| 3. Numeric behavior and compatibility | Each definition is checked by ID in a portable numeric catalog/matrix or in the applicable Workshop/Assist provider fixture. At the next boundary the fixtures check command types and counts, capped, relative and override behavior, Workshop preview/export, Assist Apply/rollback, legacy precision, profiles, no-op/cancel, owner transitions and uncertain replies. [#1962 Linux job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50648476793/job/156284581856) exercises the two production Lua damage paths independently (base 80 at 150% gives 120 on each), and the #1895 five relative-lock regressions plus the projectile-speed override control. | Per-path units, range and rejection are one proof; command and save lifecycle journeys are a separate proof. The matrix does not exercise every lifecycle against every path, and does not measure live effects. |
| 4. Native presentation and accessibility | English and Simplified Chinese fixtures check 704 pt usable workbench content at the 760 pt window minimum, relevant four-column geometry, stable heights per #1893, focus and restore, pre-release previews, validation, operation feedback and existing diagnostics. Hades II's actual mounted field fits and accepts the wide 9999.99% and 10000% drafts. The 14 VoiceOver utterances and wrong-value/same-hint negative case are from Apple's real hosted speech API, not AX text treated as speech. #2022/#2029 provide the remaining bilingual receipt/diagnostic surfaces. | The native fixtures use disposable peers and data. A target is not a measurement; an applied coefficient is not an observed gameplay rate. |
| 5. Scoped CI and negative controls | Hosted examples above cover module-only and full CI, Core, Reference, the baseline three games and Dave. The first-unbundled path is selected by the real runners inside an independent synthetic Git checkout. #1941 detects a semantic wrong conversion even after consistent regeneration; #1957 and the scoped gate tests exercise missing declarations, invalid units and step drift. Native discovery requires the registered journey and a marker in that child's output, not a registration alone. The Hades speed-receipt and Dead Cells multiplier-clear fixtures independently register the new bilingual completion markers. The developer, UI and Reference guides describe the same rules. | The unbundled case is a synthetic CI-scope proof, not a separate hosted product build. Current production runs and their exact native artifacts remain linked in the closing PR. |
| 6. Closing evidence | This matrix, commands, and hosted logs separate portable fixtures, mounted UI/AX, actual VoiceOver, and gameplay observations. #1905 uses the same evidence and its own dependency list. | Engineering acceptance does not require an installed game. Actual effect of the 200% Dead Cells option on eligible newly created drops, and current-release installed-game speed verification, were not remeasured here. No fixture result is presented as gameplay proof. |
