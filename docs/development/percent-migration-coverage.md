# Percent migration: candidate coverage

Baseline: `8f1f5591`; candidate rebased onto `93d2958f` (#1894). The baseline has **64 definitions and 67 paths**: 33 workbench, 28 Workshop, and three Assist definitions exposed in two domains. This candidate changes **49 definitions / 52 paths**. The remaining 15 Hades II workbench definitions are deliberately separate, not implicitly accepted by these results.

| Surface | Definitions / paths in this candidate | Unit at the existing data boundary | Evidence |
| --- | ---: | --- | --- |
| Hades combat / gains (#1898) | 12 / 12 | factor; 100% = 1 | Per-ID Swift cases cover bounds, non-integers, gain/interval semantics and legacy storage. Two pre-existing added-point controls remain points, outside this count. |
| Game speed (#1901) | 3 / 3 | factor | Shared Swift input plus actual slider mapping; Hades text allows 0–1000%, drag stays 10–500%; Dead Cells text 25–300%, whole points. Decimal shortcuts preserve off-grid values. |
| Dead Cells workbench (#1900) | 3 / 3 | movement and damage: fractional factor; cells: integer factor | Production UI declarations exercised at bounds, reset, 125%, invalid step, legacy 1.125/2.675. Cell drops reject 150%, accept 200% as integer 2. Live single/batch effect and receipt are **not** verified here. |
| Dead Cells Workshop (#1902) | 28 / 28 | legacy factor; CastleDB operation unchanged | 22 scale, four chance, two discount rules; golden exports and actual previews versus archive fields; excludes eight other rules. |
| Dead Cells Assist (#1903) | 3 / 6 | original decimal factor | `enemyHealth`, `enemyDamage`, `trapDamage` in `assist` / `assistCurrent`: independent raw baselines, staged 75%, Apply, receipt, reopen. Boolean and raw inspection remain distinct. |
| Hades II damage/gains/stats (#1899) | **0 / 0** of 15 / 15 | three factors, 12 old percentages | Not included. Separate frontend candidate does not resolve #1895 (native lock can double-apply a modifier). |

Reference adds two synthetic, nonproduction numeric controls beside integer Gold: sample scale (factor, 150% → 1.5; base 80 → 120) and sample chance (percent, 150 rejected). The synthetic Save fixture declares an existing speed scalar as a factor. No production save, profile or command schema was migrated to a new unit.

## Reproduce the offline checks

Run from the repository root with Swift 6.2 available and `PYTHONPATH=.:tests`:

```sh
python3 tests/test_core_percent_fields.py
python3 tests/test_numeric_contract_gate.py
python3 Tools/generate_module_commands.py --check --scope all
python3 tests/test_reference_swift_worker.py
python3 tests/test_core_module_packaging_contract.py
python3 tests/reference_save_percent.py
python3 Modules/hades/tests/test_hades_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_workbench_percent.py
python3 Modules/deadcells/tests/test_deadcells_workshop_collision.py
python3 Modules/deadcells/tests/test_deadcells_worker_save_provider.py
```

These are local Linux results: the compiled synthetic Reference worker, disposable Save and Workshop files, generated module projections, and frontend numeric declarations. The scoped gate checks missing or malformed numeric metadata (including unbundled modules); it does **not** prove classification of every hand-built editor. Workshop checked 49 prior catalog/export answers, 18 archive hashes, all 28 percentage rules, and three preview-to-export pairs. Save checked 16 container, 36 slot and 82 settings cases plus the six Assist paths.

macOS bilingual Reference UI and generic Save assertions are included but not run here. Minimum-width rendering, VoiceOver, real-game behavior, and the full hosted CI gates remain unverified. Do not close #1895, #1899, #1904 or #1905 from these fixtures.
