# Percent migration: candidate coverage

Audit baseline: `8f1f5591`. This stack is based on main `04abd386`, which includes the Core/Reference contract (#1908), the Hades II relative-stat lock repair (#1907), and the offline Hades Save Swift fixtures (#1909). The baseline has **64 definitions and 67 paths**: 33 workbench, 28 Workshop, and three Assist definitions exposed in two domains. Including #1899 on top of the deduplicated base, this stack covers all **64 definitions / 67 paths** (plus Hades II's two absolute-probability stats, `dodge` and `crit`).

| Surface | Definitions / paths in this candidate | Unit at the existing data boundary | Evidence |
| --- | ---: | --- | --- |
| Hades combat / gains (#1898) | 12 / 12 | factor; 100% = 1 | Per-ID Swift cases cover bounds, non-integers, gain/interval semantics, legacy storage, and explicit 100% restoration without changing blank input or the gain preset. Two pre-existing added-point controls remain points, outside this count. |
| Game speed (#1901) | 3 / 3 | factor | Shared Swift input and production slider mapping/drag state. Hades text 0–1000%, drag 10–500%; Dead Cells text 25–300%, whole points. Tested detents, cancellation, one release, and off-grid decimal shortcuts. Sliders read the model, never an unfinished text draft. |
| Dead Cells workbench (#1900) | 3 / 3 | movement and damage: fractional factor; cells: integer factor | Production UI declarations exercised at bounds, reset, 125%, invalid step, legacy 1.125/2.675. Cell drops reject 150%, accept 200% as integer 2. Live single/batch effect and receipt are **not** verified here. |
| Dead Cells Workshop (#1902) | 28 / 28 | legacy factor; CastleDB operation unchanged | 22 scale, four chance, two discount rules; golden exports and all 28 actual previews versus archive fields; excludes eight other rules. |
| Dead Cells Assist (#1903) | 3 / 6 | original decimal factor | `enemyHealth`, `enemyDamage`, `trapDamage` in `assist` / `assistCurrent`: independent raw baselines, 20%/75%/100% Apply and reopen, source isolation, no-op precision, stale drafts and byte-exact rollback. Boolean and raw inspection remain distinct. |
| Hades II damage/gains/stats (#1899) | 15 / 15 (+2 absolute probabilities) | three factors (100%–10000%), 14 stat percentages | `Hades2WorkbenchPercent` covers 3 factor multipliers and 14 stat percentages (11 relative scales, `enemyProjectileSpeed` coefficient override, and `dodge`/`crit` 0–100% absolute probabilities); `setMultiplier` waits for `applyDesired` confirmation and `completeTextEdit` restores unconfirmed drafts. |

The Core/Reference work already on main provides two synthetic, nonproduction numeric controls beside integer Gold: sample scale (factor, 150% → 1.5; base 80 → 120) and sample chance (percent, 150 rejected). The synthetic Save fixture declares an existing speed scalar as a factor. No production save, profile or command schema was migrated to a new unit.

## Audited paths at `e660665e`

The [67-row acceptance matrix](../../tests/fixtures/percent_migration_paths.tsv) lists module, surface, field ID, meaning, encoded unit, basis, and displayed bounds and step. The path key is the first three columns; the two Assist domains share three definitions, not three edits. There are 33 workbench paths, 28 Workshop paths and six Assist paths. Twelve workbench fields already store percentages; all other 55 paths store factors (52 distinct definitions). A coefficient override is not the same as a relative scale; a 100% override is not a request to restore the native coefficient.

Comparing the three production frontend cheat catalogs, Hades II feature bindings, Workshop rules and Assist field schema at `8f1f5591` and `e660665e` yields byte-identical Git blobs. No field was added to these six audited sources. This does **not** rule out an unrelated hand-written editor elsewhere. The matrix deliberately excludes Hades' added points, Hades II's two absolute probabilities, the eight non-percent Workshop operations, Assist booleans, and general-purpose/raw JSON.

The three existing workbench fixture entrypoints now compare the declarations by ID, not just their counts. They check the basis and meaning even for controls with identical units/ranges, min/max and 100%, a legal non-neutral value, both out-of-range values, encoding, step and readback. The Dead Cells entrypoint also checks the two underlying offline catalogs against the 34 Workshop/Assist rows. Those catalog checks do not themselves execute an export, write a save, count requests or prove UI wiring; use the separate Workshop and Save journeys below for those behaviors.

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

Dave adds 30 authored workbench values beyond the three-game audit. Its eight
percentage definitions (game speed, damage, swim speed, breath interval, catch
and cargo price, stamina and battery) use seven factor boundaries and one
percent boundary (battery). The original 67-path matrix stays historically
comparable. The Dave manifest registers its workbench fixture in the module's
portable scope. Its independent classification reconciles the real `DaveValue`
cases, integer policy, eight bases, units, ranges, reset and readback. Linux
runs this without UI or a game; the same assertions run in the actual macOS
workbench fixture. An unbundled module must register a portable fixture or explicitly declare that it has no numeric controls. A generated value or a reference to a standard numeric component rejects that empty declaration. This is not live-game evidence.

## Reproduce the offline checks

Run from the repository root with Swift 6.2 available and `PYTHONPATH=.:tests`:

```sh
python3 tests/test_core_percent_fields.py
python3 tests/test_numeric_contract_gate.py
python3 Tools/generate_module_commands.py --check --scope all
python3 tests/test_reference_swift_worker.py
python3 tests/test_backend_host_lifecycle.py
python3 tests/test_reference_recovery_replay.py
python3 tests/test_core_module_packaging_contract.py
python3 tests/test_reference_save_percent.py
python3 Modules/hades/tests/test_hades_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_workshop_collision.py
python3 Modules/deadcells/tests/test_deadcells_worker_save_provider.py
python3 Modules/hades2/tests/test_hades2_workbench_percent.py
```

These are local offline results: the compiled synthetic Reference worker, disposable Save and Workshop files, generated module projections, and frontend numeric declarations. The scoped gate checks missing or malformed numeric metadata (including unbundled modules); it does **not** prove classification of every hand-built editor. Workshop checked 49 prior catalog/export answers, 18 archive hashes, all 28 percentage rules, and 28 preview-to-export pairs. Save checked 16 container, 36 slot and 82 settings cases plus 18 endpoint and midpoint Apply/reopen cases on the six Assist paths.

macOS bilingual Reference, generic Save, Hades narrow workbench and Dead Cells typed speed assertions are included but not run here. Minimum-width rendering, VoiceOver, real-game behavior, and full hosted CI qualification remain unverified. Do not close #1904 or #1905 from these fixtures.
