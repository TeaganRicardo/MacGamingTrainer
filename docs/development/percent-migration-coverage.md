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
