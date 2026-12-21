# Where the numeric dashboard gets its numbers

The [per-field inventory](workbench-numeric-readback.tsv) covers all four **Values** sections, including read-only capacity/cost details, plus shared time controls and the two Hades economy editors. A dynamic resource entry applies to each actual catalog ID; it is not an invented zero for every catalog entry. Save editors are outside this inventory. Readback classifications are exposed as zero-layout-impact accessibility metadata on metric cards rather than extra visible caption lines, keeping card and row heights unchanged from `main`.

- **Game sample** is the most recent value received for the current owner/scene. It does not assert continuous sampling. A retained sample identified by the incoming status as historical is labeled **Last sample**. Missing values are not neutral defaults.
- **Trainer setting** is a requested factor, chance bonus in percentage points or extra count, not a measured game total. In particular 100% outgoing damage is neutral, not proof of the character’s current damage.
- **Reported coefficient** describes a game-side or trainer-applied coefficient returned by the existing protocol, not an inferred final hit, price or frame rate.
- **Target · Game** contains two numbers with different meanings. Incoming measurements update the readout without replacing the editable target or creating a write. A target of 100% and a measured effective rate of 130% can both be correct. A dash means no usable report.
- Dead Cells swaps between detached preferences and an owned-run report. Dave accepts only the current scene’s snapshot; time control has a desired speed even when the game sends no coefficient. The Dave speed readback is its named time-controller coefficient, not the effective engine clock. In Hades II a reported projectile coefficient of 65% stays 65% even when the saved lock target is 42%. Hades II field patches preserve untouched values and explicit unavailability is handled separately from zero. A Hades II card without a current value is announced as having no usable report, not as a game sample; a relative stat keeps its target label while its measurement alone is withdrawn.

## When a number updates

| Module | Existing refresh triggers |
| --- | --- |
| Hades I | Initial status, manual refresh, eligible foreground reactivation, run-log readiness after room/load transitions, and replies that carry a new observation. |
| Hades II | Manual status/scan, run-log scene readiness, foreground reactivation when a scene read is needed, and replies carrying new observations. There is no periodic ready-state status polling. |
| Dead Cells | Initial/manual status, foreground reactivation when attached, and live command replies. The existing waiting-run checks stop when the run is ready; a ready run does not use them for continuous stat updates. |
| Dave the Diver | Initial/manual status, target discovery, foreground reactivation, command responses, and the existing connected scene observations. The latter skip busy or inadmissible sessions. |

The UI has no per-field measurement timestamp or known sample age. A current-owner reading is the last accepted observation, not necessarily the number on the current frame. It may remain unchanged during game-only activity until an eligible observation arrives. This patch adds no sampling, cadence guarantee, or inferred measurements. Native fixtures verify presentation and ownership transitions using synthetic observations; real-session freshness is tracked in [#1967](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1967).
