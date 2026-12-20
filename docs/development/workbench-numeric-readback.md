# Where the numeric dashboard gets its numbers

The [per-field inventory](workbench-numeric-readback.tsv) covers all four **Values** sections, including read-only capacity/cost details, plus shared time controls and the two Hades economy editors. A dynamic resource entry applies to each actual catalog ID; it is not an invented zero for every catalog entry. Save editors are outside this inventory.

- **Game sample** is the most recent value received for the current owner/scene. It does not assert continuous sampling. A retained sample identified by the incoming status as historical is labeled **Last sample**. Missing values are not neutral defaults.
- **Trainer setting** is a requested factor, chance bonus in percentage points or extra count, not a measured game total. In particular 100% outgoing damage is neutral, not proof of the character’s current damage.
- **Reported coefficient** describes a game-side or trainer-applied coefficient returned by the existing protocol, not an inferred final hit, price or frame rate.
- **Target · Game** contains two numbers with different meanings. Incoming measurements update the readout without replacing the editable target or creating a write. A target of 100% and a measured effective rate of 130% can both be correct. A dash means no usable report.
- Dead Cells swaps between detached preferences and an owned-run report. Dave accepts only the current scene’s snapshot; time control has a desired speed even when the game sends no coefficient. The Dave speed readback is its named time-controller coefficient, not the effective engine clock. In Hades II a reported projectile coefficient of 65% stays 65% even when the saved lock target is 42%. Hades II field patches preserve untouched values and explicit unavailability is handled separately from zero.

Updates are driven by the module’s existing observation, status and command-response paths. No new process reader, polling loop or derived measurement is introduced. The native fixture tests use synthetic peers/observations; they verify presentation and ownership transitions, not the sampling cadence or final values of a running game.
